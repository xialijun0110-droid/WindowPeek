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
    let control = FanController()
    private var item: NSStatusItem?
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
        if enabled { start() } else { stop() }
    }

    func start() {
        guard enabled, item == nil else { return }
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item = status
        if let button = status.button {
            button.image = NSImage(systemSymbolName: "fanblades.fill", accessibilityDescription: "风扇与温度")
            button.imagePosition = .imageLeading
            button.action = #selector(toggle)
            button.target = self
            button.toolTip = "风扇与温度"
        }
        schedule()
    }

    func stop() {
        control.stop()
        generation += 1
        timer?.invalidate()
        timer = nil
        popover.close()
        popover.contentViewController = nil
        if let item { NSStatusBar.system.removeStatusItem(item) }
        item = nil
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
                guard self.generation == ticket else { return }
                self.reading = sample
                self.control.update(fans)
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
        guard let button = item?.button else { return }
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
                Text("风扇与温度").font(.headline)
                Spacer()
                Text("实时监控").font(.callout).foregroundStyle(.secondary)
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
                            summary("CPU 平均", reading.average)
                            summary("CPU 最高", reading.peak)
                        }
                    }
                    if reading.sensors.isEmpty {
                        Text("当前设备没有可用的温度读数。").foregroundStyle(.secondary)
                    }
                    ForEach(["CPU", "GPU", "电池", "存储", "其他"], id: \.self) { group in
                        let list = reading.sensors.filter { $0.group == group }
                        if !list.isEmpty {
                            Text(group).font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                                .padding(.leading, 4).padding(.top, 3)
                            VStack(spacing: 0) {
                                ForEach(list, id: \.name) { sensor in
                                    HStack {
                                        Text(sensor.name)
                                        Spacer()
                                        Text(ThermalReading.temperature(sensor.celsius)).monospacedDigit()
                                    }.frame(minHeight: 27)
                                }
                            }.padding(.horizontal, 12).padding(.vertical, 6).background(SettingsGroup())
                        }
                    }
                } else {
                    ContentUnavailableView("未读取到传感器", systemImage: "thermometer.medium",
                                           description: Text("部分机型不提供读数，林夕会自动重试。"))
                }
            } else {
                ProgressView("正在读取传感器…").frame(maxWidth: .infinity).padding(24)
            }
        }
    }

    private func summary(_ title: String, _ value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(ThermalReading.temperature(value)).monospacedDigit().font(.title2.weight(.medium))
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(SettingsGroup())
    }
}

private struct FanReadout: View {
    let fan: ThermalReading.Fan
    let count: Int
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let ratio = fan.maximum.flatMap { $0 > 0 ? min(1, max(0, fan.rpm / $0)) : nil }
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(Color.primary.opacity(0.06))
                Rotor(speed: still ? 0 : fan.rpm).padding(7)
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
                        ProgressView(value: ratio).progressViewStyle(.linear)
                        Text("\(Int((100 * ratio).rounded()))%").font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }.help("当前转速占最高转速的比例")
                }
            }
        }.padding(13).background(SettingsGroup()).accessibilityElement(children: .combine)
    }
}

// Core Animation 在合成层旋转，调整速度时保留相位。隐藏的设置页不持续重绘 SwiftUI。
private struct Rotor: NSViewRepresentable {
    let speed: Double

    // AppKit 会随布局重设宿主图层的锚点。只旋转独立子层，轴心固定在图标正中。
    final class RotorView: NSView {
        let blades = CALayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            let symbol = NSImage(systemSymbolName: "fanblades.fill", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 72, weight: .regular))
            let mask = CALayer()
            mask.contents = symbol?.cgImage(forProposedRect: nil, context: nil, hints: nil)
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
                blades.backgroundColor = NSColor.secondaryLabelColor.cgColor
            }
        }
    }

    func makeNSView(context: Context) -> RotorView { RotorView(frame: .zero) }

    func updateNSView(_ view: RotorView, context: Context) {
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
