import CryptoKit
import Foundation
import Testing
import Sparkle
@testable import WindowPeek

struct UpdateTests {
    private func applicationInfo() throws -> [String: Any] {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try #require(plist as? [String: Any])
    }

    @Test func scheduledChecksRequireUserApprovalToInstall() throws {
        let info = try applicationInfo()
        #expect(info["SUEnableAutomaticChecks"] as? Bool == true)
        #expect(info["SUScheduledCheckInterval"] as? Int == 86400)
        #expect(info["SUAllowsAutomaticUpdates"] as? Bool == false)
        #expect(info["SUAutomaticallyUpdate"] as? Bool == false)
    }

    @Test func validatesFeedAndArchiveBeforeExtraction() throws {
        let info = try applicationInfo()
        let key = try #require(info["SUPublicEDKey"] as? String)
        let bytes = try #require(Data(base64Encoded: key))
        _ = try Curve25519.Signing.PublicKey(rawRepresentation: bytes)
        #expect(info["SURequireSignedFeed"] as? Bool == true)
        #expect(info["SUSignedFeedFailureExpirationInterval"] as? Int == 0)
        #expect(info["SURequireFeedBundleIdentifier"] as? Bool == true)
        #expect(info["SUVerifyUpdateBeforeExtraction"] as? Bool == true)
        #expect(info["SUAllowsPackageUpdates"] as? Bool == false)
        #expect(info["SUFeedURL"] as? String == "https://github.com/xialijun0110-droid/WindowPeek/releases/latest/download/appcast.xml")
    }
}

struct UpdateRetryTests {
    private func nested(_ code: URLError.Code) -> NSError {
        let underlying = NSError(domain: NSURLErrorDomain, code: code.rawValue)
        let wrapped = NSError(domain: SUSparkleErrorDomain, code: Int(SUError.downloadError.rawValue),
                              userInfo: [NSUnderlyingErrorKey: underlying])
        return NSError(domain: SUSparkleErrorDomain, code: Int(SUError.downloadError.rawValue),
                       userInfo: [NSUnderlyingErrorKey: wrapped])
    }

    @Test func transientTLSFailureUsesAlternateSourcesAndStops() {
        let error = nested(.secureConnectionFailed)
        #expect(UpdateIssue.classify(error) == .connection)
        #expect(UpdateRoute.retryDelays == [1, 2, 4])
        var route = UpdateRoute()
        for attempt in 0...3 {
            route.attempt = attempt
            #expect(route.shouldRetry(error) == (attempt < 3))
            let mirror = "https://raw.githubusercontent.com/xialijun0110-droid/WindowPeek/updates/appcast.xml"
            #expect(route.feed == (attempt % 2 == 1 ? mirror : nil))
        }
        let message = UpdateIssue.classify(error).message(for: error, route: route) as NSError
        #expect(message.localizedDescription == "无法连接更新服务器")
        #expect(message.localizedRecoverySuggestion?.contains("3 次") == true)
    }

    @Test func signatureFailureInsideParseErrorTakesPrecedence() {
        let parse = Int(SUError.appcastParseError.rawValue)
        for code: SUError in [.signatureError, .validationError] {
            let signature = NSError(domain: SUSparkleErrorDomain, code: Int(code.rawValue))
            let invalid = NSError(domain: SUSparkleErrorDomain, code: parse, userInfo: [NSUnderlyingErrorKey: signature])
            #expect(UpdateIssue.classify(invalid) == .signature)
            #expect(!UpdateRoute().shouldRetry(invalid))
        }
        #expect(UpdateIssue.classify(NSError(domain: SUSparkleErrorDomain, code: parse)) == .malformedFeed)
    }

    @Test func downloadGetsItsOwnRetryBudgetAfterFeedRetries() throws {
        let original = try #require(URL(string: "https://github.com/xialijun0110-droid/WindowPeek/releases/download/v1.2.3/WindowPeek-1.2.3.dmg"))
        var route = UpdateRoute()
        let offline = nested(.networkConnectionLost)
        for delay in UpdateRoute.retryDelays {
            #expect(route.shouldRetry(offline))
            #expect(route.scheduleRetry() == delay)
        }
        #expect(!route.shouldRetry(offline))
        route.beginDownload()
        #expect(route.attempt == 0)
        #expect(route.mirroredPackage(original, version: "1.2.3") != nil)
        for (i, delay) in UpdateRoute.retryDelays.enumerated() {
            #expect(route.shouldRetry(offline))
            #expect(route.scheduleRetry() == delay)
            route.stage = .checking
            route.beginDownload()
            #expect(route.attempt == i + 1)
            #expect((route.mirroredPackage(original, version: "1.2.3") != nil) == (i == 1))
        }
        #expect(!route.shouldRetry(offline))
    }

    @Test func feedInterruptionDoesNotUndoPackageFailover() throws {
        let link = try #require(URL(string: "https://github.com/xialijun0110-droid/WindowPeek/releases/download/v1.2.3/WindowPeek-1.2.3.dmg"))
        var route = UpdateRoute()
        route.beginDownload()
        #expect(route.scheduleRetry() == 1)
        route.stage = .checking
        #expect(route.scheduleRetry() == 2)
        #expect(route.feed == nil)
        route.beginDownload()
        #expect(route.mirroredPackage(link, version: "1.2.3")?.host == "raw.githubusercontent.com")
        route.cancelled = true
        #expect(!route.shouldRetry(nested(.timedOut)))
    }

    @Test func onlyTransientHTTPFailuresTriggerAnotherSource() {
        let code = Int(SUError.downloadError.rawValue)
        for status in [401, 403, 404, 408, 429, 500, 502, 503, 504] {
            let inner = NSError(domain: SUSparkleErrorDomain, code: code,
                                userInfo: [NSLocalizedDescriptionKey: "下载失败 (\(status))"])
            let error = NSError(domain: SUSparkleErrorDomain, code: code, userInfo: [NSUnderlyingErrorKey: inner])
            #expect(UpdateRoute().shouldRetry(error) == ![401, 403].contains(status))
        }
        let certificate = NSError(domain: SUSparkleErrorDomain, code: code, userInfo: [
            NSLocalizedDescriptionKey: "下载失败 (503)", NSUnderlyingErrorKey: nested(.serverCertificateUntrusted)
        ])
        #expect(!UpdateRoute().shouldRetry(certificate))
        #expect(!UpdateRoute().shouldRetry(NSError(domain: SUSparkleErrorDomain, code: code)))
    }

    @Test func cancellationValidationAndInstallationDoNotRetry() {
        var route = UpdateRoute()
        for code: URLError.Code in [.cancelled, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                                    .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot] {
            #expect(!route.shouldRetry(nested(code)))
        }
        for code: SUError in [.signatureError, .validationError, .noUpdateError,
                              .appcastParseError, .installationCanceledError] {
            let error = NSError(domain: SUSparkleErrorDomain, code: Int(code.rawValue),
                                userInfo: [NSUnderlyingErrorKey: nested(.timedOut)])
            #expect(!route.shouldRetry(error))
        }
        route.stage = .downloading
        #expect(route.shouldRetry(nested(.networkConnectionLost)))
        route.stage = .installing
        #expect(!route.shouldRetry(nested(.networkConnectionLost)))
        route.stage = .checking
        route.cancelled = true
        #expect(!route.shouldRetry(nested(.timedOut)))
    }

    @Test func mirrorsOnlyMatchingOfficialVersionAndPackage() throws {
        let root = "https://github.com/xialijun0110-droid/WindowPeek/releases/download"
        let url = try #require(URL(string: root + "/v1.2.3/WindowPeek-1.2.3.dmg"))
        var route = UpdateRoute()
        #expect(route.mirroredPackage(url, version: "1.2.3") == nil)
        route.attempt = 1
        let expected = "https://raw.githubusercontent.com/xialijun0110-droid/WindowPeek/updates/WindowPeek-1.2.3.dmg"
        #expect(route.mirroredPackage(url, version: "1.2.3")?.absoluteString == expected)
        #expect(route.mirroredPackage(url, version: "1.2.4") == nil)
        #expect(route.mirroredPackage(url, version: "../x") == nil)
        let other = URL(string: "https://example.org/v1.2.3/WindowPeek-1.2.3.dmg")
        #expect(route.mirroredPackage(other, version: "1.2.3") == nil)
    }
}
