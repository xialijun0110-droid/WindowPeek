import AppKit

enum MonitorMenuStyle: String, CaseIterable {
    case combined = "网速和内存"
    case rates = "仅网速"
    case memory = "仅内存"
}

enum MonitorMemoryStyle: String, CaseIterable {
    case balance = "使用率和可用内存"
    case capacity = "已用 / 总量"
    case percent = "使用率"
    case available = "可用内存"
}

extension MemorySnapshot {
    // 采用和面板已用量互补的口径，含可回收的缓存，不等同于系统空闲页。
    var available: UInt64 { total - min(used, total) }
    var usagePercent: String {
        guard total > 0 else { return "—" }
        return "\(Int((Double(min(used, total)) / Double(total) * 100).rounded()))%"
    }
}

struct MonitorMenuLabel: Equatable {
    let rates: [String]
    let memory: [String]
    let description: String

    init(style: MonitorMenuStyle, display: MonitorMemoryStyle, data: MemorySnapshot?,
         network: NetworkHistory, memoryFailed: Bool, enabled: Bool = true) {
        // 关闭菜单栏显示时沿用预览的行列结构，屏蔽其他功能仍在采集的读数。
        guard enabled else {
            rates = style == .memory ? [] : ["↓ —", "↑ —"]
            if style == .rates {
                memory = []
            } else {
                switch display {
                case .balance: memory = ["内存 —", "可用 —"]
                case .capacity: memory = ["—/— GB"]
                case .percent: memory = ["内存 —"]
                case .available: memory = ["可用 —"]
                }
            }
            description = "菜单栏显示已关闭"
            return
        }
        var labels = [String]()
        if style != .memory {
            let down = NetworkFormat.speed(network.latest?.download)
            let up = NetworkFormat.speed(network.latest?.upload)
            rates = ["↓ " + down, "↑ " + up]
            if network.failed {
                labels.append("暂时无法读取网速")
            } else if let latest = network.latest, latest.download != nil {
                labels.append("\(latest.connection)，下载 \(down)，上传 \(up)")
            } else {
                labels.append(network.latest?.connection ?? "正在读取网络")
            }
        } else { rates = [] }

        var lines = [String]()
        if style != .rates {
            if let data {
                let used = String(format: "%.1f", Double(data.used) / Double(MemoryFormat.gib))
                let total = "\(data.total / MemoryFormat.gib) GB"
                let free = data.available < MemoryFormat.gib ? MemoryFormat.bytes(data.available)
                    : String(format: "%.1f GB", Double(data.available) / Double(MemoryFormat.gib))
                switch display {
                case .balance: lines = ["内存 " + data.usagePercent, "可用 " + free]
                case .capacity: lines = ["\(used)/\(total)"]
                case .percent: lines = ["内存 " + data.usagePercent]
                case .available: lines = ["可用 " + free]
                }
                labels.append("内存已用 \(MemoryFormat.bytes(data.used))，共 \(total)，可用约 \(MemoryFormat.bytes(data.available))，\(data.pressure.title)")
            } else {
                lines = display == .balance ? ["内存 —", "可用 —"] : ["内存 —"]
                labels.append(memoryFailed ? "暂时无法读取内存" : "正在读取内存")
            }
        }
        memory = lines
        description = labels.joined(separator: "\n")
    }

    // 双行速率用固定列宽。单位切换时保持菜单栏上其他图标的位置不变。
    func image(reservePreviewWidth: Bool = false) -> NSImage {
        let small = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .medium)
        let regular = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        func text(_ string: String, font: NSFont) -> NSAttributedString {
            NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: NSColor.black])
        }
        let columns = [rates, memory].enumerated().compactMap { index, lines -> ([NSAttributedString], CGFloat)? in
            guard !lines.isEmpty else { return nil }
            let font = lines.count > 1 ? small : regular
            let labels = lines.map { text($0, font: font) }
            let reserve: String
            if index == 0 { reserve = "↓ 8.88 MB/s" }
            else if lines.count > 1 { reserve = "可用 88.8 GB" }
            else { reserve = reservePreviewWidth ? "888.8/888 GB" : "" }
            let width = max(text(reserve, font: font).size().width, labels.map { $0.size().width }.max() ?? 0)
            return (labels, ceil(width))
        }
        let spacing: CGFloat = 8
        let width = columns.reduce(0) { $0 + $1.1 } + (columns.count > 1 ? spacing : 0)
        let image = NSImage(size: NSSize(width: width, height: 21), flipped: false) { rect in
            var x: CGFloat = 0
            for (lines, width) in columns {
                for (index, line) in lines.enumerated() {
                    let y = rect.midY + (lines.count == 1 ? 0 : (index == 0 ? 5 : -5))
                    line.draw(at: NSPoint(x: x, y: floor(y - line.size().height / 2)))
                }
                x += width + spacing
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = description
        return image
    }
}
