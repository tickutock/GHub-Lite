import Foundation

public enum AssignmentTab: String, Sendable, Hashable {
    case command
    case key
    case system
}

public enum ButtonAction: Sendable, Hashable {
    case unset
    case disabled
    case mouse(UInt8)
    case key(modifiers: UInt8, usage: UInt8)
    case consumer(UInt16)
    case function(UInt8)
    case macro
    case unknown([UInt8])
}

public struct ButtonSlot: Identifiable, Sendable, Equatable {
    public var index: Int
    public var name: String
    public var action: ButtonAction

    public var id: Int { index }
}

public struct AssignmentChoice: Identifiable, Sendable, Hashable {
    public var title: String
    public var action: ButtonAction
    public var tab: AssignmentTab
    public var group: String

    public var id: String { "\(tab.rawValue)/\(group)/\(title)" }
}

public enum OnboardLayout {
    public static let buttonOffset = 32
    public static let shiftOffset = 96
    public static let slotSize = 4
    public static let physicalNames = MouseSpec.g703.physicalButtonNames

    public static func slots(
        in sector: [UInt8],
        shifted: Bool,
        count: Int,
        physicalNames: [String] = MouseSpec.g703.physicalButtonNames
    ) -> [ButtonSlot] {
        let origin = shifted ? shiftOffset : buttonOffset
        return (0..<count).map { index in
            let start = origin + index * slotSize
            let action: ButtonAction
            if start + slotSize <= sector.count {
                action = ButtonAction.decode(Array(sector[start..<(start + slotSize)]))
            } else {
                action = .unset
            }
            let name = index < physicalNames.count ? physicalNames[index] : "按键 \(index + 1)"
            return ButtonSlot(index: index, name: name, action: action)
        }
    }

    public static func replacing(_ sector: [UInt8], slot: Int, shifted: Bool, action: ButtonAction) -> [UInt8]? {
        let origin = shifted ? shiftOffset : buttonOffset
        let start = origin + slot * slotSize
        guard sector.count >= start + slotSize, let bytes = action.encoded else { return nil }
        var copy = sector
        copy.replaceSubrange(start..<(start + slotSize), with: bytes)
        return copy
    }
}

public enum ProfileCRC {
    /// CRC-16/CCITT-FALSE, the checksum stored at the end of an onboard profile sector.
    public static func ccittFalse(_ bytes: [UInt8]) -> UInt16 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 {
                if crc & 0x8000 != 0 {
                    crc = (crc << 1) ^ 0x1021
                } else {
                    crc <<= 1
                }
            }
        }
        return crc
    }

    public static func matches(_ sector: [UInt8]) -> Bool {
        guard sector.count >= 2 else { return false }
        let stored = UInt16(sector[sector.count - 2]) << 8 | UInt16(sector[sector.count - 1])
        return stored == ccittFalse(Array(sector.dropLast(2)))
    }

    public static func stamp(_ sector: [UInt8]) -> [UInt8] {
        guard sector.count >= 2 else { return sector }
        var copy = sector
        let crc = ccittFalse(Array(copy.dropLast(2)))
        copy[copy.count - 2] = UInt8(crc >> 8)
        copy[copy.count - 1] = UInt8(crc & 0xFF)
        return copy
    }
}

extension ButtonAction {
    public static func decode(_ bytes: [UInt8]) -> ButtonAction {
        guard bytes.count >= 4 else { return .unknown(bytes) }
        let word = Array(bytes.prefix(4))
        if word.allSatisfy({ $0 == 0xFF }) { return .unset }
        switch word[0] >> 4 {
        case 0x0, 0x1:
            return .macro
        case 0x8:
            switch word[1] {
            case 0x00:
                return .disabled
            case 0x01:
                return .mouse(word[3])
            case 0x02:
                return .key(modifiers: word[2], usage: word[3])
            case 0x03:
                return .consumer(UInt16(word[2]) << 8 | UInt16(word[3]))
            default:
                return .unknown(word)
            }
        case 0x9:
            return .function(word[1])
        default:
            return .unknown(word)
        }
    }

    public var encoded: [UInt8]? {
        switch self {
        case .unset:
            return [0xFF, 0xFF, 0xFF, 0xFF]
        case .disabled:
            return [0x80, 0x00, 0xFF, 0xFF]
        case let .mouse(usage):
            return [0x80, 0x01, 0x00, usage]
        case let .key(modifiers, usage):
            return [0x80, 0x02, modifiers, usage]
        case let .consumer(usage):
            return [0x80, 0x03, UInt8(usage >> 8), UInt8(usage & 0xFF)]
        case let .function(id):
            return [0x90, id, 0xFF, 0xFF]
        case .macro, .unknown:
            return nil
        }
    }
}

public enum AssignmentText {
    public static func title(_ action: ButtonAction) -> String {
        if let choice = AssignmentCatalog.all.first(where: { $0.action == action }) {
            return choice.title
        }
        switch action {
        case .unset:
            return "未设置"
        case .disabled:
            return "禁用"
        case let .mouse(usage):
            return "鼠标按键 \(usage)"
        case let .key(modifiers, usage):
            return HIDKey.label(modifiers: modifiers, usage: usage)
        case let .consumer(usage):
            return String(format: "媒体 %04X", usage)
        case let .function(id):
            return String(format: "功能 %02X", id)
        case .macro:
            return "宏"
        case .unknown:
            return "未识别"
        }
    }

    public static func summary(_ slots: [ButtonSlot], prefix: String) -> String {
        let body = slots.map { "\($0.name)=\(title($0.action))" }.joined(separator: " ")
        return "\(prefix) \(body)"
    }
}

public enum AssignmentCatalog {
    public static let all: [AssignmentChoice] = commands + system

    public static let commands: [AssignmentChoice] = [
        // The last byte is a bit mask, not a button index: 1 left, 2 right, 4 middle, 8 back, 16 forward.
        // Value 3 is left+right, so the mouse treats it as a right click.
        choice("左键", .mouse(0x01), .command, "鼠标"),
        choice("右键", .mouse(0x02), .command, "鼠标"),
        choice("中键", .mouse(0x04), .command, "鼠标"),
        choice("后退", .mouse(0x08), .command, "鼠标"),
        choice("前进", .mouse(0x10), .command, "鼠标"),
        choice("滚轮上", .function(0x11), .command, "滚轮"),
        choice("滚轮下", .function(0x10), .command, "滚轮"),
        choice("滚轮左", .function(0x01), .command, "滚轮"),
        choice("滚轮右", .function(0x02), .command, "滚轮"),
        choice("DPI 上", .function(0x03), .command, "灵敏度"),
        choice("DPI 下", .function(0x04), .command, "灵敏度"),
        choice("DPI 循环", .function(0x05), .command, "灵敏度"),
        choice("DPI 默认", .function(0x06), .command, "灵敏度"),
        choice("按住 DPI", .function(0x07), .command, "灵敏度"),
        choice("G-Shift", .function(0x0B), .command, "设备"),
        choice("切换配置", .function(0x0A), .command, "设备"),
        choice("电量", .function(0x0C), .command, "设备"),
        choice("播放 / 暂停", .consumer(0x00CD), .command, "媒体"),
        choice("停止", .consumer(0x00B7), .command, "媒体"),
        choice("上一首", .consumer(0x00B6), .command, "媒体"),
        choice("下一首", .consumer(0x00B5), .command, "媒体"),
        choice("音量加", .consumer(0x00E9), .command, "媒体"),
        choice("音量减", .consumer(0x00EA), .command, "媒体"),
        choice("静音", .consumer(0x00E2), .command, "媒体"),
        choice("禁用", .disabled, .command, "其他"),
    ]

    public static let system: [AssignmentChoice] = [
        choice("复制", .key(modifiers: 0x08, usage: 0x06), .system, "编辑"),
        choice("剪切", .key(modifiers: 0x08, usage: 0x1B), .system, "编辑"),
        choice("粘贴", .key(modifiers: 0x08, usage: 0x19), .system, "编辑"),
        choice("撤销", .key(modifiers: 0x08, usage: 0x1D), .system, "编辑"),
        choice("重做", .key(modifiers: 0x0A, usage: 0x1D), .system, "编辑"),
        choice("锁定屏幕", .key(modifiers: 0x09, usage: 0x14), .system, "系统"),
        choice("调度中心", .key(modifiers: 0x01, usage: 0x52), .system, "系统"),
        choice("应用窗口", .key(modifiers: 0x01, usage: 0x51), .system, "系统"),
        choice("显示桌面", .key(modifiers: 0x00, usage: 0x44), .system, "系统"),
        choice("启动台", .key(modifiers: 0x00, usage: 0x3D), .system, "系统"),
        choice("Spotlight", .key(modifiers: 0x08, usage: 0x2C), .system, "系统"),
    ]

    public static func tab(for action: ButtonAction) -> AssignmentTab {
        if system.contains(where: { $0.action == action }) { return .system }
        if case .key = action { return .key }
        return .command
    }

    private static func choice(_ title: String, _ action: ButtonAction, _ tab: AssignmentTab, _ group: String) -> AssignmentChoice {
        AssignmentChoice(title: title, action: action, tab: tab, group: group)
    }
}

public enum HIDKey {
    public static func label(modifiers: UInt8, usage: UInt8) -> String {
        var text = ""
        if modifiers & 0x01 != 0 || modifiers & 0x10 != 0 { text += "⌃" }
        if modifiers & 0x04 != 0 || modifiers & 0x40 != 0 { text += "⌥" }
        if modifiers & 0x02 != 0 || modifiers & 0x20 != 0 { text += "⇧" }
        if modifiers & 0x08 != 0 || modifiers & 0x80 != 0 { text += "⌘" }
        text += name(usage)
        return text
    }

    public static func name(_ usage: UInt8) -> String {
        if let named = names[usage] { return named }
        if (0x04...0x1D).contains(usage) {
            let scalar = UnicodeScalar(Int(usage) - 0x04 + Int(("A" as UnicodeScalar).value))!
            return String(Character(scalar))
        }
        return String(format: "键%02X", usage)
    }

    public static func modifiers(command: Bool, shift: Bool, option: Bool, control: Bool) -> UInt8 {
        var bits: UInt8 = 0
        if control { bits |= 0x01 }
        if shift { bits |= 0x02 }
        if option { bits |= 0x04 }
        if command { bits |= 0x08 }
        return bits
    }

    public static func usage(forMacKeyCode keyCode: UInt16) -> UInt8? {
        macToHID[keyCode]
    }

    public static func isModifier(macKeyCode keyCode: UInt16) -> Bool {
        [54, 55, 56, 57, 58, 59, 60, 61, 62, 63].contains(keyCode)
    }

    private static let names: [UInt8: String] = [
        0x28: "回车",
        0x29: "Esc",
        0x2A: "删除",
        0x2B: "Tab",
        0x2C: "空格",
        0x2D: "-",
        0x2E: "=",
        0x2F: "[",
        0x30: "]",
        0x31: "\\",
        0x33: ";",
        0x34: "'",
        0x35: "`",
        0x36: ",",
        0x37: ".",
        0x38: "/",
        0x3A: "F1",
        0x3B: "F2",
        0x3C: "F3",
        0x3D: "F4",
        0x3E: "F5",
        0x3F: "F6",
        0x40: "F7",
        0x41: "F8",
        0x42: "F9",
        0x43: "F10",
        0x44: "F11",
        0x45: "F12",
        0x4F: "→",
        0x50: "←",
        0x51: "↓",
        0x52: "↑",
    ]

    private static let macToHID: [UInt16: UInt8] = [
        0x00: 0x04, 0x0B: 0x05, 0x08: 0x06, 0x02: 0x07, 0x0E: 0x08, 0x03: 0x09,
        0x05: 0x0A, 0x04: 0x0B, 0x22: 0x0C, 0x26: 0x0D, 0x28: 0x0E, 0x25: 0x0F,
        0x2E: 0x10, 0x2D: 0x11, 0x1F: 0x12, 0x23: 0x13, 0x0C: 0x14, 0x0F: 0x15,
        0x01: 0x16, 0x11: 0x17, 0x20: 0x18, 0x09: 0x19, 0x0D: 0x1A, 0x07: 0x1B,
        0x10: 0x1C, 0x06: 0x1D,
        0x12: 0x1E, 0x13: 0x1F, 0x14: 0x20, 0x15: 0x21, 0x17: 0x22, 0x16: 0x23,
        0x1A: 0x24, 0x1C: 0x25, 0x19: 0x26, 0x1D: 0x27,
        0x31: 0x2C, 0x24: 0x28, 0x30: 0x2B, 0x33: 0x2A, 0x35: 0x29,
        0x1B: 0x2D, 0x18: 0x2E, 0x21: 0x2F, 0x1E: 0x30, 0x2A: 0x31, 0x29: 0x33,
        0x27: 0x34, 0x32: 0x35, 0x2B: 0x36, 0x2F: 0x37, 0x2C: 0x38,
        0x7B: 0x50, 0x7C: 0x4F, 0x7D: 0x51, 0x7E: 0x52,
        0x7A: 0x3A, 0x78: 0x3B, 0x63: 0x3C, 0x76: 0x3D, 0x60: 0x3E, 0x61: 0x3F,
        0x62: 0x40, 0x64: 0x41, 0x65: 0x42, 0x6D: 0x43, 0x67: 0x44, 0x6F: 0x45,
    ]
}
