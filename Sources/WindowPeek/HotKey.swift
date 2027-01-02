import AppKit
import Carbon

enum HotKeyAction: Int, CaseIterable {
    case overview, snip, pin, history, memory, transfer, spaces

    func combinations(for shortcut: Shortcut) -> [Shortcut] {
        if self == .overview, !shortcut.modifiers.contains(.shift),
           let reverse = Shortcut(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers.union(.shift)) {
            return [shortcut, reverse]
        }
        return [shortcut]
    }
}

struct Shortcut: Equatable, Codable {
    let keyCode: UInt16
    let modifiers: NSEvent.ModifierFlags

    #if FRIDAY_TRIAL
    static let defaultTransfer = Shortcut(keyCode: UInt16(kVK_ANSI_6), modifiers: [.control, .option])!
    static let defaultSpaces = Shortcut(keyCode: UInt16(kVK_ANSI_7), modifiers: [.control, .option])!
    #else
    static let defaultTransfer = Shortcut(keyCode: UInt16(kVK_ANSI_T), modifiers: [.control, .option])!
    static let defaultSpaces = Shortcut(keyCode: UInt16(kVK_ANSI_W), modifiers: [.control, .option])!
    #endif
    #if FRIDAY_TRIAL
    static let optionTab = Shortcut(keyCode: UInt16(kVK_ANSI_1), modifiers: [.control, .option])!
    static let defaultSnip = Shortcut(keyCode: UInt16(kVK_ANSI_2), modifiers: [.control, .option])!
    static let defaultPin = Shortcut(keyCode: UInt16(kVK_ANSI_3), modifiers: [.control, .option])!
    static let defaultMemory = Shortcut(keyCode: UInt16(kVK_ANSI_4), modifiers: [.control, .option])!
    static let defaultHistory = Shortcut(keyCode: UInt16(kVK_ANSI_5), modifiers: [.control, .option])!
    #else
    static let optionTab = Shortcut(keyCode: UInt16(kVK_Tab), modifiers: .option)!
    static let defaultSnip = Shortcut(keyCode: UInt16(kVK_ANSI_A), modifiers: [.option, .shift])!
    static let defaultMemory = Shortcut(keyCode: UInt16(kVK_ANSI_M), modifiers: [.option, .shift])!
    static let defaultHistory = Shortcut(keyCode: UInt16(kVK_ANSI_V), modifiers: [.command, .shift])!
    static let defaultPin = Shortcut(keyCode: UInt16(kVK_ANSI_V), modifiers: [.option, .shift])!

    #endif

    init?(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) {
        // 忽略 Caps Lock、方向键自带的 Fn / 数字键盘标记及左右修饰键差异。
        let flags = modifiers.intersection([.control, .option, .shift, .command])
        let base = flags.subtracting(.shift)
        guard !base.isEmpty, Self.keyNames[Int(keyCode)] != nil,
              !(keyCode == kVK_Tab && base == .command) else { return nil }
        self.keyCode = keyCode
        self.modifiers = flags
    }

    // Shift 可临时改变切换方向。松开它不应提前确认窗口。
    var holdModifiers: NSEvent.ModifierFlags { modifiers.subtracting(.shift) }

    // 常用键交给系统菜单排版，无法用单个字符表示的键位保留原标签。
    var menuKey: String? {
        switch Int(keyCode) {
        case kVK_Tab: return "\t"
        case kVK_Space: return " "
        case kVK_Return: return "\r"
        case kVK_Escape: return "\u{1b}"
        default:
            guard let key = Self.keyNames[Int(keyCode)], key.count == 1,
                  key.first?.isASCII == true else { return nil }
            return key.lowercased()
        }
    }

    var label: String {
        var prefix = ""
        if modifiers.contains(.control) { prefix += "⌃" }
        if modifiers.contains(.option) { prefix += "⌥" }
        if modifiers.contains(.shift) { prefix += "⇧" }
        if modifiers.contains(.command) { prefix += "⌘" }
        return prefix + " " + Self.keyNames[Int(keyCode)]!
    }

    fileprivate var carbonFlags: UInt32 {
        var flags = 0
        if modifiers.contains(.control) { flags |= controlKey }
        if modifiers.contains(.option) { flags |= optionKey }
        if modifiers.contains(.shift) { flags |= shiftKey }
        if modifiers.contains(.command) { flags |= cmdKey }
        return UInt32(flags)
    }

    private enum CodingKeys: String, CodingKey { case keyCode, modifiers }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let key = try values.decode(UInt16.self, forKey: .keyCode)
        let raw = try values.decode(UInt.self, forKey: .modifiers)
        guard let shortcut = Shortcut(keyCode: key, modifiers: .init(rawValue: raw)) else {
            throw DecodingError.dataCorruptedError(forKey: .keyCode, in: values, debugDescription: "快捷键无效或已由系统保留")
        }
        self = shortcut
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(keyCode, forKey: .keyCode)
        try values.encode(modifiers.rawValue, forKey: .modifiers)
    }

    // 按物理键位记录，避免中文输入法或 Option 产生的特殊字符改变快捷键。
    private static let keyNames: [Int: String] = {
        var keys = [
            kVK_Tab: "Tab", kVK_Space: "空格", kVK_Return: "↩", kVK_Escape: "Esc",
            kVK_Delete: "⌫", kVK_ForwardDelete: "⌦", kVK_Home: "↖", kVK_End: "↘",
            kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_LeftArrow: "←", kVK_RightArrow: "→",
            kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_ANSI_Equal: "=", kVK_ANSI_Minus: "-",
            kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]", kVK_ANSI_Backslash: "\\",
            kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'", kVK_ANSI_Grave: "`",
            kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/", kVK_ISO_Section: "§",
            kVK_JIS_Yen: "¥", kVK_JIS_Underscore: "_", kVK_JIS_KeypadComma: "小键盘 ,",
            kVK_ANSI_KeypadDecimal: "小键盘 .", kVK_ANSI_KeypadMultiply: "小键盘 ×",
            kVK_ANSI_KeypadPlus: "小键盘 +", kVK_ANSI_KeypadDivide: "小键盘 ÷",
            kVK_ANSI_KeypadMinus: "小键盘 -", kVK_ANSI_KeypadEquals: "小键盘 =",
            kVK_ANSI_KeypadEnter: "小键盘 ⌤", kVK_ANSI_KeypadClear: "小键盘 ⌧"
        ]
        let letters = [
            kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G,
            kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N,
            kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U,
            kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X, kVK_ANSI_Y, kVK_ANSI_Z
        ]
        let digits = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
                      kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        let pad = [kVK_ANSI_Keypad0, kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3, kVK_ANSI_Keypad4,
                   kVK_ANSI_Keypad5, kVK_ANSI_Keypad6, kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9]
        let functions = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                         kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        for (code, character) in zip(letters, "ABCDEFGHIJKLMNOPQRSTUVWXYZ") { keys[code] = String(character) }
        for (number, code) in digits.enumerated() { keys[code] = String(number) }
        for (number, code) in pad.enumerated() { keys[code] = "小键盘 \(number)" }
        for (index, code) in functions.enumerated() { keys[code] = "F\(index + 1)" }
        return keys
    }()
}

/// 所有注册和回调均在主线程进行。
final class GlobalHotKey {
    var onPress: ((HotKeyAction, Bool) -> Void)?

    private static let signature: OSType = 0x5750656B // WPeK
    private var handler: EventHandlerRef?
    private struct Binding {
        let ref: EventHotKeyRef
        let action: HotKeyAction
        let reverse: Bool
    }
    private var bindings: [UInt32: Binding] = [:]

    func isRegistered(_ action: HotKeyAction) -> Bool {
        bindings.values.contains { $0.action == action }
    }

    func register(_ shortcut: Shortcut, for action: HotKeyAction) -> OSStatus {
        let code = UInt32(shortcut.keyCode)
        let combinations = action.combinations(for: shortcut)
        // 仅替换当前功能的按键。包括反向键在内的所有组合都成功才提交。
        var next = bindings.filter { $0.value.action != action }
        for key in combinations where next[(code << 16) | key.carbonFlags] != nil {
            return OSStatus(eventHotKeyExistsErr)
        }
        func rollback() {
            for (id, added) in next where bindings[id] == nil { UnregisterEventHotKey(added.ref) }
        }
        for (index, key) in combinations.enumerated() {
            let flags = key.carbonFlags
            let id = (code << 16) | flags
            if let existing = bindings[id] {
                next[id] = Binding(ref: existing.ref, action: action, reverse: index > 0)
                continue
            }
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(code, flags, EventHotKeyID(signature: Self.signature, id: id),
                                             GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &ref)
            guard status == noErr, let ref else {
                rollback()
                return status == noErr ? OSStatus(eventHotKeyInvalidErr) : status
            }
            next[id] = Binding(ref: ref, action: action, reverse: index > 0)
        }

        if handler == nil {
            var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(), Self.receive, 1, &type,
                                             Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard status == noErr else {
                rollback()
                return status
            }
        }
        for (id, old) in bindings where next[id] == nil { UnregisterEventHotKey(old.ref) }
        bindings = next
        return noErr
    }

    func unregister(_ action: HotKeyAction) {
        for (id, binding) in bindings where binding.action == action {
            UnregisterEventHotKey(binding.ref)
            bindings[id] = nil
        }
    }

    func unregister() {
        for ref in bindings.values { UnregisterEventHotKey(ref.ref) }
        bindings.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    deinit { unregister() }

    private static let receive: EventHandlerUPP = { _, event, context in
        guard let event, let context else { return OSStatus(eventNotHandledErr) }
        var key = EventHotKeyID()
        let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                       nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
        guard status == noErr, key.signature == GlobalHotKey.signature else { return OSStatus(eventNotHandledErr) }
        let owner = Unmanaged<GlobalHotKey>.fromOpaque(context).takeUnretainedValue()
        guard let binding = owner.bindings[key.id] else { return OSStatus(eventNotHandledErr) }
        owner.onPress?(binding.action, binding.reverse)
        return noErr
    }
}
