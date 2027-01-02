import Foundation
import Security
import CryptoKit

// 仅交换两个转速、恢复范围和固定状态码。服务端不接受任意键名、路径、命令或其他控制值。
@objc(LinxiFanService) protocol FanService: NSObjectProtocol {
    func apply(left: Int32, right: Int32, reply: @escaping (Int32) -> Void)
    func heartbeat(reply: @escaping (Int32) -> Void)
    func recover(mask: Int32, reply: @escaping (Int32) -> Void)
    func restore(reply: @escaping (Int32) -> Void)
}

enum FanIPC {
    #if FRIDAY_TRIAL
    static let app = Bundle.main.bundleIdentifier ?? "io.github.xialijun0110-droid.WindowPeek.Trial260"
    #else
    static let app = "io.github.xialijun0110-droid.WindowPeek"
    #endif
    static let helper = app + ".FanHelper232"

    // 未注册时，系统可能无法定位后台服务。使用包内配置及签名判断能否发起授权；
    // 是否已允许执行仍完全以 SMAppService.status 为准。
    static func bundledHelperIsValid(in bundle: URL) -> Bool {
        let contents = bundle.appendingPathComponent("Contents")
        let plist = contents.appendingPathComponent("Library/LaunchDaemons/\(helper).plist")
        let path = "Contents/MacOS/FanHelper232"
        let executable = bundle.appendingPathComponent(path)
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard let rule = peerRequirement(helper: true),
              let data = try? Data(contentsOf: plist),
              let config = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              config["Label"] as? String == helper, config["BundleProgram"] as? String == path,
              config["MachServices"] as? [String: Bool] == [helper: true],
              Set(config.keys) == ["Label", "BundleProgram", "MachServices"],
              executable.resolvingSymlinksInPath() == executable,
              FileManager.default.isExecutableFile(atPath: executable.path),
              SecStaticCodeCreateWithPath(executable as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement
        else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures), requirement) == errSecSuccess
    }

    // 双向检查代码身份。使用自身签名的叶证书，拒绝临时签名和同名仿冒进程。
    static func peerRequirement(helper isHelper: Bool) -> String? {
        var code: SecCode?
        var info: CFDictionary?
        var binary: SecStaticCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &binary) == errSecSuccess, let binary,
              SecCodeCopySigningInformation(binary, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any],
              let certs = values[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certs.first else { return nil }
        // macOS 的 certificate leaf = H"…" 语法使用证书 SHA-1 指纹。
        let fingerprint = Insecure.SHA1.hash(data: SecCertificateCopyData(leaf) as Data)
            .map { String(format: "%02x", $0) }.joined()
        let identifier = isHelper ? helper : app
        let rule = "identifier \"\(identifier)\" and certificate leaf = H\"\(fingerprint)\""
        var verified: SecRequirement?
        guard SecRequirementCreateWithString(rule as CFString, [], &verified) == errSecSuccess else { return nil }
        return rule
    }
}
