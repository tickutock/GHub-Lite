import Foundation

public enum HIDPPError: Error, Equatable, CustomStringConvertible {
    case notOpen
    case timeout
    case device(code: UInt8, payload: [UInt8])
    case transport(Int32)
    case missingFeature(UInt16)
    case profile(String)
    case unexpected

    public var description: String {
        switch self {
        case .notOpen:
            return "HID 接口没有打开"
        case .timeout:
            return "鼠标没有回应"
        case let .device(code, payload):
            return String(format: "设备拒绝了指令，错误码 0x%02X，数据 %@", code, hex(payload))
        case let .transport(code):
            switch code {
            case Int32(bitPattern: 0xE00002C5): // kIOReturnExclusiveAccess
                return "HID 接口正被其他应用占用（如罗技 G HUB），请先退出冲突应用后重试"
            case Int32(bitPattern: 0xE00002E2): // kIOReturnNotPermitted
                return "缺少输入监控权限，请在「系统设置 → 隐私与安全性 → 输入监控」中允许 GHub Lite"
            case Int32(bitPattern: 0xE00002CD): // kIOReturnNotOpen
                return "HID 接口没有打开"
            case Int32(bitPattern: 0xE00002D9): // kIOReturnNotAttached
                return "未检测到罗技接收器或设备已断开"
            default:
                return String(format: "HID 通信失败，IOReturn 0x%08X", code)
            }
        case let .missingFeature(id):
            return String(format: "这只鼠标没有特征 0x%04X", id)
        case let .profile(message):
            return message
        case .unexpected:
            return "收到了无法识别的回应"
        }
    }
}

public func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
}

public struct HIDPPIncomingReport: Equatable, Sendable {
    public let deviceIndex: UInt8
    public let featureIndex: UInt8
    public let function: UInt8
    public let softwareID: UInt8
    public let params: [UInt8]
    public let isError: Bool
    public let errorCode: UInt8

    public static func parse(_ bytes: [UInt8]) -> HIDPPIncomingReport? {
        var body = bytes
        if let first = body.first, first == 0x10 || first == 0x11 {
            body.removeFirst()
        }
        guard body.count >= 3 else { return nil }
        let deviceIndex = body[0]
        let featureIndex = body[1]
        let params = Array(body.dropFirst(3))
        if featureIndex == 0xFF, params.count >= 2 {
            // HID++ 2.0 error: [devIdx, 0xFF, offendingFeature, (fn << 4) | swID, errorCode, ...]
            return HIDPPIncomingReport(
                deviceIndex: deviceIndex,
                featureIndex: body[2],
                function: params[0] >> 4,
                softwareID: params[0] & 0x0F,
                params: [deviceIndex] + params,
                isError: true,
                errorCode: params[1]
            )
        }
        if featureIndex == 0xFF || featureIndex == 0x8F {
            let code = params.count > 1 ? params[1] : (params.first ?? 0xFF)
            return HIDPPIncomingReport(
                deviceIndex: deviceIndex,
                featureIndex: featureIndex,
                function: body[2] >> 4,
                softwareID: body[2] & 0x0F,
                params: [deviceIndex] + params,
                isError: true,
                errorCode: code
            )
        }
        return HIDPPIncomingReport(
            deviceIndex: deviceIndex,
            featureIndex: featureIndex,
            function: body[2] >> 4,
            softwareID: body[2] & 0x0F,
            params: params,
            isError: false,
            errorCode: 0
        )
    }

    public func matches(deviceIndex: UInt8, featureIndex: UInt8, function: UInt8, softwareID: UInt8) -> Bool {
        guard self.deviceIndex == deviceIndex else { return false }
        if isError && (self.featureIndex == 0x8F || self.featureIndex == 0xFF) {
            // Fallback for HID++ 1.0 or truncated error frames without full HID++ 2.0 header
            return self.softwareID == softwareID || self.featureIndex == 0x8F
        }
        return self.featureIndex == featureIndex
            && self.function == function
            && self.softwareID == softwareID
    }
}

public enum DpiList {
    /// HID++ 0x2201 list: big-endian words, 0x0000 ends the list.
    /// A word whose top three bits are 111 is a step; the words around it are the range.
    public static func values(from parameters: [UInt8]) -> [UInt16] {
        var words: [UInt16] = []
        var index = 1
        while index + 1 < parameters.count {
            let word = UInt16(parameters[index]) << 8 | UInt16(parameters[index + 1])
            index += 2
            if word == 0 { break }
            words.append(word)
        }
        return expand(words)
    }

    public static func expand(_ words: [UInt16]) -> [UInt16] {
        var values: [UInt16] = []
        var index = 0
        while index < words.count {
            let word = words[index]
            if word >> 13 == 0b111 {
                let step = word & 0x1FFF
                guard step > 0, index > 0, index + 1 < words.count else { break }
                let start = words[index - 1]
                let end = words[index + 1]
                if end >= start {
                    var dpi = start
                    while dpi < end {
                        dpi += step
                        if dpi > end { break }
                        if dpi != start { values.append(dpi) }
                    }
                    if values.last != end { values.append(end) }
                }
                index += 2
            } else {
                values.append(word)
                index += 1
            }
        }
        return values
    }
}

public enum DpiGears {
    public static let count = 4
    public static let minimum = 100
    public static let maximum = 25600
    public static let step = 50

    public static func values(from head: [UInt8]) -> [Int] {
        (0..<count).map { index in
            let offset = 3 + index * 2
            guard offset + 1 < head.count else { return 0 }
            return Int(UInt16(head[offset]) | (UInt16(head[offset + 1]) << 8))
        }
    }

    public static func write(_ values: [Int], active: Int, into bytes: inout [UInt8]) {
        guard bytes.count >= 11 else { return }
        if (0..<count).contains(active) {
            bytes[1] = UInt8(active)
        }
        for index in 0..<count {
            let dpi = index < values.count ? values[index] : 0
            bytes[3 + index * 2] = UInt8(dpi & 0xFF)
            bytes[4 + index * 2] = UInt8((dpi >> 8) & 0xFF)
        }
    }

    public static func snapped(_ raw: Int) -> Int? {
        guard raw > 0 else { return nil }
        let clamped = min(max(raw, minimum), maximum)
        return ((clamped + step / 2) / step) * step
    }

    /// The gear that matches the mouse's live sensitivity. The device slot wins when it holds that value.
    public static func matching(dpi: Int, slot: Int, gears: [Int]) -> Int {
        if gears.indices.contains(slot), gears[slot] == dpi, dpi > 0 { return slot }
        if dpi > 0, let found = gears.firstIndex(of: dpi) { return found }
        return -1
    }
}

public enum ProfileSelection {
    public static func sector(active: UInt16, entries: [(sector: UInt16, enabled: Bool)]) -> UInt16 {
        if active != 0, entries.contains(where: { $0.sector == active }) {
            return active
        }
        if let enabled = entries.first(where: \.enabled) {
            return enabled.sector
        }
        return entries.first?.sector ?? 1
    }
}

public struct StoredProfile: Identifiable, Equatable, Sendable {
    public var sector: UInt16
    public var enabled: Bool
    public var empty: Bool

    public var id: UInt16 { sector }
    public var title: String { empty ? "空" : "配置 \(sector)" }
}

public enum LightEffect: String, CaseIterable, Identifiable, Sendable {
    case off
    case solid
    case cycle
    case breathe

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .off: return "关闭"
        case .solid: return "固定"
        case .cycle: return "循环"
        case .breathe: return "呼吸"
        }
    }

    var clusterIndex: UInt8 {
        switch self {
        case .off: return 0
        case .solid: return 1
        case .cycle: return 2
        case .breathe: return 3
        }
    }

    var storedID: UInt8 {
        switch self {
        case .off: return 0x00
        case .solid: return 0x01
        case .cycle: return 0x03
        case .breathe: return 0x0A
        }
    }

    static func fromStoredID(_ id: UInt8) -> LightEffect {
        switch id {
        case 0x01: return .solid
        case 0x03: return .cycle
        case 0x0A: return .breathe
        default: return .off
        }
    }
}

public struct LightReading: Equatable, Sendable {
    public var effect: LightEffect
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8
    public var brightness: UInt8

    public init(effect: LightEffect, red: UInt8, green: UInt8, blue: UInt8, brightness: UInt8) {
        self.effect = effect
        self.red = red
        self.green = green
        self.blue = blue
        self.brightness = brightness
    }

    static func decode(_ bytes: ArraySlice<UInt8>) -> LightReading {
        let record = Array(bytes.prefix(11))
        let effect = LightEffect.fromStoredID(record.first ?? 0)
        var red = record.count > 1 ? record[1] : 255
        var green = record.count > 2 ? record[2] : 255
        var blue = record.count > 3 ? record[3] : 255
        if effect == .off && red == 0 && green == 0 && blue == 0 {
            red = 255
            green = 255
            blue = 255
        }
        let raw: UInt8
        switch effect {
        case .solid:
            raw = record.count > 4 ? record[4] : 0
        case .cycle:
            raw = record.count > 8 ? record[8] : 0
        case .breathe:
            raw = record.count > 7 ? record[7] : 0
        case .off:
            raw = 0
        }
        let brightness = effect == .off || raw == 0 ? 100 : raw
        return LightReading(effect: effect, red: red, green: green, blue: blue, brightness: brightness)
    }

    func encoded() -> [UInt8] {
        var record = [UInt8](repeating: 0, count: 11)
        record[0] = effect.storedID
        switch effect {
        case .off:
            break
        case .solid:
            record[1] = red
            record[2] = green
            record[3] = blue
            record[4] = brightness
        case .cycle:
            record[6] = 0x07
            record[7] = 0xD0
            record[8] = brightness
        case .breathe:
            record[1] = red
            record[2] = green
            record[3] = blue
            record[4] = 0x13
            record[5] = 0x88
            record[7] = brightness
        }
        return record
    }
}

public enum ReportRates {
    /// 0x8060 list byte. Bits 0...3 are 1, 2, 4 and 8 ms. Higher bits are not rates.
    public static func milliseconds(fromListByte byte: UInt8) -> [UInt8] {
        var rates: [UInt8] = []
        for shift in 0..<4 {
            if byte & (1 << shift) != 0 {
                rates.append(UInt8(1 << shift))
            }
        }
        return rates
    }

    public static func presets(supported: [Int], current: Int) -> [Int] {
        let anchors = [400, 800, 1600, 3200, 6400]
        let allowed = Set(supported)
        var shown = anchors.filter { allowed.contains($0) }
        if current > 0 && !shown.contains(current) {
            shown.append(current)
            shown.sort()
        }
        return shown
    }

    public static func hertz(milliseconds: UInt8) -> Int? {
        guard milliseconds > 0 else { return nil }
        return 1000 / Int(milliseconds)
    }
}

public struct BatteryReading: Equatable, Sendable {
    public var percentage: Int?
    public var millivolts: Int?
    public var level: String
    public var status: String

    public init(percentage: Int?, millivolts: Int?, level: String, status: String) {
        self.percentage = percentage
        self.millivolts = millivolts
        self.level = level
        self.status = status
    }
}

public struct VoltageAnchor: Equatable, Sendable {
    public let millivolts: Int
    public let percentage: Int

    public init(_ millivolts: Int, _ percentage: Int) {
        self.millivolts = millivolts
        self.percentage = percentage
    }
}

public struct MouseSpec: Equatable, Sendable {
    public let modelName: String
    public let enduranceHours: Double
    public let voltageAnchors: [VoltageAnchor]
    public let physicalButtonNames: [String]
    public let lightZoneNames: [String]
    public let lightZoneOffset: Int
    public let lightZoneCount: Int
    public let lightRecordLength: Int

    public init(
        modelName: String,
        enduranceHours: Double,
        voltageAnchors: [VoltageAnchor],
        physicalButtonNames: [String],
        lightZoneNames: [String],
        lightZoneOffset: Int,
        lightZoneCount: Int,
        lightRecordLength: Int
    ) {
        self.modelName = modelName
        self.enduranceHours = enduranceHours
        self.voltageAnchors = voltageAnchors
        self.physicalButtonNames = physicalButtonNames
        self.lightZoneNames = lightZoneNames
        self.lightZoneOffset = lightZoneOffset
        self.lightZoneCount = lightZoneCount
        self.lightRecordLength = lightRecordLength
    }

    public static let g703 = MouseSpec(
        modelName: "G703 LIGHTSPEED",
        enduranceHours: 35.0,
        voltageAnchors: [
            VoltageAnchor(4186, 100), VoltageAnchor(4086, 92), VoltageAnchor(4021, 84), VoltageAnchor(3961, 76),
            VoltageAnchor(3909, 68), VoltageAnchor(3859, 60), VoltageAnchor(3819, 52), VoltageAnchor(3789, 44),
            VoltageAnchor(3766, 36), VoltageAnchor(3743, 28), VoltageAnchor(3716, 20), VoltageAnchor(3681, 12),
            VoltageAnchor(3625, 4), VoltageAnchor(3479, 0),
        ],
        physicalButtonNames: ["左键", "右键", "中键", "后退", "前进", "DPI"],
        lightZoneNames: ["主区域", "品牌标识"],
        lightZoneOffset: 208,
        lightZoneCount: 2,
        lightRecordLength: 11
    )
}

public enum BatteryText {
    public static func level(byte: UInt8) -> String {
        switch byte {
        case 1: return "电量极低"
        case 2: return "电量低"
        case 4: return "电量充足"
        case 8: return "电量满"
        default: return "电量未知"
        }
    }

    /// Remaining charge from cell voltage. Anchors follow the device's discharge energy, sampled sparsely.
    public static func remaining(millivolts: Int, spec: MouseSpec = .g703) -> Int {
        let anchors = spec.voltageAnchors
        guard let first = anchors.first, let last = anchors.last else { return 0 }
        if millivolts >= first.millivolts { return first.percentage }
        if millivolts <= last.millivolts { return last.percentage }
        for index in 0..<(anchors.count - 1) {
            let upper = anchors[index]
            let lower = anchors[index + 1]
            if millivolts <= upper.millivolts && millivolts >= lower.millivolts {
                let span = upper.millivolts - lower.millivolts
                guard span > 0 else { return upper.percentage }
                return upper.percentage - (upper.percentage - lower.percentage) * (upper.millivolts - millivolts) / span
            }
        }
        return 0
    }

    /// Charging raises the terminal voltage above the discharge curve, so a few seconds on the cable can read as 100%.
    /// Keep the last percentage taken while discharging until the cable is unplugged.
    public static func percentage(millivolts: Int, charging: Bool, remembered: Int?, spec: MouseSpec = .g703) -> Int {
        if charging {
            return remembered ?? min(remaining(millivolts: millivolts, spec: spec), 99)
        }
        return remaining(millivolts: millivolts, spec: spec)
    }

    public static func chargeWord(millivolts: Int) -> String {
        switch millivolts {
        case 4050...:
            return "电量充足"
        case 3850..<4050:
            return "电量中等"
        case 3600..<3850:
            return "电量偏低"
        default:
            return "电量不足"
        }
    }

    /// Estimated time from the published full-charge endurance of this mouse.
    /// Charge fraction scales the result. 1000 Hz with all lights fully on is the reference load.
    public static func remainingMinutes(percentage: Int, reportRateHertz: Int?, lightLoads: [Int], spec: MouseSpec = .g703) -> Int {
        let percent = min(max(percentage, 0), 100)
        let rate = rateLoad(reportRateHertz)
        let lightCount = max(lightLoads.count, 1)
        let lights = lightLoads.reduce(0.0) { sum, load in
            sum + min(max(Double(load), 0), 100) / 100
        } / Double(lightCount)
        let drain = 0.72 * rate + 0.28 * lights
        let hours = spec.enduranceHours * Double(percent) / 100 / max(drain, 0.35)
        return Int((hours * 60).rounded())
    }

    public static func runtimeText(percentage: Int?, status: String, reportRateHertz: Int?, lightLoads: [Int], spec: MouseSpec = .g703) -> String? {
        guard let percentage else { return nil }
        if status == "已充满" { return "已充满" }
        if isCharging(status) {
            let minutes = (100 - min(max(percentage, 0), 100)) * 120 / 100
            if minutes <= 0 { return "充电中" }
            return "充满约 \(clock(minutes))"
        }
        if percentage <= 0 { return "电量耗尽" }
        return "剩余约 \(clock(remainingMinutes(percentage: percentage, reportRateHertz: reportRateHertz, lightLoads: lightLoads, spec: spec)))"
    }

    private static func isCharging(_ status: String) -> Bool {
        status == "充电中" || status == "即将充满" || status == "慢充"
    }

    private static func rateLoad(_ hertz: Int?) -> Double {
        switch hertz {
        case 125: return 0.75
        case 250: return 0.84
        case 500: return 0.90
        case 1000: return 1
        case let value? where value > 0:
            let span = min(max(Double(value), 125), 1000)
            return 0.75 + (span - 125) / (1000 - 125) * 0.25
        default:
            return 1
        }
    }

    private static func clock(_ minutes: Int) -> String {
        if minutes <= 0 { return "不足 1 分钟" }
        let days = minutes / (24 * 60)
        let hours = (minutes % (24 * 60)) / 60
        let mins = minutes % 60
        if days > 0 {
            return hours > 0 ? "\(days) 天 \(hours) 小时" : "\(days) 天"
        }
        if hours > 0 {
            return mins > 0 ? "\(hours) 小时 \(mins) 分" : "\(hours) 小时"
        }
        return "\(mins) 分钟"
    }

    public static func status(byte: UInt8) -> String {
        switch byte {
        case 0: return "放电中"
        case 1: return "充电中"
        case 2: return "即将充满"
        case 3: return "已充满"
        case 4: return "慢充"
        case 5: return "电池无效"
        case 6: return "温度异常"
        case 7: return "充电异常"
        default: return "状态未知"
        }
    }
}

public struct MouseButton: Identifiable, Equatable, Sendable {
    public let index: Int
    public let controlID: UInt16
    public let taskID: UInt16
    public let flags: UInt16
    public let group: UInt8
    public let groupMask: UInt8
    public var mappedTo: UInt16

    public var id: UInt16 { controlID }

    public var canRemap: Bool { groupMask != 0 }

    public init(index: Int, controlID: UInt16, taskID: UInt16, flags: UInt16, group: UInt8, groupMask: UInt8, mappedTo: UInt16) {
        self.index = index
        self.controlID = controlID
        self.taskID = taskID
        self.flags = flags
        self.group = group
        self.groupMask = groupMask
        self.mappedTo = mappedTo
    }
}

public enum ControlNames {
    private static let names: [UInt16: String] = [
        0x0050: "左键",
        0x0051: "右键",
        0x0052: "中键",
        0x0053: "后退",
        0x0056: "前进",
        0x005B: "滚轮左",
        0x005D: "滚轮右",
        0x00C3: "DPI 上",
        0x00C4: "DPI 下",
        0x00C5: "DPI 循环",
        0x00D7: "G-Shift",
        0x00BA: "侧键",
    ]

    public static func name(_ controlID: UInt16) -> String {
        if let known = names[controlID] {
            return known
        }
        return String(format: "按键 %04X", controlID)
    }
}
