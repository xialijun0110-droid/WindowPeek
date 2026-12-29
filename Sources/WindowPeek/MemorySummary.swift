import SwiftUI

extension MemoryPressure {
    var title: String {
        switch self {
        case .normal: "压力正常"
        case .warning: "压力较高"
        case .critical: "压力很高"
        case .unknown: "压力未知"
        }
    }
    var symbol: String {
        switch self {
        case .normal: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .critical: "exclamationmark.octagon.fill"
        case .unknown: "questionmark.circle"
        }
    }
    var tint: Color {
        switch self {
        case .normal: .green
        case .warning: .orange
        case .critical: .red
        case .unknown: .secondary
        }
    }
}

extension Color {
    static let memoryInk = Color.primary.opacity(0.76)
}

/// 用金手指和分立芯片画出内存条，避免在首次采样时显示虚构曲线。
struct MemoryIllustration: View {
    private func board(_ first: Color, _ last: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 5).fill(
                LinearGradient(colors: [first, last], startPoint: .topLeading, endPoint: .bottomTrailing))
            HStack(spacing: 3) {
                ForEach(0..<5, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 2).fill(Color.black.opacity(0.46))
                        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(.white.opacity(0.28)))
                }
            }.padding(.horizontal, 6).padding(.top, 5).padding(.bottom, 8)
            HStack(spacing: 1.5) {
                ForEach(0..<16, id: \.self) { i in
                    Rectangle().fill(i == 6 ? Color.clear : Color.yellow).frame(height: 4)
                }
            }.padding(.horizontal, 6).frame(maxHeight: .infinity, alignment: .bottom)
        }.frame(width: 72, height: 26)
    }

    var body: some View {
        ZStack {
            board(.indigo, .purple).rotationEffect(.degrees(8)).offset(x: 6, y: -5)
            board(.cyan, .blue).rotationEffect(.degrees(-10)).offset(x: -5, y: 6)
        }.frame(width: 92, height: 49).accessibilityHidden(true)
    }
}


struct MemoryTrend: View {
    let points: [MemoryPoint]
    let ceiling: UInt64?
    @Environment(\.colorSchemeContrast) private var contrast
    @PanelState private var fraction: Double?

    static func change(from start: UInt64, to end: UInt64) -> String {
        guard start != end else { return "持平" }
        let bytes = max(start, end) - min(start, end)
        let sign = end > start ? "+" : "−"
        if bytes < 1024 { return sign + "\(bytes) B" }
        if bytes < 1 << 20 { return sign + String(format: "%.0f KB", Double(bytes) / 1024) }
        return sign + MemoryFormat.bytes(bytes)
    }

    // 采样间隔随面板开关而变化。沿时间轴找最近的真实读数，不能按数组下标均分。
    static func nearestIndex(in points: [MemoryPoint], fraction: Double) -> Int? {
        guard let first = points.first, let last = points.last, fraction.isFinite else { return nil }
        let target = first.date.addingTimeInterval(last.date.timeIntervalSince(first.date) * min(1, max(0, fraction)))
        return points.indices.min {
            abs(points[$0].date.timeIntervalSince(target)) < abs(points[$1].date.timeIntervalSince(target))
        }
    }

    private func clock(_ date: Date) -> String {
        let time = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        return String(format: "%02d:%02d:%02d", time.hour ?? 0, time.minute ?? 0, time.second ?? 0)
    }

    private func duration(_ interval: TimeInterval) -> String {
        let seconds = Int(interval.rounded())
        if seconds < 60 { return "\(seconds)秒" }
        return "\(seconds / 60)分" + (seconds % 60 == 0 ? "钟" : "\(seconds % 60)秒")
    }

    var body: some View {
        if let start = points.first, let end = points.last, end.date > start.date {
            let upper = max(1, Double(ceiling ?? (points.map(\.bytes).max() ?? 0)))
            let seconds = end.date.timeIntervalSince(start.date)
            let selected = fraction.flatMap { Self.nearestIndex(in: points, fraction: $0) }
            let sample = selected.map { points[$0] }
            let label = sample.map { clock($0.date) } ?? duration(seconds)
            let value = sample.map { MemoryFormat.bytes($0.bytes) } ?? Self.change(from: start.bytes, to: end.bytes)
            VStack(alignment: .trailing, spacing: 3) {
                // 小尺寸趋势图只画一条路径，不为每个采样点生成布局节点。
                Canvas { context, size in
                    guard size.width > 6, size.height > 6 else { return }
                    let plot = CGRect(origin: .zero, size: size).insetBy(dx: 3, dy: 3)
                    func position(_ sample: MemoryPoint) -> CGPoint {
                        let x = sample.date.timeIntervalSince(start.date) / seconds
                        let y = min(1, Double(sample.bytes) / upper)
                        return CGPoint(x: plot.minX + plot.width * x, y: plot.maxY - plot.height * y)
                    }
                    var trace = Path()
                    var point = CGPoint.zero
                    for reading in points {
                        point = position(reading)
                        if trace.isEmpty { trace.move(to: point) } else { trace.addLine(to: point) }
                    }
                    var area = trace
                    area.addLine(to: CGPoint(x: point.x, y: plot.maxY))
                    area.addLine(to: CGPoint(x: plot.minX, y: plot.maxY))
                    area.closeSubpath()
                    let base = CGPoint(x: 0, y: size.height)
                    context.fill(area, with: .linearGradient(Gradient(colors: [.blue.opacity(0.38), .cyan.opacity(0.05)]),
                                                             startPoint: .zero, endPoint: base))
                    context.stroke(trace, with: .linearGradient(Gradient(colors: [.cyan, .blue, .indigo]),
                                                                startPoint: .zero, endPoint: point),
                                   style: StrokeStyle(lineWidth: contrast == .increased ? 2.75 : 2, lineJoin: .round))
                    if let sample {
                        point = position(sample)
                        var guide = Path()
                        guide.move(to: CGPoint(x: point.x, y: 0))
                        guide.addLine(to: CGPoint(x: point.x, y: size.height))
                        context.stroke(guide, with: .color(.primary.opacity(0.55)), lineWidth: 1)
                    }
                    context.fill(Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)),
                                 with: .color(.indigo))
                }.accessibilityHidden(true)
                HStack(spacing: 3) {
                    Text(label).foregroundStyle(Color.memoryInk)
                    Spacer(minLength: 0)
                    Text(value).fontWeight(.semibold)
                }
                .font(.caption).monospacedDigit().lineLimit(1).minimumScaleFactor(0.85).frame(height: 14)
            }
            .overlay {
                GeometryReader { geo in
                    Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                        switch phase {
                        case .active(let location): fraction = (location.x - 3) / max(1, geo.size.width - 6)
                        case .ended: fraction = nil
                        }
                    }
                }
            }
            .transaction { $0.animation = nil }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("内存趋势")
            .accessibilityValue(sample != nil ? "\(label)，\(value)" :
                "近 \(label) 从 \(MemoryFormat.bytes(start.bytes)) 到 \(MemoryFormat.bytes(end.bytes))，变化 \(value)")
            .accessibilityAdjustableAction { direction in
                let index = direction == .increment ? (selected ?? -1) + 1 : (selected ?? points.count) - 1
                fraction = points.indices.contains(index) ? points[index].date.timeIntervalSince(start.date) / seconds : nil
            }
        } else {
            MemoryIllustration().accessibilityHidden(false).accessibilityLabel("正在采集趋势数据")
        }
    }
}

/// 卡片用浅色材质分区，沿用系统弹窗的背景和对比度设置。
private struct MonitorSurface: ViewModifier {
    let isNetwork: Bool
    let compact: Bool
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let base: Color = isNetwork
            ? (dark ? Color(red: 0.11, green: 0.17, blue: 0.17) : Color(red: 0.93, green: 0.97, blue: 0.96))
            : (dark ? Color(red: 0.13, green: 0.16, blue: 0.20) : Color(red: 0.945, green: 0.965, blue: 0.995))
        let shape = RoundedRectangle(cornerRadius: compact ? 12 : 15, style: .continuous)
        return content
            .lineLimit(1).minimumScaleFactor(0.84).monospacedDigit()
            .padding(compact ? 8 : 11)
            .frame(maxWidth: .infinity)
            .background {
                if !solid { shape.fill(.thinMaterial) }
                shape.fill(base.opacity(solid ? 1 : 0.84))
            }
            .overlay(shape.strokeBorder(.primary.opacity(0.07), lineWidth: 0.5).allowsHitTesting(false))
    }
}

struct MemorySummary: View {
    let snapshot: MemorySnapshot
    let points: [MemoryPoint]
    let network: MemoryNetworkFeed
    let compact: Bool
    @Environment(\.accessibilityReduceMotion) private var still

    private var usageBar: some View {
        let used = min(snapshot.total, snapshot.used)
        let common = used - min(snapshot.compressed, used)
        let total = CGFloat(max(1, snapshot.total))
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(.primary.opacity(0.1))
                Rectangle().fill(.indigo).frame(width: proxy.size.width * CGFloat(used) / total)
                Rectangle().fill(.blue).frame(width: proxy.size.width * CGFloat(common) / total)
            }.clipShape(Capsule()).animation(still ? nil : .easeOut(duration: 0.2), value: used)
        }.frame(height: compact ? 5 : 6).accessibilityHidden(true)
    }

    private var memoryCard: some View {
        let total = snapshot.total / MemoryFormat.gib
        let used = MemoryFormat.bytes(snapshot.used)
        let free = MemoryFormat.bytes(snapshot.available)
        return VStack(alignment: .leading, spacing: compact ? 5 : 7) {
            HStack(spacing: 4) {
                Image(systemName: "memorychip").foregroundStyle(.blue).accessibilityHidden(true)
                Text("内存")
                Spacer(minLength: 0)
                Image(systemName: snapshot.pressure.symbol).foregroundStyle(snapshot.pressure.tint)
                    .accessibilityHidden(true)
                Text(snapshot.pressure.title).font(.caption).foregroundStyle(Color.memoryInk)
            }.font(.callout.weight(.semibold))
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(used).font(.system(size: compact ? 15 : 19, weight: .semibold, design: .rounded))
                Text("/ \(total) GB").font(.callout).foregroundStyle(Color.memoryInk)
            }.accessibilityElement(children: .ignore)
                .accessibilityLabel("已用内存 \(used)，共 \(total) GB")
            usageBar
            HStack(spacing: 3) {
                Text("已用 \(snapshot.usagePercent)").foregroundStyle(Color.memoryInk)
                Spacer(minLength: 0)
                Text("可用 \(free)").fontWeight(.medium)
                    .help("估算可用量为物理内存总量减去已用量，包含可回收缓存。")
                    .accessibilityLabel("预计可用内存 \(free)")
            }.font(.caption)
            if !compact {
                MemoryTrend(points: points, ceiling: snapshot.total)
                    .frame(maxWidth: .infinity).frame(height: 47)
            }
        }.frame(height: compact ? 79 : 135)
            .modifier(MonitorSurface(isNetwork: false, compact: compact))
    }

    var body: some View {
        VStack(spacing: compact ? 5 : 8) {
            HStack(spacing: 8) {
                memoryCard
                NetworkSummary(feed: network, compact: compact)
            }
            HStack(spacing: 5) {
                if !compact {
                    metric("普通占用", snapshot.used - min(snapshot.compressed, snapshot.used), .blue)
                    Spacer(minLength: 0)
                }
                metric("已压缩", snapshot.compressed, .indigo)
                Spacer(minLength: 0)
                metric("交换", snapshot.swap, .orange, swap: true)
            }.monospacedDigit().padding(.horizontal, 4)
        }
    }

    private func metric(_ label: String, _ bytes: UInt64?, _ tint: Color, swap: Bool = false) -> some View {
        HStack(spacing: 4) {
            if swap {
                Image(systemName: "arrow.left.arrow.right").foregroundStyle(tint).accessibilityHidden(true)
            } else { Circle().fill(tint).frame(width: 7, height: 7).accessibilityHidden(true) }
            Text(label).foregroundStyle(Color.memoryInk)
            Text(bytes.map(MemoryFormat.bytes) ?? "—").fontWeight(.medium)
        }.font(.system(size: 11)).lineLimit(1).accessibilityElement(children: .combine)
    }
}

struct NetworkSummary: View {
    @ObservedObject var feed: MemoryNetworkFeed
    let compact: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    private var blue: Color {
        scheme == .dark ? Color(red: 0.41, green: 0.73, blue: 1) : Color(red: 0, green: 0.39, blue: 0.79)
    }
    private var green: Color {
        scheme == .dark ? Color(red: 0.33, green: 0.86, blue: 0.67) : Color(red: 0, green: 0.47, blue: 0.33)
    }

    var body: some View {
        let history = feed.history
        let current = history.latest
        let connection = current?.connection ?? (history.failed ? "读取失败" : "正在读取")
        let address = current?.address ?? "—"
        return VStack(alignment: .leading, spacing: compact ? 3.5 : 7.5) {
            HStack(spacing: 4) {
                Image(systemName: "network").foregroundStyle(green).accessibilityHidden(true)
                Text("网络")
                Spacer(minLength: 2)
                Text(connection).font(.caption).foregroundStyle(Color.memoryInk)
            }.font(.callout.weight(.semibold))
            speedRow("下载", current?.download, "arrow.down", blue)
            speedRow("上传", current?.upload, "arrow.up", green)
            if !compact {
                trend(history.points).frame(height: 35)
            }
            HStack(spacing: 4) {
                Text(compact ? "IP" : "本机 IP").foregroundStyle(Color.memoryInk)
                Spacer(minLength: 0)
                Text(address).truncationMode(.middle).help(address)
            }.font(.caption).accessibilityElement(children: .combine)
        }.frame(height: compact ? 79 : 135)
            .modifier(MonitorSurface(isNetwork: true, compact: compact))
    }

    private func speedRow(_ label: String, _ value: Double?, _ arrow: String, _ tint: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: arrow).fontWeight(.bold).foregroundStyle(tint).accessibilityHidden(true)
            Text(label).foregroundStyle(Color.memoryInk)
            Spacer(minLength: 1)
            Text(NetworkFormat.speed(value)).foregroundStyle(tint)
                .font(.system(size: compact ? 12 : 15, weight: .semibold, design: .rounded))
        }.font(compact ? .caption : .callout)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(label)速度")
            .accessibilityValue(value == nil ? "暂无读数" : NetworkFormat.speed(value))
    }

    private func trend(_ samples: [NetworkReading]) -> some View {
        let down = samples.map { $0.download ?? 0 }
        let up = samples.map { $0.upload ?? 0 }
        let peak = max(1, down.max() ?? 0, up.max() ?? 0)
        let blue = self.blue, green = self.green
        let width: CGFloat = contrast == .increased ? 2.5 : 1.65
        return Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 3)
            guard rect.width > 0, rect.height > 0 else { return }
            var guide = Path()
            for y in [rect.minY, rect.midY, rect.maxY] {
                guide.move(to: CGPoint(x: rect.minX, y: y))
                guide.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
            context.stroke(guide, with: .color(.primary.opacity(0.11)), lineWidth: 0.5)
            guard samples.count > 1 else { return }
            for (rates, color, upload) in [(down, blue, false), (up, green, true)] {
                var path = Path()
                for (i, rate) in rates.enumerated() {
                    let p = CGPoint(x: rect.minX + rect.width * CGFloat(i) / CGFloat(rates.count - 1),
                                    y: rect.maxY - rect.height * CGFloat(rate / peak))
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                if !upload {
                    var fill = path
                    fill.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                    fill.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                    fill.closeSubpath()
                    context.fill(fill, with: .linearGradient(Gradient(colors: [color.opacity(0.22), color.opacity(0.02)]),
                                                              startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                }
                context.stroke(path, with: .color(color),
                               style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round,
                                                  dash: upload ? [3, 3] : []))
            }
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel("网速趋势")
            .accessibilityValue(samples.isEmpty ? "正在采样" :
                "下载峰值 \(NetworkFormat.speed(down.max()))，上传峰值 \(NetworkFormat.speed(up.max()))")
            .help("最近 60 次采样。蓝色实线为下载，绿色虚线为上传。")
    }
}
