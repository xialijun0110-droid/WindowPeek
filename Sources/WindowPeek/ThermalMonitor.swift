import AppKit
import SwiftUI

extension ThermalReading {
    var cpu: [Double] { sensors.filter { $0.group == "CPU" }.map(\.celsius) }
    var average: Double? {
        let values = cpu
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }
    var peak: Double? { cpu.max() }
    var available: Bool { !fans.isEmpty || !sensors.isEmpty }

    static func temperature(_ value: Double?) -> String {
        value.map { String(format: "%.1f°C", $0) } ?? "—"
    }
}

@MainActor
final class ThermalMonitor: NSObject, ObservableObject {
    @Published private(set) var reading: ThermalReading?
    @Published private(set) var enabled: Bool
    private(set) lazy var lastLayout: ThermalSettingsLayout? =
        ThermalReader.knownDualFanLayout ? ThermalSettingsLayout(fanIndices: [0, 1]) : nil
    let control = FanController()
    private var item: NSStatusItem?
    private var pendingStart: DispatchWorkItem?
    private let popover = NSPopover()
    private var timer: Timer?
    private var suspended = false
    private var pending = false
    private var generation = 0
    private let defaults: UserDefaults
    private let queue = DispatchQueue(label: "Linxi.Thermal", qos: .utility)
    // SMC 连接及读数只在串行后台队列访问，不在菜单栏绘制和设置切换时查询硬件。
    private final class Worker: @unchecked Sendable {
        var reader: ThermalReader?
        func sample() -> (ThermalReading, [FanSample]?) {
            let source = reader ?? ThermalReader()
            let result = source.read()
            reader = result.available ? source : nil
            return (result, source.fanSamples())
        }
    }
    private let worker = Worker()
    var onSettings: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        enabled = defaults.object(forKey: "thermalEnabled") as? Bool ?? true
        super.init()
        popover.behavior = .transient
        control.onRefresh = { [weak self] in self?.refresh() }
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != self.enabled else { return }
        defaults.set(enabled, forKey: "thermalEnabled")
        self.enabled = enabled
        if enabled {
            // 先让原生开关结束点击处理，再在主队列中恢复菜单栏项并启动采样。
            let work = DispatchWorkItem { [weak self] in
                self?.pendingStart = nil
                self?.start()
            }
            pendingStart = work
            DispatchQueue.main.async(execute: work)
        } else {
            // 只保留隐藏的菜单栏项。调速连接、定时器和读数仍立即清理。
            stopMonitoring()
            item?.isVisible = false
        }
    }

    func start() {
        guard enabled, item?.isVisible != true else { return }
        if item == nil {
            item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        }
        if let button = item?.button {
            button.image = NSImage(systemSymbolName: "fanblades.fill", accessibilityDescription: "风扇与温度")
            button.imagePosition = .imageLeading
            button.action = #selector(toggle)
            button.target = self
            button.toolTip = "风扇与温度"
        }
        item?.isVisible = true
        schedule()
    }

    func stop() {
        stopMonitoring()
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
    }

    private func stopMonitoring() {
        pendingStart?.cancel()
        pendingStart = nil
        // 只记住本次运行中已识别的行，不保留温度、转速或可用于调速的样本。
        if let reading, reading.available { lastLayout = ThermalSettingsLayout(reading) }
        control.stop()
        generation += 1
        timer?.invalidate()
        timer = nil
        popover.close()
        popover.contentViewController = nil
        reading = nil
        queue.async { [worker] in worker.reader = nil }
    }

    func suspend(_ value: Bool) {
        suspended = value
        if value {
            control.stop()
            popover.close()
            generation += 1
            queue.async { [worker] in worker.reader = nil }
        }
        schedule()
    }

    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard enabled, !suspended, item != nil else { return }
        refresh()
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        timer.tolerance = 0.4
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func refresh() {
        guard !pending, enabled, !suspended, item != nil else { return }
        pending = true
        let ticket = generation
        queue.async { [worker, weak self] in
            let (sample, fans) = worker.sample()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pending = false
                // 快速关开时，新一轮首采样可能被旧请求挡住。丢弃过期读数后按当前开关状态补采。
                guard self.generation == ticket else { self.refresh(); return }
                self.reading = sample
                self.control.update(fans, reading: sample)
                self.updateLabel(sample)
            }
        }
    }

    private func updateLabel(_ data: ThermalReading) {
        guard let button = item?.button else { return }
        let speed = data.fans.prefix(2).map { "\(Int($0.rpm.rounded())) rpm" }
        let degrees = data.average.map { "\(Int($0.rounded()))°C" }
        let info = NSMutableAttributedString()
        if !speed.isEmpty {
            let lines = NSMutableParagraphStyle()
            lines.alignment = .right
            lines.maximumLineHeight = 10
            lines.minimumLineHeight = 10
            info.append(NSAttributedString(string: speed.joined(separator: "\n"), attributes: [
                .foregroundColor: NSColor.black,
                .font: NSFont.monospacedDigitSystemFont(ofSize: speed.count > 1 ? 9 : 11, weight: .medium),
                .paragraphStyle: lines
            ]))
        }
        // 用同一张模板绘制双行转速和独立居中的温度，自适应浅色、深色菜单栏。
        let temp = NSAttributedString(string: degrees ?? (speed.isEmpty ? "—" : ""), attributes: [
            .foregroundColor: NSColor.black,
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        ])
        let w = ceil(info.size().width)
        let width = 19 + w + (w > 0 && degrees != nil ? 6 : 0) + ceil(temp.size().width)
        let fan = NSImage(systemSymbolName: "fanblades.fill", accessibilityDescription: nil)
        let icon = NSImage(size: NSSize(width: width, height: 21), flipped: false) { rect in
            fan?.draw(in: NSRect(x: 0, y: 3, width: 15, height: 15))
            info.draw(at: NSPoint(x: 19, y: floor((rect.height - info.size().height) / 2)))
            temp.draw(at: NSPoint(x: width - ceil(temp.size().width), y: floor((rect.height - temp.size().height) / 2)))
            return true
        }
        icon.isTemplate = true
        let label = ["风扇与温度", speed.joined(separator: "、"), degrees.map { "CPU 平均 " + $0 } ?? ""]
            .filter { !$0.isEmpty }.joined(separator: "  ")
        icon.accessibilityDescription = label
        button.image = icon
        button.toolTip = label
    }

    @objc func toggle() {
        guard enabled, let button = item?.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        refresh()
        let maxHeight = button.window?.screen?.visibleFrame.height ?? 700
        let height = min(660, max(280, maxHeight - 40))
        let view = ThermalDashboard(monitor: self) { [weak self] in
            self?.popover.close()
            self?.onSettings?()
        }.frame(width: 338, height: height)
        popover.contentViewController = NSHostingController(rootView: view)
        popover.contentSize = NSSize(width: 338, height: height)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    }
}

struct ThermalDashboard: View {
    @ObservedObject var monitor: ThermalMonitor
    let settings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "fanblades.fill").font(.system(size: 19))
                    .foregroundStyle(Color.blue.gradient).accessibilityHidden(true)
                Text("风扇与温度").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                if monitor.reading?.available == true {
                    HStack(spacing: 5) {
                        Image(systemName: "waveform.path.ecg").foregroundStyle(.teal).accessibilityHidden(true)
                        Text("实时监控").font(.callout)
                    }.padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.teal.opacity(0.12), in: Capsule())
                }
            }.padding(16)
            ScrollView {
                VStack(spacing: 12) {
                    FanControls(controller: monitor.control, compact: true)
                    ThermalDetails(reading: monitor.reading)
                }.padding(.horizontal, 14).padding(.bottom, 12)
            }
            Divider()
            HStack {
                let minutes = Int(ProcessInfo.processInfo.systemUptime / 60)
                Image(systemName: "clock").foregroundStyle(.blue).accessibilityHidden(true)
                Text("运行 \(minutes / 1440) 天 \(minutes / 60 % 24) 小时 \(minutes % 60) 分钟")
                    .foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button(action: settings) { Image(systemName: "gearshape").frame(width: 26, height: 26) }
                    .buttonStyle(.plain).accessibilityLabel("风扇与温度设置")
            }.padding(.horizontal, 16).padding(.vertical, 6)
        }
    }
}

struct ThermalDetails: View {
    let reading: ThermalReading?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let reading {
                if reading.available {
                    if reading.fans.isEmpty {
                        Label("未检测到可读取的风扇", systemImage: "fanblades")
                            .foregroundStyle(.secondary).padding(.vertical, 5)
                    }
                    ForEach(reading.fans, id: \.index) { fan in
                        FanReadout(fan: fan, count: reading.fans.count)
                    }
                    if reading.average != nil {
                        HStack(spacing: 10) {
                            summary("CPU 平均", reading.average, "cpu", .teal)
                            summary("CPU 最高", reading.peak, "thermometer.medium", .orange)
                        }
                    }
                    if reading.sensors.isEmpty {
                        Text("当前设备没有可用的温度读数。").foregroundStyle(.secondary)
                    }
                    ForEach(Self.sensorGroups, id: \.name) { group in
                        let list = reading.sensors.filter { $0.group == group.name }
                        if !list.isEmpty {
                            HStack(spacing: 6) {
                                Image(systemName: group.symbol).foregroundStyle(group.tint)
                                    .accessibilityHidden(true)
                                Text(group.name).accessibilityAddTraits(.isHeader)
                            }.font(.callout.weight(.semibold)).padding(.leading, 4).padding(.top, 3)
                            VStack(spacing: 0) {
                                ForEach(list, id: \.name) { sensor in
                                    HStack {
                                        Text(sensor.name).lineLimit(1)
                                        Spacer(minLength: 4)
                                        // 色彩只区分硬件分组，统一用读取范围作刻度，不暗示温度警报。
                                        ThermalBar(fraction: sensor.celsius / 125, tint: group.tint)
                                            .frame(width: 78, height: 4)
                                        Text(ThermalReading.temperature(sensor.celsius)).monospacedDigit()
                                            .frame(width: 58, alignment: .trailing)
                                    }.frame(minHeight: 27).accessibilityElement(children: .combine)
                                        .help("温度条刻度为 0–125°C，仅用于对比读数")
                                }
                            }.padding(.horizontal, 12).padding(.vertical, 6).background(SettingsGroup())
                        }
                    }
                } else {
                    ContentUnavailableView("未读取到传感器", systemImage: "thermometer.medium",
                                           description: Text("部分机型不提供读数，「\(AppBrand.name)」会自动重试。"))
                }
            } else {
                ProgressView("正在读取传感器…").frame(maxWidth: .infinity).padding(24)
            }
        }
    }

    fileprivate static let sensorGroups: [(name: String, symbol: String, tint: Color)] = [
        ("CPU", "cpu", .teal), ("GPU", "display", .indigo), ("电池", "battery.100", .green),
        ("存储", "internaldrive.fill", .blue), ("其他", "thermometer.medium", .purple)
    ]

    private func summary(_ title: String, _ value: Double?, _ symbol: String, _ tint: Color) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                .foregroundStyle(tint).frame(width: 32, height: 32)
                .background(tint.opacity(0.15), in: Circle()).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout).foregroundStyle(.primary.opacity(0.76))
                Text(ThermalReading.temperature(value)).monospacedDigit().font(.title2.weight(.semibold))
            }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .accessibilityElement(children: .combine)
    }
}

struct ThermalSettingsLayout {
    struct Sensor {
        let offset: Int
        let name: String
        let group: String
    }
    let fanIndices: [Int]
    let sensors: [Sensor]

    init(fanIndices: [Int]) {
        self.fanIndices = fanIndices
        sensors = []
    }

    init(_ reading: ThermalReading) {
        fanIndices = reading.fans.map(\.index)
        sensors = reading.sensors.enumerated().map { offset, sensor in
            Sensor(offset: offset, name: sensor.name, group: sensor.group)
        }
    }
}

// 转速和传感器明细复用菜单栏的采样，不额外查询设备。
struct ThermalSettingsReadings: View {
    let reading: ThermalReading?
    let layout: ThermalSettingsLayout?
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let indices = layout?.fanIndices ?? []
        if indices.isEmpty {
            if let reading {
                note(reading.available ? "未检测到可读取的风扇" : "未读取到传感器。部分机型不提供读数，「\(AppBrand.name)」会自动重试。")
            } else {
                fanRow(index: 0, count: 0, fan: nil)
            }
        }
        ForEach(indices, id: \.self) { index in
            if index != indices.first { Divider().padding(.leading, 34) }
            fanRow(index: index, count: indices.count, fan: reading?.fans.first { $0.index == index })
        }
        if let reading, reading.available, reading.average == nil {
            Divider().padding(.leading, 34)
            note(reading.sensors.isEmpty ? "当前设备没有可用的温度读数。" : "暂时无法读取 CPU 温度。")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(Color.settingsSecondary)
            .fixedSize(horizontal: false, vertical: true).frame(minHeight: 40)
    }

    private func fanRow(index: Int, count: Int, fan: ThermalReading.Fan?) -> some View {
        let blue = index.isMultiple(of: 2)
        let name = count == 2 ? (index == 0 ? "左风扇" : "右风扇") : "风扇 \(index + 1)"
        let ratio = fan.flatMap { fan -> Double? in
            guard let maximum = fan.maximum, maximum > 0 else { return nil }
            return min(1, max(0, fan.rpm / maximum))
        }
        let tint: NSColor = blue ? .systemBlue : .systemTeal
        return HStack(spacing: 12) {
            Rotor(speed: still ? 0 : (fan?.rpm ?? 0), tint: tint)
                .frame(width: scheme == .dark ? 18 : 16, height: scheme == .dark ? 18 : 16)
                .frame(width: 22, height: 22)
                .background(Color(nsColor: tint).opacity(scheme == .dark ? 0 : 0.10),
                            in: RoundedRectangle(cornerRadius: 6))
                .accessibilityHidden(true)
            Text(count == 0 ? "风扇转速" : name)
                .frame(minWidth: 70, alignment: .leading)
            if ratio != nil || fan == nil {
                ToolSettingsBar(fraction: ratio, start: blue ? .cyan : .mint, end: blue ? .blue : .teal)
                    .frame(maxWidth: 255).frame(maxWidth: .infinity, alignment: .leading).frame(height: 6)
                Text(ratio.map { "\(Int((100 * $0).rounded()))%" } ?? "—").monospacedDigit()
                    .foregroundStyle(Color.settingsSecondary).frame(width: 42, alignment: .trailing)
                    .help("当前转速占最高转速的比例")
            } else {
                Spacer()
            }
            Text(fan.map { String(Int($0.rpm.rounded())) + " RPM" } ?? "—").monospacedDigit().fontWeight(.medium)
                .frame(minWidth: 100, alignment: .trailing)
        }.frame(minHeight: scheme == .dark ? 42 : 40).accessibilityElement(children: .combine)
    }
}

struct ThermalSensorDetails: View {
    let reading: ThermalReading?
    let sensors: [ThermalSettingsLayout.Sensor]

    var body: some View {
        ToolSettingsDetails(title: "传感器详情", detail: sensors.isEmpty ? "—" : "\(sensors.count) 项",
                            symbol: "list.bullet.rectangle", tint: .teal) {
            ForEach(ThermalDetails.sensorGroups, id: \.name) { group in
                let rows = sensors.filter { $0.group == group.name }
                if !rows.isEmpty {
                    Text(group.name).font(.body.weight(.medium))
                        .accessibilityAddTraits(.isHeader).padding(.top, 12)
                    ForEach(rows, id: \.name) { sensor in
                        let value = temperature(for: sensor)
                        HStack(spacing: 12) {
                            Text(sensor.name)
                            Spacer(minLength: 4)
                            ThermalBar(fraction: value.map { $0 / 125 }, tint: group.tint)
                                .frame(width: 100, height: 4)
                            Text(ThermalReading.temperature(value)).monospacedDigit()
                                .frame(width: 66, alignment: .trailing)
                        }.frame(minHeight: 40).accessibilityElement(children: .combine)
                            .help("温度条刻度为 0–125°C，仅用于对比读数")
                    }
                }
            }
        }
        .disabled(reading == nil || sensors.isEmpty)
        .foregroundStyle(reading == nil ? Color.settingsSecondary : Color.primary)
    }

    private func temperature(for sensor: ThermalSettingsLayout.Sensor) -> Double? {
        guard let values = reading?.sensors, values.indices.contains(sensor.offset) else { return nil }
        let value = values[sensor.offset]
        guard value.name == sensor.name, value.group == sensor.group else { return nil }
        return value.celsius
    }
}

private struct ThermalBar: View {
    let fraction: Double?
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(tint.opacity(0.15))
                .overlay(alignment: .leading) {
                    if let fraction {
                        Capsule().fill(tint.gradient)
                            .frame(width: proxy.size.width * min(1, max(0, fraction)))
                            .animation(still ? nil : .easeOut(duration: 0.18), value: fraction)
                    }
                }
        }.accessibilityHidden(true)
    }
}

private struct FanReadout: View {
    let fan: ThermalReading.Fan
    let count: Int
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let ratio = fan.maximum.flatMap { $0 > 0 ? min(1, max(0, fan.rpm / $0)) : nil }
        let bladeColor: NSColor = fan.index.isMultiple(of: 2) ? .systemBlue : .systemIndigo
        let tint = Color(nsColor: bladeColor)
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(tint.opacity(0.12))
                Circle().strokeBorder(tint.opacity(0.22))
                Rotor(speed: still ? 0 : fan.rpm, tint: bladeColor).padding(7)
            }.frame(width: 48, height: 48).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(count == 2 ? (fan.index == 0 ? "左风扇" : "右风扇") : "风扇 \(fan.index + 1)")
                        .font(.system(size: 13, weight: .medium))
                    Spacer()
                    Text(String(Int(fan.rpm.rounded()))).font(.title2.monospacedDigit().weight(.medium))
                    Text("RPM").font(.caption).foregroundStyle(.secondary)
                }
                if let ratio {
                    HStack(spacing: 10) {
                        ThermalBar(fraction: ratio, tint: tint).frame(height: 6)
                        Text("\(Int((100 * ratio).rounded()))%").font(.caption.monospacedDigit())
                            .foregroundStyle(.primary.opacity(0.76)).frame(width: 34, alignment: .trailing)
                    }.help("当前转速占最高转速的比例")
                }
            }
        }.padding(13).background(SettingsGroup()).accessibilityElement(children: .combine)
    }
}

// Core Animation 在合成层旋转，调整速度时保留相位。隐藏的设置页不持续重绘 SwiftUI。
private struct Rotor: NSViewRepresentable {
    let speed: Double
    let tint: NSColor

    // AppKit 会随布局重设宿主图层的锚点。只旋转独立子层，轴心固定在图标正中。
    final class RotorView: NSView {
        let blades = CALayer()
        var tint: NSColor = .systemBlue {
            didSet { if tint != oldValue { updateColor() } }
        }

        private static let bladeMask: CGImage? = {
            let symbol = NSImage(systemSymbolName: "fanblades.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 72, weight: .regular))
            return symbol?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            let mask = CALayer()
            mask.contents = Self.bladeMask
            mask.contentsGravity = .resizeAspect
            blades.mask = mask
            blades.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            layer?.addSublayer(blades)
            updateColor()
        }

        required init?(coder: NSCoder) { nil }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            blades.bounds = CGRect(origin: .zero, size: bounds.size)
            blades.position = CGPoint(x: bounds.midX, y: bounds.midY)
            blades.mask?.frame = blades.bounds
            CATransaction.commit()
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateColor()
        }

        private func updateColor() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                blades.backgroundColor = tint.cgColor
            }
        }
    }

    func makeNSView(context: Context) -> RotorView { RotorView(frame: .zero) }

    func updateNSView(_ view: RotorView, context: Context) {
        view.tint = tint
        let layer = view.blades
        guard speed > 0 else { layer.removeAnimation(forKey: "spin"); return }
        let duration = min(3, max(0.55, 4400 / speed))
        if let old = layer.animation(forKey: "spin"), abs(duration - old.duration) < 0.08 { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        let angle = (layer.presentation()?.value(forKeyPath: "transform.rotation.z") as? Double) ?? 0
        spin.fromValue = angle
        spin.toValue = angle - 2 * Double.pi
        spin.duration = duration
        spin.repeatCount = .infinity
        layer.add(spin, forKey: "spin")
    }
}
