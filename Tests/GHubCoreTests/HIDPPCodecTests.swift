import XCTest
@testable import GHubCore

final class HIDPPCodecTests: XCTestCase {
    func testDiscreteDpiList() {
        let parameters: [UInt8] = [
            0x00,
            0x01, 0x90,
            0x03, 0x20,
            0x06, 0x40,
            0x0C, 0x80,
            0x00, 0x00,
        ]
        XCTAssertEqual(DpiList.values(from: parameters), [400, 800, 1600, 3200])
    }

    func testDpiRange() {
        let words: [UInt16] = [0x0190, 0xE064, 0x0514]
        XCTAssertEqual(DpiList.expand(words), [400, 500, 600, 700, 800, 900, 1000, 1100, 1200, 1300])
    }

    func testReportRateBits() {
        XCTAssertEqual(ReportRates.milliseconds(fromListByte: 0x0F), [1, 2, 4, 8])
        XCTAssertEqual(ReportRates.milliseconds(fromListByte: 0x8B), [1, 2, 8])
        XCTAssertEqual(ReportRates.hertz(milliseconds: 1), 1000)
        XCTAssertEqual(ReportRates.hertz(milliseconds: 8), 125)
    }

    func testStoredLightDecodesDisabledAsOff() {
        let reading = LightReading.decode(ArraySlice([UInt8](repeating: 0, count: 11)))
        XCTAssertEqual(reading.effect, .off)
        XCTAssertEqual(reading.red, 255)
        let solid = LightReading(effect: .solid, red: 12, green: 34, blue: 56, brightness: 50).encoded()
        let decoded = LightReading.decode(ArraySlice(solid))
        XCTAssertEqual(decoded.effect, .solid)
        XCTAssertEqual(decoded.red, 12)
        XCTAssertEqual(decoded.brightness, 50)
    }

    func testBatteryRuntimeFollowsChargeAndLoad() {
        let full = BatteryText.remainingMinutes(percentage: 100, reportRateHertz: 1000, lightLoads: [100, 100])
        XCTAssertEqual(full, 35 * 60)
        XCTAssertEqual(BatteryText.remainingMinutes(percentage: 50, reportRateHertz: 1000, lightLoads: [100, 100]), full / 2)
        let lightsOff = BatteryText.remainingMinutes(percentage: 100, reportRateHertz: 1000, lightLoads: [0, 0])
        XCTAssertGreaterThan(lightsOff, full)
        let slower = BatteryText.remainingMinutes(percentage: 100, reportRateHertz: 125, lightLoads: [100, 100])
        XCTAssertGreaterThan(slower, full)
        XCTAssertEqual(
            BatteryText.runtimeText(percentage: 0, status: "放电中", reportRateHertz: 1000, lightLoads: [100, 100]),
            "电量耗尽"
        )
        XCTAssertEqual(
            BatteryText.runtimeText(percentage: 100, status: "充电中", reportRateHertz: 1000, lightLoads: [100, 100]),
            "充电中"
        )
        XCTAssertEqual(BatteryText.percentage(millivolts: 4197, charging: true, remembered: 90), 90)
        XCTAssertEqual(BatteryText.percentage(millivolts: 4197, charging: true, remembered: nil), 99)
        XCTAssertEqual(BatteryText.percentage(millivolts: 4197, charging: false, remembered: 90), 100)
    }

    func testBatteryRemainingMatchesTheKnownReading() {
        XCTAssertEqual(BatteryText.remaining(millivolts: 4083), 92)
        XCTAssertEqual(BatteryText.remaining(millivolts: 4066), 90)
        XCTAssertEqual(BatteryText.remaining(millivolts: 4186), 100)
        XCTAssertEqual(BatteryText.remaining(millivolts: 3479), 0)
    }

    func testDpiGearBytes() {
        let head: [UInt8] = [0x01, 0x01, 0x00, 0x90, 0x01, 0x40, 0x06, 0xD0, 0x07, 0x00, 0x00]
        XCTAssertEqual(DpiGears.values(from: head), [400, 1600, 2000, 0])
        XCTAssertEqual(DpiGears.snapped(1630), 1650)
        var bytes = head + [0, 0, 0, 0, 0]
        DpiGears.write([400, 1600, 2000, 3200], active: 2, into: &bytes)
        XCTAssertEqual(bytes[1], 2)
        XCTAssertEqual(DpiGears.values(from: bytes), [400, 1600, 2000, 3200])
    }

    func testProfileChecksumVector() {
        let bytes = Array("123456789".utf8)
        XCTAssertEqual(ProfileCRC.ccittFalse(bytes), 0x29B1)
    }

    func testCurrentG703Buttons() {
        let bytes: [UInt8] = [
            0x80, 0x01, 0x00, 0x01,
            0x80, 0x01, 0x00, 0x02,
            0x80, 0x01, 0x00, 0x04,
            0x80, 0x02, 0x08, 0x1A,
            0x80, 0x02, 0x08, 0x17,
            0x90, 0x05, 0xFF, 0xFF,
        ]
        var sector = [UInt8](repeating: 0xFF, count: 128)
        sector.replaceSubrange(32..<(32 + bytes.count), with: bytes)
        let slots = OnboardLayout.slots(in: sector, shifted: false, count: 6)
        XCTAssertEqual(slots.map { AssignmentText.title($0.action) }, ["左键", "右键", "中键", "⌘W", "⌘T", "DPI 循环"])
        XCTAssertEqual(AssignmentText.title(.mouse(0x08)), "后退")
        XCTAssertEqual(AssignmentText.title(.mouse(0x10)), "前进")
        XCTAssertEqual(ButtonAction.mouse(0x04).encoded, [0x80, 0x01, 0x00, 0x04])
        XCTAssertEqual(slots[3].action.encoded, [0x80, 0x02, 0x08, 0x1A])
        XCTAssertEqual(AssignmentCatalog.tab(for: slots[3].action), .key)
        XCTAssertEqual(AssignmentCatalog.tab(for: .key(modifiers: 0x08, usage: 0x06)), .system)
    }

    func testSectorStampRoundTrip() {
        var sector = [UInt8](repeating: 0xFF, count: 64)
        sector[0] = 0x01
        let stamped = ProfileCRC.stamp(sector)
        XCTAssertTrue(ProfileCRC.matches(stamped))
        let edited = OnboardLayout.replacing(stamped, slot: 0, shifted: false, action: .mouse(1))!
        XCTAssertEqual(Array(edited[32..<36]), [0x80, 0x01, 0x00, 0x01])
        XCTAssertFalse(ProfileCRC.matches(edited))
        XCTAssertTrue(ProfileCRC.matches(ProfileCRC.stamp(edited)))
    }

    func testActiveProfileSuppliesTheSettingsBelow() {
        let entries: [(sector: UInt16, enabled: Bool)] = [(1, true), (2, true), (3, false)]
        XCTAssertEqual(ProfileSelection.sector(active: 2, entries: entries), 2)
        XCTAssertEqual(ProfileSelection.sector(active: 0, entries: entries), 1)
        XCTAssertEqual(DpiGears.matching(dpi: 2000, slot: 2, gears: [400, 1600, 2000, 3200]), 2)
        XCTAssertEqual(DpiGears.matching(dpi: 1600, slot: 0, gears: [400, 1600, 2000, 3200]), 1)
    }

    func testDpiPresetsIgnoreTheFullRange() {
        let supported = Array(stride(from: 100, through: 25600, by: 50))
        XCTAssertEqual(ReportRates.presets(supported: supported, current: 1600), [400, 800, 1600, 3200, 6400])
    }

    func testIncomingReportMatchingAndErrors() {
        let normal = HIDPPIncomingReport.parse([0x10, 0x01, 0x08, 0x2A, 0x06, 0x40])
        XCTAssertNotNil(normal)
        XCTAssertFalse(normal!.isError)
        XCTAssertTrue(normal!.matches(deviceIndex: 0x01, featureIndex: 0x08, function: 0x02, softwareID: 0x0A))
        XCTAssertFalse(normal!.matches(deviceIndex: 0x01, featureIndex: 0x09, function: 0x02, softwareID: 0x0A))
        XCTAssertFalse(normal!.matches(deviceIndex: 0x01, featureIndex: 0x08, function: 0x03, softwareID: 0x0A))
        XCTAssertFalse(normal!.matches(deviceIndex: 0x02, featureIndex: 0x08, function: 0x02, softwareID: 0x0A))

        let hidpp2Error = HIDPPIncomingReport.parse([0x11, 0x01, 0xFF, 0x08, 0x2A, 0x05])
        XCTAssertNotNil(hidpp2Error)
        XCTAssertTrue(hidpp2Error!.isError)
        XCTAssertEqual(hidpp2Error!.errorCode, 0x05)
        XCTAssertTrue(hidpp2Error!.matches(deviceIndex: 0x01, featureIndex: 0x08, function: 0x02, softwareID: 0x0A))
        XCTAssertFalse(hidpp2Error!.matches(deviceIndex: 0x01, featureIndex: 0x07, function: 0x02, softwareID: 0x0A))
    }

    func testTransportErrorDescriptions() {
        let exclusive = HIDPPError.transport(Int32(bitPattern: 0xE00002C5)).description
        XCTAssertTrue(exclusive.contains("占用"))
        let notPermitted = HIDPPError.transport(Int32(bitPattern: 0xE00002E2)).description
        XCTAssertTrue(notPermitted.contains("输入监控"))
    }

    func testCustomMouseSpecScalesBattery() {
        let custom = MouseSpec(
            modelName: "Custom",
            enduranceHours: 70.0,
            voltageAnchors: [VoltageAnchor(4200, 100), VoltageAnchor(3400, 0)],
            physicalButtonNames: ["A", "B"],
            lightZoneNames: ["Main"],
            lightZoneOffset: 208,
            lightZoneCount: 1,
            lightRecordLength: 11
        )
        XCTAssertEqual(BatteryText.remaining(millivolts: 3800, spec: custom), 50)
        XCTAssertEqual(BatteryText.remainingMinutes(percentage: 100, reportRateHertz: 1000, lightLoads: [100], spec: custom), 70 * 60)
    }
}
