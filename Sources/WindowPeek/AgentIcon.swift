import AppKit
import ImageIO
import SwiftUI

// 图标从已安装的应用读取，不随星期五分发。每种来源只解析一次，悬停和列表滚动时复用。
@MainActor private struct AgentArtwork {
    let light: NSImage?
    let dark: NSImage?
    static let codex = AgentArtwork(.codex)
    static let claude = AgentArtwork(.claude)

    private init(_ source: AgentSource) {
        let workspace = NSWorkspace.shared
        let identifier = source == .codex ? "com.openai.codex" : "com.anthropic.claudefordesktop"
        guard let app = workspace.urlForApplication(withBundleIdentifier: identifier) else {
            light = nil
            dark = nil
            return
        }
        // 新版 Codex 可能与 ChatGPT 共用应用包，访达图标不一定是 Codex。
        if source == .codex, let bundle = Bundle(url: app) {
            let day = Self.icon("icon-codex-light", in: bundle)
            let night = Self.icon("icon-codex-dark-color", in: bundle)
            if day != nil || night != nil || app.lastPathComponent == "ChatGPT.app" {
                light = day ?? night
                dark = night ?? day
                return
            }
        }
        let icon = workspace.icon(forFile: app.path)
        light = icon
        dark = icon
    }

    private static func icon(_ name: String, in bundle: Bundle) -> NSImage? {
        guard let url = bundle.url(forResource: name, withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 96,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: thumbnail, size: .zero)
    }
}

struct AgentIcon: View {
    let source: AgentSource
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let artwork = source == .codex ? AgentArtwork.codex : AgentArtwork.claude
        Group {
            if let image = scheme == .dark ? artwork.dark : artwork.light {
                Image(nsImage: image).renderingMode(.original).resizable().interpolation(.high)
            } else {
                // 只使用命令行工具时，图形和文字仍可区分两个来源。
                Image(systemName: source.symbol)
                    .font(.system(size: size * 0.45, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: size * 0.83, height: size * 0.83)
                    .background(source == .codex ? Color(settingsRGB: 0x5056C9) : Color(settingsRGB: 0xAC4724),
                                in: RoundedRectangle(cornerRadius: size * 0.20, style: .continuous))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
