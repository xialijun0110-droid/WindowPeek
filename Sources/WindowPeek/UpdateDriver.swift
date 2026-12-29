import AppKit
import Sparkle

// 只在 Sparkle 会话之间切换地址，清单和安装包始终由 Sparkle 自己验签。
struct UpdateRoute {
    private static let releases = "https://github.com/xialijun0110-droid/WindowPeek/releases"
    private static let mirror = "https://raw.githubusercontent.com/xialijun0110-droid/WindowPeek/updates"
    static let retryDelays: [UInt64] = [1, 2, 4]

    enum Stage { case checking, offered, downloading, installing }
    var stage: Stage = .checking
    var attempt = 0
    var cancelled = false
    private var startOnMirror = false
    private var downloadMirror: Bool?
    var useMirror: Bool { startOnMirror != (attempt % 2 == 1) }
    var feed: String? { useMirror ? Self.mirror + "/appcast.xml" : nil }

    mutating func beginDownload() {
        // 检查成功后才分配下载重试次数。中途重新获取清单不能重置这份次数。
        if downloadMirror == nil {
            downloadMirror = useMirror
            startOnMirror = useMirror
            attempt = 0
        }
        stage = .downloading
    }

    mutating func scheduleRetry() -> UInt64 {
        let delay = Self.retryDelays[attempt]
        // 中途清单可能也会遇到断连。只在安装包本身失败时更换下载地址。
        if stage == .downloading { downloadMirror?.toggle() }
        attempt += 1
        return delay
    }

    func mirroredPackage(_ url: URL?, version: String) -> URL? {
        guard downloadMirror ?? useMirror,
              version.range(of: #"\A[0-9]+\.[0-9]+\.[0-9]+\z"#, options: .regularExpression) != nil else {
            return nil
        }
        let name = "WindowPeek-\(version).dmg"
        guard url?.absoluteString == "\(Self.releases)/download/v\(version)/\(name)" else { return nil }
        return URL(string: Self.mirror + "/" + name)
    }

    func shouldRetry(_ error: Error) -> Bool {
        !cancelled && attempt < Self.retryDelays.count && (stage == .checking || stage == .downloading)
            && UpdateIssue.classify(error) == .connection
    }
}

enum UpdateIssue {
    case connection, certificate, signature, malformedFeed, other

    static func classify(_ error: Error) -> Self {
        // Sparkle 可能连续两层包装下载错误。只允许明确的传输故障重试。
        var cause: NSError? = error as NSError
        var transient = false
        var parseFailure = false
        for _ in 0..<10 {
            guard let current = cause else {
                if parseFailure { return .malformedFeed }
                return transient ? .connection : .other
            }
            if current.domain == SUSparkleErrorDomain {
                switch SUError(rawValue: Int32(clamping: current.code)) {
                case .signatureError, .validationError, .insufficientSigningError: return .signature
                // Sparkle 把清单验签失败也包装为解析错误，继续查找底层签名错误。
                case .appcastParseError: parseFailure = true
                case .appcastError: break
                case .downloadError:
                    // Sparkle 2.11 的 HTTP 错误有时只在最内层描述尾部附带状态码。
                    if current.userInfo[NSUnderlyingErrorKey] == nil,
                       current.localizedDescription.range(of: #"\((404|408|429|5[0-9]{2})\)\s*\z"#,
                                                          options: .regularExpression) != nil {
                        transient = true
                    }
                default: return .other
                }
            } else if current.domain == NSURLErrorDomain || current.domain == "kCFErrorDomainCFNetwork" {
                switch URLError.Code(rawValue: current.code) {
                case .cancelled: return .other
                case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
                     .serverCertificateNotYetValid, .clientCertificateRejected, .clientCertificateRequired:
                    return .certificate
                case .secureConnectionFailed, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost,
                     .notConnectedToInternet, .timedOut, .dnsLookupFailed, .badServerResponse, .resourceUnavailable:
                    transient = true
                default: return .other
                }
            }
            cause = current.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return .other
    }

    func message(for error: Error, route: UpdateRoute) -> Error {
        let title: String
        let suggestion: String
        switch self {
        case .connection:
            title = route.stage == .downloading ? "安装包下载中断" : "无法连接更新服务器"
            suggestion = "已重试 \(route.attempt) 次。请检查网络连接，稍后再检查更新，或从\(AppBrand.name)的 GitHub 发布页手动下载。"
        case .certificate:
            title = "无法验证更新服务器的证书"
            suggestion = "已停止更新。请检查系统时间和网络连接，不要忽略证书警告。"
        case .signature:
            title = "更新签名或完整性校验失败"
            suggestion = "已停止更新。请勿安装未通过验证的文件。"
        case .malformedFeed:
            title = "无法读取更新清单"
            suggestion = "服务器返回的更新信息格式不正确，请稍后再试。"
        case .other:
            return error
        }
        let original = error as NSError
        return NSError(domain: original.domain, code: original.code, userInfo: [
            NSLocalizedDescriptionKey: title, NSLocalizedRecoverySuggestionErrorKey: suggestion,
            NSUnderlyingErrorKey: original
        ])
    }
}

@MainActor
final class UpdateDriver: SPUStandardUserDriver, SPUUpdaterDelegate {
    private var route = UpdateRoute()
    private var approvedDownload: NSDictionary?
    private var pending: Task<Void, Never>?
    private var nextCheck: SPUUpdateCheck?
    var retryStatus: ((Int?) -> Void)?
    var isWaitingForManualRetry: Bool { pending != nil && nextCheck == .updates }

    func cancelRetry() {
        pending?.cancel()
        pending = nil
        nextCheck = nil
        route.cancelled = true
        approvedDownload = nil
        retryStatus?(nil)
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        // Sparkle 可异步启动检查，因此用一次性标记区分内部重试和新的手动检查。
        if pending != nil || nextCheck != updateCheck {
            cancelRetry()
            route = UpdateRoute()
        }
        nextCheck = nil
        route.stage = .checking
    }

    func feedURLString(for updater: SPUUpdater) -> String? { route.feed }

    func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem,
                 updateCheck: SPUUpdateCheck) throws {
        // 即使上游允许受限模式，也只向用户展示来自验签成功清单的版本。
        guard item.signingValidationStatus == .succeeded else {
            throw NSError(domain: SUSparkleErrorDomain, code: Int(SUError.signatureError.rawValue))
        }
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        route.stage = .offered
    }

    override func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        // 只记住本次操作中用户亲自确认过的、验签通过的完整条目。
        // 重试仍走 Sparkle 下载和验签；不能复用授权确认安装或重启。
        let entry = item.propertiesDictionary as NSDictionary
        let downloadable = state.stage == .notDownloaded && item.signingValidationStatus == .succeeded
            && item.fileURL != nil && item.contentLength > 0 && entry.count > 0
        if downloadable, !route.cancelled, route.attempt > 0, approvedDownload == entry {
            super.dismissUpdateInstallation()
            reply(.install)
            return
        }
        approvedDownload = nil
        super.showUpdateFound(with: item, state: state) { [weak self] choice in
            if choice == .install, downloadable, self?.route.cancelled == false {
                self?.approvedDownload = entry
            }
            reply(choice)
        }
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        route.beginDownload()
        if let backup = route.mirroredPackage(request.url, version: item.displayVersionString) {
            request.url = backup
        }
    }

    func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        approvedDownload = nil
        route.stage = .installing
    }

    override func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        super.showUserInitiatedUpdateCheck { [weak self] in
            self?.cancelRetry()
            cancellation()
        }
    }

    func userDidCancelDownload(_ updater: SPUUpdater) { cancelRetry() }

    override func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        if route.shouldRetry(error) || route.cancelled {
            acknowledgement()
            return
        }
        let message = UpdateIssue.classify(error).message(for: error, route: route)
        super.showUpdaterError(message, acknowledgement: acknowledgement)
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        // 上轮检查已结束。后台检查保持静默，用户点过下载后继续显示进度。
        guard let error, updateCheck != .updateInformation, route.shouldRetry(error) else {
            cancelRetry()
            route = UpdateRoute()
            return
        }
        let check: SPUUpdateCheck = route.stage == .downloading ? .updates : updateCheck
        let seconds = route.scheduleRetry()
        nextCheck = check
        pending = Task { [weak self, weak updater] in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            self.pending = nil
            self.retryStatus?(nil)
            guard let updater, !updater.sessionInProgress, updater.canCheckForUpdates,
                  check == .updates || updater.automaticallyChecksForUpdates else {
                self.cancelRetry()
                self.route = UpdateRoute()
                return
            }
            if check == .updates { updater.checkForUpdates() }
            else { updater.checkForUpdatesInBackground() }
        }
        if check == .updates { retryStatus?(route.attempt) }
    }
}
