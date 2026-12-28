import CryptoKit
import Foundation
import Testing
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
        #expect(info["SURequireFeedBundleIdentifier"] as? Bool == true)
        #expect(info["SUVerifyUpdateBeforeExtraction"] as? Bool == true)
        #expect(info["SUAllowsPackageUpdates"] as? Bool == false)
        #expect(info["SUFeedURL"] as? String == "https://github.com/xialijun0110-droid/WindowPeek/releases/latest/download/appcast.xml")
    }
}
