import Foundation

public struct MouseSnapshot: Equatable, Sendable {
    public var name: String
    public var productID: Int
    public var deviceIndex: UInt8
    public var battery: BatteryReading
    public var dpi: Int
    public var defaultDpi: Int
    public var dpiChoices: [Int]
    public var dpiGears: [Int]
    public var activeGear: Int
    public var profiles: [StoredProfile]
    public var activeProfile: UInt16
    public var reportRateHertz: Int?
    public var reportRateChoices: [Int]
    public var buttons: [MouseButton]
    public var buttonNote: String
    public var baseSlots: [ButtonSlot]
    public var shiftSlots: [ButtonSlot]
    public var onboardMode: Bool
    public var lights: [LightReading]
    public var spec: MouseSpec
}

public struct ProfileReading: Sendable {
    public var dpi: Int
    public var gears: [Int]
    public var activeGear: Int
    public var profiles: [StoredProfile]
    public var activeProfile: UInt16
    public var reportRateHertz: Int?
    public var baseSlots: [ButtonSlot]
    public var shiftSlots: [ButtonSlot]
    public var lights: [LightReading]
    public var onboardMode: Bool
    public var buttonNote: String
}

public struct MouseLive: Equatable, Sendable {
    public var battery: BatteryReading
    public var dpi: Int
    public var dpiSlot: Int
    public var reportRateHertz: Int?
    public var activeProfile: UInt16
}

public actor MouseSession {
    private let transport: HIDPPTransport
    public let spec: MouseSpec
    private var deviceIndex: UInt8 = 0xFF
    private var featureIndex: [UInt16: UInt8] = [:]
    private var featureVersion: [UInt16: UInt8] = [:]
    private var missingFeatures: Set<UInt16> = []
    private var dischargePercentage: Int?
    private var dischargeMillivolts: Int?
    private var wasCharging = false

    public init(transport: HIDPPTransport, spec: MouseSpec = .g703) {
        self.transport = transport
        self.spec = spec
    }

    public func ensureReady() async throws {
        if deviceIndex != 0xFF, !featureIndex.isEmpty { return }
        _ = try await discover()
    }

    public func invalidate() {
        deviceIndex = 0xFF
        featureIndex.removeAll()
        featureVersion.removeAll()
        missingFeatures.removeAll()
    }

    public func discover() async throws -> UInt8 {
        let indexes: [UInt8] = [0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x00, 0xFF]
        var found: UInt8?
        for index in indexes {
            deviceIndex = index
            featureIndex.removeAll()
            featureVersion.removeAll()
            missingFeatures.removeAll()
            do {
                _ = try await featureCall(0x0000, function: 1)
                if (try? await resolve(0x2201)) != nil {
                    found = index
                    break
                }
            } catch {
                continue
            }
        }
        guard let found else { throw HIDPPError.timeout }
        deviceIndex = found
        return found
    }

    public func profileReading() async throws -> ProfileReading {
        try await ensureReady()
        let dpi = try await dpiReading()
        let rates = try await reportRates()
        let profile = try await profileState()
        let gears = profile.gears
        return ProfileReading(
            dpi: dpi.current,
            gears: gears,
            activeGear: DpiGears.matching(dpi: dpi.current, slot: profile.activeGear, gears: gears),
            profiles: profile.profiles,
            activeProfile: profile.activeProfile,
            reportRateHertz: rates.current,
            baseSlots: profile.base,
            shiftSlots: profile.shift,
            lights: profile.lights,
            onboardMode: profile.onboard,
            buttonNote: profile.note
        )
    }

    public func readBattery() async throws -> BatteryReading {
        if deviceIndex == 0xFF {
            _ = try await discover()
        }
        return try await battery()
    }

    public func liveReading() async throws -> MouseLive {
        if deviceIndex == 0xFF {
            _ = try await discover()
        }
        let battery = try await battery()
        let dpi = try await dpiReading()
        var slot = -1
        var active: UInt16 = 0
        if (try? await resolve(0x8100)) != nil {
            let feature = try await resolve(0x8100)
            let slotBytes = try await indexCall(feature, function: 0x0B)
            let rawSlot = Int(slotBytes.first ?? 0xFF)
            slot = (0..<DpiGears.count).contains(rawSlot) ? rawSlot : -1
            let activeBytes = try await indexCall(feature, function: 4, long: true)
            if activeBytes.count >= 2 {
                active = UInt16(activeBytes[0]) << 8 | UInt16(activeBytes[1])
            }
        }
        let rate = try? await reportRates()
        return MouseLive(
            battery: battery,
            dpi: dpi.current,
            dpiSlot: slot,
            reportRateHertz: rate?.current,
            activeProfile: active
        )
    }

    public func snapshot() async throws -> MouseSnapshot {
        try await ensureReady()
        let name = try await deviceName()
        let battery = try await battery()
        let dpi = try await dpiReading()
        let rates = try await reportRates()
        let buttons = (try? await buttons()) ?? []
        let profile = try? await profileState()
        let baseSlots = profile?.base ?? []
        let shiftSlots = profile?.shift ?? []
        let buttonNote = profile?.note ?? "板载按键表暂时读不到。"
        return MouseSnapshot(
            name: name,
            productID: transport.endpoint?.productID ?? 0,
            deviceIndex: deviceIndex,
            battery: battery,
            dpi: dpi.current,
            defaultDpi: dpi.fallback,
            dpiChoices: dpi.choices,
            dpiGears: profile?.gears ?? [],
            activeGear: DpiGears.matching(dpi: dpi.current, slot: profile?.activeGear ?? -1, gears: profile?.gears ?? []),
            profiles: profile?.profiles ?? [],
            activeProfile: profile?.activeProfile ?? 0,
            reportRateHertz: rates.current,
            reportRateChoices: rates.choices,
            buttons: buttons,
            buttonNote: buttonNote,
            baseSlots: baseSlots,
            shiftSlots: shiftSlots,
            onboardMode: profile?.onboard ?? false,
            lights: profile?.lights ?? [],
            spec: spec
        )
    }

    public func writeButton(slot: Int, shifted: Bool, action: ButtonAction) async throws {
        guard action.encoded != nil else { throw HIDPPError.profile("宏不在这一版里，这个按键保持原样。") }
        let feature = try await resolve(0x8100)
        let header = try await profileHeader(feature)
        let sector = try await readSector(header.sector, size: header.size, feature: feature)
        guard ProfileCRC.matches(sector) else {
            throw HIDPPError.profile("板载配置校验没有通过，没有写入。")
        }
        guard var edited = OnboardLayout.replacing(sector, slot: slot, shifted: shifted, action: action) else {
            throw HIDPPError.profile("这个按键位置超出了板载配置。")
        }
        if let gear = await liveGearIndex(in: edited), edited.count > 1 {
            edited[1] = UInt8(gear)
        }
        edited = ProfileCRC.stamp(edited)
        try await writeSector(header.sector, bytes: edited, feature: feature)
        let check = try await readSector(header.sector, size: header.size, feature: feature)
        let origin = (shifted ? OnboardLayout.shiftOffset : OnboardLayout.buttonOffset) + slot * OnboardLayout.slotSize
        let written = Array(check[origin..<(origin + OnboardLayout.slotSize)])
        guard written == action.encoded, ProfileCRC.matches(check) else {
            throw HIDPPError.profile("写入后读回来的按键和预期不一致。")
        }
        _ = try await indexCall(feature, function: 1, params: [0x01])
        _ = try? await indexCall(feature, function: 3, params: [UInt8(header.sector >> 8), UInt8(header.sector & 0xFF)], long: true)
    }

    public func catalogReport() async -> [String] {
        var lines: [String] = []
        do {
            _ = try await discover()
            let feature = try await resolve(0x8100)
            let mode = try await indexCall(feature, function: 2)
            let active = try await indexCall(feature, function: 4, long: true)
            let slot = try await indexCall(feature, function: 0x0B)
            lines.append("mode \(hex(mode)) active \(hex(active)) dpiSlot \(hex(slot))")
            let header = try await profileHeader(feature)
            let head = try await readRange(header.sector, start: 0, length: 16, feature: feature)
            lines.append("dpihead \(hex(head)) sector \(header.sector)")
            for sector: UInt16 in 1...5 {
                let nameBytes = try await readRange(sector, start: 160, length: 16, feature: feature)
                lines.append("profile \(sector) \(hex(nameBytes))")
            }
            let rgb = try await resolve(0x8071)
            lines.append(String(format: "8071 version %d", featureVersion[0x8071] ?? 0))
            let info = try await indexCall(rgb, function: 0, params: [0xFF, 0xFF, 0x00], long: true)
            lines.append("rgb device \(hex(info))")
            let count = Int(info.count > 2 ? info[2] : 0)
            for cluster in 0..<min(max(count, 0), 4) {
                let clusterInfo = try await indexCall(rgb, function: 0, params: [UInt8(cluster), 0xFF, 0x00], long: true)
                lines.append("rgb cluster \(cluster) \(hex(clusterInfo))")
                let effects = Int(clusterInfo.count > 4 ? clusterInfo[4] : 0)
                for effect in 0..<min(effects, 8) {
                    let effectInfo = try await indexCall(rgb, function: 0, params: [UInt8(cluster), UInt8(effect), 0x00], long: true)
                    lines.append("rgb effect \(cluster).\(effect) \(hex(effectInfo))")
                }
            }
            let sw = try await indexCall(rgb, function: 5, params: [0x00, 0x00, 0x00])
            lines.append("rgb sw \(hex(sw))")
        } catch {
            lines.append("catalog \(error)")
        }
        return lines
    }

    public func profileReport() async -> [String] {
        do {
            _ = try await discover()
            let feature = try await resolve(0x8100)
            let header = try await profileHeader(feature)
            let sector = try await readSector(header.sector, size: header.size, feature: feature)
            let state = try await profileState()
            let stored = sector.count >= 2 ? hex(Array(sector.suffix(2))) : ""
            return [state.note, "sector \(header.sector) size \(header.size) crc \(ProfileCRC.matches(sector) ? "ok" : "mismatch") tail \(stored)"]
        } catch {
            return ["profile \(error)"]
        }
    }

    public func setDpi(_ dpi: Int) async throws {
        let index = try await resolve(0x2201)
        _ = try await indexCall(index, function: 3, params: [0x00, UInt8(dpi >> 8), UInt8(dpi & 0xFF)])
    }

    public func setDpiGears(_ values: [Int], active: Int) async throws {
        let feature = try await resolve(0x8100)
        let onboard = (try await indexCall(feature, function: 2)).first == 0x01
        let header = try await profileHeader(feature)
        let stored = (0..<DpiGears.count).map { index in
            index < values.count ? values[index] : 0
        }
        try await modifySector(header.sector, size: header.size, feature: feature) { bytes in
            DpiGears.write(stored, active: active, into: &bytes)
        }
        if (0..<stored.count).contains(active), stored[active] > 0 {
            try await setDpi(stored[active])
            _ = try? await indexCall(feature, function: 0x0C, params: [UInt8(active)])
        }
        _ = try await indexCall(feature, function: 1, params: [onboard ? 0x01 : 0x02])
    }

    public func activateProfile(sector: UInt16) async throws {
        let feature = try await resolve(0x8100)
        let header = try await profileHeader(feature)
        let prefix = try await readRange(sector, start: 0, length: 2, feature: feature)
        if prefix.count >= 2 && prefix[0] == 0xFF && prefix[1] == 0xFF {
            throw HIDPPError.profile("这个配置是空的。")
        }
        let directory = try await readSector(0, size: min(header.size, 32), feature: feature)
        let needsEnable = stride(from: 0, to: directory.count - 3, by: 4).contains { offset in
            let id = UInt16(directory[offset]) << 8 | UInt16(directory[offset + 1])
            return id == sector && directory[offset + 2] == 0
        }
        if needsEnable {
            try await modifySector(0, size: header.size, feature: feature) { bytes in
                var offset = 0
                while offset + 4 <= bytes.count {
                    let id = UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
                    if id == 0xFFFF { break }
                    if id == sector { bytes[offset + 2] = 0x01 }
                    offset += 4
                }
            }
        }
        _ = try await indexCall(feature, function: 1, params: [0x01])
        _ = try await indexCall(feature, function: 3, params: [UInt8(sector >> 8), UInt8(sector & 0xFF)], long: true)
        let head = try await readRange(sector, start: 0, length: 16, feature: feature)
        if let milliseconds = head.first, [1, 2, 4, 8].contains(milliseconds) {
            try await applyStoredRate(milliseconds, sector: sector, feature: feature)
        }
        let gears = DpiGears.values(from: head)
        let index = head.count > 1 ? Int(head[1]) : -1
        if gears.indices.contains(index), gears[index] > 0 {
            try await setDpi(gears[index])
            _ = try? await indexCall(feature, function: 0x0C, params: [UInt8(index)])
        }
        try await pushStoredLights(sector: sector, feature: feature)
    }

    public func setLight(zone: Int, effect: LightEffect, red: UInt8, green: UInt8, blue: UInt8, brightness: UInt8) async throws {
        try await pushLight(zone: zone, effect: effect, red: red, green: green, blue: blue, brightness: brightness)
        let profiles = try await resolve(0x8100)
        let header = try await profileHeader(profiles)
        let record = LightReading(effect: effect, red: red, green: green, blue: blue, brightness: brightness).encoded()
        let gear = await liveGearIndex(in: try await readRange(header.sector, start: 0, length: 16, feature: profiles))
        try await modifySector(header.sector, size: header.size, feature: profiles) { bytes in
            let start = spec.lightZoneOffset + zone * spec.lightRecordLength
            guard start + record.count <= bytes.count else { return }
            for (offset, byte) in record.enumerated() {
                bytes[start + offset] = byte
            }
            if let gear, bytes.count > 1 {
                bytes[1] = UInt8(gear)
            }
        }
    }

    private func liveGearIndex(in head: [UInt8]) async -> Int? {
        let dpi = (try? await dpiReading())?.current ?? 0
        guard let feature = try? await resolve(0x8100) else { return nil }
        let slotBytes = try? await indexCall(feature, function: 0x0B)
        let slot = Int(slotBytes?.first ?? 0xFF)
        let index = DpiGears.matching(dpi: dpi, slot: slot, gears: DpiGears.values(from: head))
        return (0..<DpiGears.count).contains(index) ? index : nil
    }

    private func applyStoredRate(_ milliseconds: UInt8, sector: UInt16, feature: UInt8) async throws {
        let rateFeature = try await resolve(0x8060)
        let current = try await indexCall(rateFeature, function: 1)
        if current.first == milliseconds { return }
        _ = try await indexCall(feature, function: 1, params: [0x02])
        _ = try await indexCall(rateFeature, function: 2, params: [milliseconds])
        _ = try await indexCall(feature, function: 1, params: [0x01])
        _ = try await indexCall(feature, function: 3, params: [UInt8(sector >> 8), UInt8(sector & 0xFF)], long: true)
    }

    private func pushStoredLights(sector: UInt16, feature: UInt8) async throws {
        let lightBytes = try await readRange(
            sector,
            start: spec.lightZoneOffset,
            length: spec.lightZoneCount * spec.lightRecordLength,
            feature: feature
        )
        for zone in 0..<spec.lightZoneCount {
            let start = zone * spec.lightRecordLength
            guard start + spec.lightRecordLength <= lightBytes.count else { continue }
            let reading = LightReading.decode(lightBytes[start..<(start + spec.lightRecordLength)])
            try await pushLight(
                zone: zone,
                effect: reading.effect,
                red: reading.red,
                green: reading.green,
                blue: reading.blue,
                brightness: reading.brightness
            )
        }
    }

    private func pushLight(zone: Int, effect: LightEffect, red: UInt8, green: UInt8, blue: UInt8, brightness: UInt8) async throws {
        let rgb = try await resolve(0x8071)
        _ = try await indexCall(rgb, function: 5, params: [0x01, 0x01, 0x00])
        var payload = [UInt8](repeating: 0, count: 16)
        payload[0] = UInt8(zone)
        payload[1] = effect.clusterIndex
        switch effect {
        case .off:
            break
        case .solid:
            payload[2] = red
            payload[3] = green
            payload[4] = blue
            payload[5] = brightness
        case .cycle:
            payload[7] = 0x07
            payload[8] = 0xD0
            payload[9] = brightness
        case .breathe:
            payload[2] = red
            payload[3] = green
            payload[4] = blue
            payload[5] = 0x13
            payload[6] = 0x88
            payload[8] = brightness
        }
        payload[12] = 0x03
        do {
            _ = try await indexCall(rgb, function: 1, params: payload, long: true)
        } catch {
            payload[12] = 0x01
            _ = try await indexCall(rgb, function: 1, params: payload, long: true)
        }
    }

    public func setReportRate(hertz: Int) async throws {
        guard hertz > 0, 1000 % hertz == 0 else { throw HIDPPError.unexpected }
        let milliseconds = UInt8(1000 / hertz)
        let rateFeature = try await resolve(0x8060)
        let profiles = try await resolve(0x8100)
        let mode = try await indexCall(profiles, function: 2)
        let onboard = mode.first == 0x01
        if onboard {
            let header = try await profileHeader(profiles)
            let gear = await liveGearIndex(in: try await readRange(header.sector, start: 0, length: 16, feature: profiles))
            try await modifySector(header.sector, size: header.size, feature: profiles) { bytes in
                bytes[0] = milliseconds
                if let gear, bytes.count > 1 {
                    bytes[1] = UInt8(gear)
                }
            }
            _ = try? await indexCall(profiles, function: 3, params: [UInt8(header.sector >> 8), UInt8(header.sector & 0xFF)], long: true)
            let current = try await indexCall(rateFeature, function: 1)
            if current.first == milliseconds { return }
        }
        _ = try await indexCall(profiles, function: 1, params: [0x02])
        _ = try await indexCall(rateFeature, function: 2, params: [milliseconds])
        if onboard {
            _ = try await indexCall(profiles, function: 1, params: [0x01])
            let header = try await profileHeader(profiles)
            _ = try? await indexCall(profiles, function: 3, params: [UInt8(header.sector >> 8), UInt8(header.sector & 0xFF)], long: true)
        }
    }

    public func remap(controlID: UInt16, to targetID: UInt16) async throws {
        let index = try await resolve(0x1B04)
        let cidHi = UInt8(controlID >> 8)
        let cidLo = UInt8(controlID & 0xFF)
        let targetHi = UInt8(targetID >> 8)
        let targetLo = UInt8(targetID & 0xFF)
        _ = try await indexCall(index, function: 3, params: [cidHi, cidLo, 0x00, targetHi, targetLo])
    }

    public func probeLines() async -> [String] {
        var lines: [String] = []
        if let endpoint = transport.endpoint {
            lines.append(String(format: "hid %04X:%04X %@ usage %04X:%04X", endpoint.vendorID, endpoint.productID, endpoint.product, endpoint.usagePage, endpoint.usage))
        }
        let indexes: [UInt8] = [0x00, 0xFF, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06]
        for index in indexes {
            deviceIndex = index
            featureIndex.removeAll()
            featureVersion.removeAll()
            missingFeatures.removeAll()
            do {
                let protocolBytes = try await featureCall(0x0000, function: 1)
                lines.append(String(format: "index 0x%02X protocol %@", index, hex(protocolBytes)))
                let ids = try await featureIDs()
                lines.append("features " + ids.map { String(format: "%04X", $0) }.joined(separator: " "))
                if ids.contains(0x0005) {
                    lines.append("name " + (try await deviceName()))
                }
                if ids.contains(0x1004) {
                    let caps = try await indexCall(try await resolve(0x1004), function: 0)
                    let info = try await indexCall(try await resolve(0x1004), function: 1)
                    lines.append("battery1004 caps \(hex(caps)) info \(hex(info))")
                }
                if ids.contains(0x1001) {
                    let voltage = try await indexCall(try await resolve(0x1001), function: 0)
                    lines.append("battery1001 \(hex(voltage))")
                }
                if ids.contains(0x2201) {
                    let count = try await indexCall(try await resolve(0x2201), function: 0)
                    let list = try await indexCall(try await resolve(0x2201), function: 1, params: [0x00])
                    let current = try await indexCall(try await resolve(0x2201), function: 2, params: [0x00])
                    lines.append("dpi count \(hex(count)) list \(hex(list)) current \(hex(current))")
                }
                if ids.contains(0x8060) {
                    let list = try await indexCall(try await resolve(0x8060), function: 0)
                    let current = try await indexCall(try await resolve(0x8060), function: 1)
                    lines.append("rate8060 list \(hex(list)) current \(hex(current))")
                }
                if ids.contains(0x8061) {
                    let list = try await indexCall(try await resolve(0x8061), function: 0)
                    lines.append("rate8061 fn0 \(hex(list))")
                }
                if ids.contains(0x1B04) {
                    let countBytes = try await indexCall(try await resolve(0x1B04), function: 0)
                    let count = Int(countBytes.first ?? 0)
                    lines.append("buttons \(count)")
                    for button in 0..<min(count, 16) {
                        let info = try await indexCall(try await resolve(0x1B04), function: 1, params: [UInt8(button)])
                        lines.append(String(format: "button %d %@", button, hex(info)))
                    }
                }
            } catch {
                lines.append(String(format: "index 0x%02X %@", index, String(describing: error)))
            }
        }
        return lines
    }

    private func featureIDs() async throws -> [UInt16] {
        let featureSet = try await resolve(0x0001)
        let countBytes = try await indexCall(featureSet, function: 0)
        let count = Int(countBytes.first ?? 0)
        var ids: [UInt16] = [0x0000, 0x0001]
        for index in 0..<count {
            let bytes = try await indexCall(featureSet, function: 1, params: [UInt8(index)])
            guard bytes.count >= 2 else { continue }
            ids.append(UInt16(bytes[0]) << 8 | UInt16(bytes[1]))
        }
        return ids
    }

    private func deviceName() async throws -> String {
        let feature = try await resolve(0x0005)
        let countBytes = try await indexCall(feature, function: 0)
        let length = Int(countBytes.first ?? 0)
        var name = ""
        var offset = 0
        while offset < length {
            let chunk = try await indexCall(feature, function: 1, params: [UInt8(offset)])
            let text = String(bytes: chunk.prefix(length - offset).prefix { $0 != 0 }, encoding: .utf8) ?? ""
            if text.isEmpty { break }
            name += text
            offset += text.count
        }
        return name.isEmpty ? "G703" : name
    }

    private func battery() async throws -> BatteryReading {
        var percentage: Int?
        var level = "电量未知"
        var status = ""
        if (try? await resolve(0x1004)) != nil {
            let caps = try await indexCall(try await resolve(0x1004), function: 0)
            let info = try await indexCall(try await resolve(0x1004), function: 1)
            let hasGauge = caps.count > 1 && (caps[1] & 0x02) != 0
            if hasGauge, let raw = info.first {
                percentage = Int(raw)
            }
            if info.count > 1 { level = BatteryText.level(byte: info[1]) }
            if info.count > 2 { status = BatteryText.status(byte: info[2]) }
        }
        var millivolts: Int?
        if (try? await resolve(0x1001)) != nil {
            let voltage = try await indexCall(try await resolve(0x1001), function: 0)
            if voltage.count >= 2 {
                millivolts = Int(UInt16(voltage[0]) << 8 | UInt16(voltage[1]))
            }
            if status.isEmpty {
                status = (voltage.count > 2 && voltage[2] != 0) ? "充电中" : "放电中"
            }
        }
        let charging = status == "充电中" || status == "即将充满" || status == "慢充"
        if percentage == nil, let millivolts {
            let measured = BatteryText.remaining(millivolts: millivolts, spec: spec)
            let jumped = dischargeMillivolts.map { millivolts > $0 + 30 } ?? false
            if charging || (jumped && !wasCharging) {
                wasCharging = true
                percentage = dischargePercentage ?? min(measured, 99)
            } else {
                wasCharging = false
                percentage = measured
                dischargePercentage = measured
                dischargeMillivolts = millivolts
            }
            level = BatteryText.chargeWord(millivolts: millivolts)
        }
        return BatteryReading(percentage: percentage, millivolts: millivolts, level: level, status: status)
    }

    private func dpiReading() async throws -> (current: Int, fallback: Int, choices: [Int]) {
        let feature = try await resolve(0x2201)
        let listBytes = try await indexCall(feature, function: 1, params: [0x00])
        let supported = DpiList.values(from: listBytes).map(Int.init)
        let currentBytes = try await indexCall(feature, function: 2, params: [0x00])
        let current = currentBytes.count >= 3 ? Int(UInt16(currentBytes[1]) << 8 | UInt16(currentBytes[2])) : 0
        let fallback = currentBytes.count >= 5 ? Int(UInt16(currentBytes[3]) << 8 | UInt16(currentBytes[4])) : current
        return (current, fallback, ReportRates.presets(supported: supported, current: current))
    }

    private func reportRates() async throws -> (current: Int?, choices: [Int]) {
        guard (try? await resolve(0x8060)) != nil else { return (nil, []) }
        let feature = try await resolve(0x8060)
        let list = try await indexCall(feature, function: 0)
        let currentBytes = try await indexCall(feature, function: 1)
        let choices = ReportRates.milliseconds(fromListByte: list.first ?? 0).compactMap { ReportRates.hertz(milliseconds: $0) }
        let current = currentBytes.first.flatMap { ReportRates.hertz(milliseconds: $0) }
        return (current, choices)
    }

    private struct ProfileHeader {
        var sector: UInt16
        var size: Int
        var buttonCount: Int
        var hasShift: Bool
    }

    private struct ProfileState {
        var base: [ButtonSlot]
        var shift: [ButtonSlot]
        var onboard: Bool
        var note: String
        var crc: String
        var gears: [Int]
        var activeGear: Int
        var profiles: [StoredProfile]
        var activeProfile: UInt16
        var lights: [LightReading]
    }

    private func profileState() async throws -> ProfileState {
        let feature = try await resolve(0x8100)
        let header = try await profileHeader(feature)
        let head = try await readRange(header.sector, start: 0, length: 16, feature: feature)
        let slot = try await indexCall(feature, function: 0x0B)
        var sector = [UInt8](repeating: 0xFF, count: OnboardLayout.shiftOffset + header.buttonCount * OnboardLayout.slotSize)
        let baseBytes = try await readRange(header.sector, start: OnboardLayout.buttonOffset, length: header.buttonCount * OnboardLayout.slotSize, feature: feature)
        sector.replaceSubrange(OnboardLayout.buttonOffset..<(OnboardLayout.buttonOffset + baseBytes.count), with: baseBytes)
        if header.hasShift {
            let shiftBytes = try await readRange(header.sector, start: OnboardLayout.shiftOffset, length: header.buttonCount * OnboardLayout.slotSize, feature: feature)
            sector.replaceSubrange(OnboardLayout.shiftOffset..<(OnboardLayout.shiftOffset + shiftBytes.count), with: shiftBytes)
        }
        let base = OnboardLayout.slots(in: sector, shifted: false, count: header.buttonCount, physicalNames: spec.physicalButtonNames)
        let shift = header.hasShift ? OnboardLayout.slots(in: sector, shifted: true, count: header.buttonCount, physicalNames: spec.physicalButtonNames) : []
        let mode = try await indexCall(feature, function: 2)
        let active = try await indexCall(feature, function: 4, long: true)
        let onboard = mode.first == 0x01
        let activeProfile = active.count >= 2 ? (UInt16(active[0]) << 8 | UInt16(active[1])) : 0
        let profiles = try await storedProfiles(size: header.size, feature: feature)
        let modeText = onboard ? "板载模式" : "软件模式，保存按键后改为板载"
        let note = "\(modeText)。\(AssignmentText.summary(base, prefix: "基础"))。\(AssignmentText.summary(shift, prefix: "G-Shift"))"
        let gear = Int(slot.first ?? 0xFF)
        let lightBytes = (try? await readRange(header.sector, start: spec.lightZoneOffset, length: spec.lightZoneCount * spec.lightRecordLength, feature: feature)) ?? []
        let lights = (0..<spec.lightZoneCount).map { zone in
            let start = zone * spec.lightRecordLength
            let end = min(start + spec.lightRecordLength, lightBytes.count)
            return start < end ? LightReading.decode(lightBytes[start..<end]) : LightReading(effect: .off, red: 255, green: 255, blue: 255, brightness: 100)
        }
        return ProfileState(
            base: base,
            shift: shift,
            onboard: onboard,
            note: note,
            crc: "unread",
            gears: DpiGears.values(from: head),
            activeGear: (0..<DpiGears.count).contains(gear) ? gear : -1,
            profiles: profiles,
            activeProfile: activeProfile,
            lights: lights
        )
    }

    private func storedProfiles(size: Int, feature: UInt8) async throws -> [StoredProfile] {
        let directory = try await readSector(0, size: min(size, 32), feature: feature)
        var profiles: [StoredProfile] = []
        var offset = 0
        while offset + 4 <= directory.count {
            let sector = UInt16(directory[offset]) << 8 | UInt16(directory[offset + 1])
            if sector == 0xFFFF { break }
            let head = try await readRange(sector, start: 0, length: 2, feature: feature)
            profiles.append(StoredProfile(
                sector: sector,
                enabled: directory[offset + 2] != 0,
                empty: head.count >= 2 && head[0] == 0xFF && head[1] == 0xFF
            ))
            offset += 4
        }
        return profiles
    }

    private func profileHeader(_ feature: UInt8) async throws -> ProfileHeader {
        let descriptor = try await indexCall(feature, function: 0, long: true)
        guard descriptor.count >= 10 else { throw HIDPPError.profile("板载配置描述不完整。") }
        let buttonCount = Int(descriptor[5])
        let size = Int(UInt16(descriptor[7]) << 8 | UInt16(descriptor[8]))
        guard (1...16).contains(buttonCount), (32...512).contains(size) else {
            throw HIDPPError.profile("板载配置的按键数量无法识别。")
        }
        let directory = try await readSector(0, size: min(size, 32), feature: feature)
        var entries: [(sector: UInt16, enabled: Bool)] = []
        var offset = 0
        while offset + 4 <= directory.count {
            let id = UInt16(directory[offset]) << 8 | UInt16(directory[offset + 1])
            if id == 0xFFFF { break }
            entries.append((id, directory[offset + 2] != 0))
            offset += 4
        }
        let activeBytes = try await indexCall(feature, function: 4, long: true)
        let active = activeBytes.count >= 2 ? (UInt16(activeBytes[0]) << 8 | UInt16(activeBytes[1])) : 0
        let sector = ProfileSelection.sector(active: active, entries: entries)
        return ProfileHeader(sector: sector, size: size, buttonCount: buttonCount, hasShift: descriptor[9] & 0x03 == 0x02)
    }

    private func readSector(_ sector: UInt16, size: Int, feature: UInt8) async throws -> [UInt8] {
        var data: [UInt8] = []
        var offset = 0
        while offset + 16 <= size {
            data.append(contentsOf: try await readChunk(sector, offset: offset, feature: feature))
            offset += 16
        }
        if offset < size {
            let start = size - 16
            let chunk = try await readChunk(sector, offset: start, feature: feature)
            let skip = offset - start
            data.append(contentsOf: chunk.dropFirst(skip).prefix(size - offset))
        }
        guard data.count == size else { throw HIDPPError.unexpected }
        return data
    }

    private func readRange(_ sector: UInt16, start: Int, length: Int, feature: UInt8) async throws -> [UInt8] {
        var data: [UInt8] = []
        var offset = start
        while data.count < length {
            let chunk = try await readChunk(sector, offset: offset, feature: feature)
            let needed = length - data.count
            data.append(contentsOf: chunk.prefix(needed))
            offset += 16
        }
        return Array(data.prefix(length))
    }

    private func readChunk(_ sector: UInt16, offset: Int, feature: UInt8) async throws -> [UInt8] {
        let bytes = try await indexCall(
            feature,
            function: 5,
            params: [UInt8(sector >> 8), UInt8(sector & 0xFF), UInt8((offset >> 8) & 0xFF), UInt8(offset & 0xFF)],
            long: true
        )
        guard bytes.count >= 16 else { throw HIDPPError.unexpected }
        return Array(bytes.prefix(16))
    }

    private func modifySector(_ sector: UInt16, size: Int, feature: UInt8, _ change: (inout [UInt8]) throws -> Void) async throws {
        var bytes = try await readSector(sector, size: size, feature: feature)
        guard ProfileCRC.matches(bytes) else {
            throw HIDPPError.profile("板载配置校验没有通过，没有写入。")
        }
        let original = bytes
        try change(&bytes)
        if bytes.dropLast(2).elementsEqual(original.dropLast(2)) { return }
        bytes = ProfileCRC.stamp(bytes)
        try await writeSector(sector, bytes: bytes, feature: feature)
        let check = try await readSector(sector, size: size, feature: feature)
        guard ProfileCRC.matches(check) else {
            throw HIDPPError.profile("写入后校验没有通过。")
        }
    }

    private func writeSector(_ sector: UInt16, bytes: [UInt8], feature: UInt8) async throws {
        let length = bytes.count
        _ = try await indexCall(feature, function: 6, params: [
            UInt8(sector >> 8), UInt8(sector & 0xFF),
            0x00, 0x00,
            UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF),
        ], long: true)
        var offset = 0
        while offset < length {
            let end = min(offset + 16, length)
            _ = try await indexCall(feature, function: 7, params: Array(bytes[offset..<end]), long: true)
            offset = end
        }
        _ = try await indexCall(feature, function: 8, long: true)
    }

    private func buttons() async throws -> [MouseButton] {
        guard (try? await resolve(0x1B04)) != nil else { return [] }
        let feature = try await resolve(0x1B04)
        let count = Int((try await indexCall(feature, function: 0)).first ?? 0)
        var buttons: [MouseButton] = []
        for index in 0..<count {
            let info = try await indexCall(feature, function: 1, params: [UInt8(index)])
            guard info.count >= 8 else { continue }
            let controlID = UInt16(info[0]) << 8 | UInt16(info[1])
            let taskID = UInt16(info[2]) << 8 | UInt16(info[3])
            let flags = UInt16(info[4]) | (UInt16(info.count > 8 ? info[8] : 0) << 8)
            let reporting = try await indexCall(feature, function: 2, params: [info[0], info[1]])
            let mapped = reporting.count >= 5 ? (UInt16(reporting[3]) << 8 | UInt16(reporting[4])) : controlID
            buttons.append(MouseButton(
                index: index,
                controlID: controlID,
                taskID: taskID,
                flags: flags,
                group: info[6],
                groupMask: info[7],
                mappedTo: mapped == 0 ? controlID : mapped
            ))
        }
        return buttons
    }

    @discardableResult
    private func resolve(_ featureID: UInt16) async throws -> UInt8 {
        if let cached = featureIndex[featureID] { return cached }
        if missingFeatures.contains(featureID) { throw HIDPPError.missingFeature(featureID) }
        let bytes = try await featureCall(0x0000, function: 0, params: [UInt8(featureID >> 8), UInt8(featureID & 0xFF), 0x00])
        guard let index = bytes.first, index != 0 || featureID == 0 else {
            missingFeatures.insert(featureID)
            throw HIDPPError.missingFeature(featureID)
        }
        featureIndex[featureID] = index
        if bytes.count > 2 { featureVersion[featureID] = bytes[2] }
        return index
    }

    private func featureCall(_ featureID: UInt16, function: UInt8, params: [UInt8] = []) async throws -> [UInt8] {
        let index: UInt8 = featureID == 0 ? 0 : try await resolve(featureID)
        return try await transport.request(deviceIndex: deviceIndex, featureIndex: index, function: function, params: params)
    }

    private func indexCall(_ featureIndex: UInt8, function: UInt8, params: [UInt8] = [], long: Bool = false) async throws -> [UInt8] {
        try await transport.request(deviceIndex: deviceIndex, featureIndex: featureIndex, function: function, params: params, long: long)
    }
}
