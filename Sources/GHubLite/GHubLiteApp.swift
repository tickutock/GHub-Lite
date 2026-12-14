import AppKit
import GHubCore
import Observation
import SwiftUI

enum MenuReadout: String {
    case battery
    case dpi
    case hidden
}

@MainActor
enum AppPresence {
    static var menuBarHidden: Bool {
        UserDefaults.standard.string(forKey: "ghublite.menuReadout") == MenuReadout.hidden.rawValue
    }

    static func apply(menuPanelVisible: Bool) {
        let policy: NSApplication.ActivationPolicy = (menuBarHidden || menuPanelVisible) ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        NSApp.setActivationPolicy(policy)
    }
}

enum PanelMetrics {
    static let width: CGFloat = 360
    static let height: CGFloat = 580
}

@MainActor
enum PanelBridge {
    static var open: (() -> Void)?
}

@MainActor
enum MenuBarRelay {
    static weak var model: MouseModel?
}

/// 菜单栏图标由这里持有。SwiftUI 的 MenuBarExtra 在面板外点击或切换为后台应用时会把图标拆掉。
@MainActor
final class StatusPanelController: NSObject {
    static let shared = StatusPanelController()

    private weak var model: MouseModel?
    private var item: NSStatusItem?
    private var panel: KeyPanel?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var tracking = false
    private var openGeneration = 0

    func install(_ model: MouseModel) {
        self.model = model
        ensureItem()
        guard !tracking else { return }
        tracking = true
        track()
    }

    func ensureItem() {
        guard let model else { return }
        guard model.showsMenuBar else {
            removeItem()
            return
        }
        if item?.button == nil {
            if let item {
                NSStatusBar.system.removeStatusItem(item)
            }
            item = nil
        }
        if item == nil {
            let created = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            created.button?.image = MenuMark.image
            created.button?.imagePosition = .imageLeading
            created.button?.target = self
            created.button?.action = #selector(toggle(_:))
            item = created
        }
        let title = model.menuTitle
        item?.button?.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        item?.button?.title = title
    }

    func removeItem() {
        let wasVisible = panel?.isVisible == true
        hidePanel()
        if let item {
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
        }
        if wasVisible {
            model?.noteMenuPanel(false)
        }
    }

    func openPanel() {
        guard let model else { return }
        openGeneration += 1
        let generation = openGeneration
        ensureItem()
        model.noteMenuPanel(true)
        let panel = ensurePanel()
        Task { @MainActor in
            var placed = false
            for _ in 0..<15 {
                guard generation == self.openGeneration else { return }
                self.ensureItem()
                if self.place(panel) {
                    placed = true
                    break
                }
                try? await Task.sleep(for: .milliseconds(30))
            }
            guard generation == self.openGeneration else { return }
            if !placed {
                self.placeAlongMenuBar(panel)
            }
            self.closeStrayWindows()
            panel.orderFrontRegardless()
            NSApp.activate(ignoringOtherApps: true)
            panel.makeFirstResponder(nil)
            self.armMonitors()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                guard generation == self.openGeneration, panel.isVisible else { return }
                panel.makeFirstResponder(nil)
            }
        }
    }

    var panelFrame: NSRect? {
        guard let panel, panel.isVisible else { return nil }
        return panel.frame
    }

    var isPanelVisible: Bool { panel?.isVisible == true }

    var isPanelOnScreen: Bool {
        guard let panel, panel.isVisible else { return false }
        let hit = NSScreen.screens.contains { screen in
            let overlap = panel.frame.intersection(screen.visibleFrame)
            return overlap.width > 200 && overlap.height > 200
        }
        return hit
    }

    var panelWindow: NSWindow? { panel }

    func closeFromOutsideClick() {
        closePanel()
    }

    private func track() {
        guard let model else { return }
        withObservationTracking {
            _ = model.showsMenuBar
            _ = model.menuTitle
            _ = model.snapshot?.battery.percentage
            _ = model.snapshot?.dpi
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.ensureItem()
                self?.track()
            }
        }
    }

    private func ensurePanel() -> KeyPanel {
        if let panel { return panel }
        let created = KeyPanel(
            contentRect: NSRect(x: 0, y: 0, width: PanelMetrics.width, height: PanelMetrics.height),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        created.level = .popUpMenu
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.hidesOnDeactivate = false
        created.isMovable = false
        created.isRestorable = false
        created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        created.isReleasedWhenClosed = false
        if let model {
            installContent(on: created, model: model)
        }
        panel = created
        return created
    }

    private func installContent(on panel: NSPanel, model: MouseModel) {
        let bounds = NSRect(x: 0, y: 0, width: PanelMetrics.width, height: PanelMetrics.height)
        let hosting = NSHostingView(rootView: PanelView(showsDockIcon: true).environment(model))
        hosting.frame = bounds
        hosting.autoresizingMask = [.width, .height]
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        hosting.layer?.cornerRadius = 16
        hosting.layer?.masksToBounds = true
        panel.contentView = hosting
    }

    @discardableResult
    private func place(_ panel: NSPanel) -> Bool {
        guard let buttonFrame = menuBarButtonFrame() else { return false }
        var frame = NSRect(
            x: buttonFrame.midX - PanelMetrics.width / 2,
            y: buttonFrame.minY - PanelMetrics.height - 6,
            width: PanelMetrics.width,
            height: PanelMetrics.height
        )
        let screen = NSScreen.screens.first { menuBarStrip($0).intersects(buttonFrame) } ?? NSScreen.main
        if let screen {
            let bounds = screen.visibleFrame
            let minX = bounds.minX + 4
            let maxX = max(minX, bounds.maxX - frame.width - 4)
            frame.origin.x = min(max(frame.origin.x, minX), maxX)
            let minY = bounds.minY
            let maxY = max(minY, bounds.maxY - frame.height)
            frame.origin.y = min(max(frame.origin.y, minY), maxY)
        }
        panel.setFrame(frame, display: false)
        let gap = buttonFrame.minY - frame.maxY
        let overlaps = frame.minX < buttonFrame.maxX && frame.maxX > buttonFrame.minX
        let onScreen = NSScreen.screens.contains { screen in
            let overlap = frame.intersection(screen.visibleFrame)
            return overlap.width > 200 && overlap.height > 200
        }
        return gap >= -2 && gap < 24 && overlaps && onScreen
    }

    private func menuBarButtonFrame() -> NSRect? {
        var frames: [NSRect] = []
        if let button = item?.button, let window = button.window {
            let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
            if isMenuBarButton(frame) { frames.append(frame) }
        }
        for window in NSApp.windows where String(describing: type(of: window)).contains("StatusBar") {
            guard let button = Self.firstButton(in: window.contentView) else { continue }
            let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
            if isMenuBarButton(frame) { frames.append(frame) }
        }
        guard !frames.isEmpty else { return nil }
        let mouseScreen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
        return frames.max { lhs, rhs in
            score(lhs, mouseScreen: mouseScreen) < score(rhs, mouseScreen: mouseScreen)
        }
    }

    private func isMenuBarButton(_ frame: NSRect) -> Bool {
        guard frame.width > 1, frame.height > 1, frame.width < 400 else { return false }
        return NSScreen.screens.contains { menuBarStrip($0).intersects(frame) }
    }

    private func menuBarStrip(_ screen: NSScreen) -> NSRect {
        NSRect(x: screen.frame.minX, y: screen.frame.maxY - 48, width: screen.frame.width, height: 48)
    }

    private func score(_ frame: NSRect, mouseScreen: NSScreen?) -> CGFloat {
        let onMouse: CGFloat = mouseScreen?.frame.intersects(frame) == true ? 10_000 : 0
        return onMouse + frame.midY
    }

    private static func firstButton(in view: NSView?) -> NSButton? {
        guard let view else { return nil }
        if let button = view as? NSButton { return button }
        for subview in view.subviews {
            if let button = firstButton(in: subview) { return button }
        }
        return nil
    }

    func isAnchoredToStatusItem() -> Bool {
        guard let panel, panel.isVisible else { return false }
        return place(panel)
    }

    private func placeAlongMenuBar(_ panel: NSPanel) {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        let bounds = screen.visibleFrame
        let height = min(PanelMetrics.height, max(240, bounds.height - 8))
        let width = PanelMetrics.width
        let x = min(max(bounds.maxX - width - 8, bounds.minX + 4), max(bounds.minX + 4, bounds.maxX - width - 4))
        let y = max(bounds.minY, bounds.maxY - height)
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: false)
    }

    func closeStrayWindows() {
        for window in NSApp.windows {
            if window === panel { continue }
            if Self.isColorChooser(window) { continue }
            let name = String(describing: type(of: window))
            if name.contains("StatusBar") { continue }
            window.orderOut(nil)
        }
    }

    private func hidePanel() {
        disarmMonitors()
        panel?.orderOut(nil)
    }

    private func closePanel() {
        let wasVisible = panel?.isVisible == true
        hidePanel()
        guard wasVisible else { return }
        model?.noteMenuPanel(false)
    }

    private func armMonitors() {
        guard globalMonitor == nil else { return }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            let location = NSEvent.mouseLocation
            Task { @MainActor in
                self?.closeIfClickOutside(at: location)
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            let location = NSEvent.mouseLocation
            let inField = StatusPanelController.clickIsInTextField(event)
            let windowNumber = event.window?.windowNumber ?? 0
            Task { @MainActor in
                if self?.panel?.windowNumber == windowNumber, !inField, self?.panel?.firstResponder is NSTextView {
                    self?.panel?.makeFirstResponder(nil)
                    await self?.model?.finishGearEditing()
                }
                self?.closeIfClickOutside(at: location)
            }
            return event
        }
    }

    func stopTrackingClicks() {
        disarmMonitors()
    }

    private func disarmMonitors() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    func closeIfClickOutside(at location: NSPoint) {
        guard let panel, panel.isVisible else { return }
        if panel.frame.contains(location) { return }
        if clickHitsColorChooser(location) || clickHitsMenu(location) { return }
        if let button = item?.button, let window = button.window {
            let buttonFrame = window.convertToScreen(button.convert(button.bounds, to: nil))
            if buttonFrame.insetBy(dx: -6, dy: -6).contains(location) { return }
        }
        if model?.shouldIgnoreOutsideClick() == true { return }
        closePanel()
        model?.concealForOutsideClick()
    }

    fileprivate func clickHitsColorChooser(_ location: NSPoint) -> Bool {
        if Self.isColorChooser(NSColorPanel.shared), NSColorPanel.shared.isVisible,
           NSColorPanel.shared.frame.insetBy(dx: -12, dy: -12).contains(location) {
            return true
        }
        let number = NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0)
        guard let window = NSApp.window(withWindowNumber: number) else { return false }
        return Self.isColorChooser(window)
    }

    private func clickHitsMenu(_ location: NSPoint) -> Bool {
        let number = NSWindow.windowNumber(at: location, belowWindowWithWindowNumber: 0)
        guard let window = NSApp.window(withWindowNumber: number) else { return false }
        return NSStringFromClass(type(of: window)).lowercased().contains("menu")
    }

    private static func clickIsInTextField(_ event: NSEvent) -> Bool {
        guard let content = event.window?.contentView else { return false }
        var view = content.hitTest(event.locationInWindow)
        while let current = view {
            if current is NSTextView || current is NSTextField { return true }
            let name = NSStringFromClass(type(of: current))
            if name.contains("TextField") || name.contains("FieldEditor") { return true }
            view = current.superview
        }
        return false
    }

    private static func isColorChooser(_ window: NSWindow) -> Bool {
        if window is NSColorPanel { return true }
        let name = NSStringFromClass(type(of: window)).lowercased()
        return name.contains("color") || name.contains("swatch") || name.contains("picker") || name.contains("popover")
    }

    @objc private func toggle(_ sender: Any?) {
        if panel?.isVisible == true {
            closePanel()
        } else {
            openPanel()
        }
    }
}

private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func becomeKey() {
        super.becomeKey()
        makeFirstResponder(nil)
    }
}

struct ZoneLight {
    var effect: LightEffect = .solid
    var color = Color.white
    var brightness = 50
}

@MainActor
@Observable
final class MouseModel {
    var snapshot: MouseSnapshot?
    var status = "正在连接接收器"
    var statusFailed = false
    var busy = false
    var readout: MenuReadout = MenuReadout(rawValue: UserDefaults.standard.string(forKey: "ghublite.menuReadout") ?? "") ?? .battery {
        didSet {
            UserDefaults.standard.set(readout.rawValue, forKey: "ghublite.menuReadout")
            if readout == .hidden {
                menuBarRevealed = true
                revealedAt = Date()
                armOutsideClick()
            } else {
                menuBarRevealed = false
                disarmOutsideClick()
            }
            syncShowsMenuBar()
            AppPresence.apply(menuPanelVisible: menuPanelVisible)
        }
    }
    var menuBarRevealed = false
    var showsMenuBar = true
    var menuPanelVisible = false
    private var menuPanelDidOpen = false
    private var revealedAt = Date.distantPast
    private var ignoreOutsideClickUntil = Date.distantPast
    private var popping = false
    private var outsideClickMonitor: Any?
    private var outsideHide: Task<Void, Never>?
    var gearDrafts = ["", "", "", ""]
    var primary = ZoneLight()
    var logo = ZoneLight()
    var selectedSlot: Int?
    var editingShift = false
    var assignmentTab: AssignmentTab = .command
    var recording = false
    private var keyMonitor: Any?
    private let transport: HIDPPTransport
    private let session: MouseSession
    private var opened = false
    private var tail: Task<Void, Never>?

    init() {
        let transport = HIDPPTransport()
        self.transport = transport
        session = MouseSession(transport: transport)
        if readout == .hidden {
            menuBarRevealed = true
            showsMenuBar = true
            armOutsideClick()
        }
        MenuBarRelay.model = self
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.concealMenuBarIfNeeded()
            }
        }
        Task { await refresh() }
        Task { await watchCharge() }
    }

    func revealMenuBar() {
        guard readout == .hidden else { return }
        revealedAt = Date()
        ignoreOutsideClickUntil = Date().addingTimeInterval(0.45)
        menuBarRevealed = true
        syncShowsMenuBar()
        armOutsideClick()
        StatusPanelController.shared.closeStrayWindows()
        guard !StatusPanelController.shared.isPanelOnScreen, !popping else { return }
        popping = true
        Task { @MainActor in
            defer { self.popping = false }
            StatusPanelController.shared.ensureItem()
            StatusPanelController.shared.openPanel()
        }
    }

    func noteMenuPanel(_ visible: Bool) {
        if visible {
            menuPanelVisible = true
            menuPanelDidOpen = true
            AppPresence.apply(menuPanelVisible: true)
            StatusPanelController.shared.ensureItem()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                guard self.menuPanelVisible, self.showsMenuBar else { return }
                StatusPanelController.shared.ensureItem()
            }
            return
        }
        let wasOpen = menuPanelVisible || menuPanelDidOpen
        menuPanelVisible = false
        menuPanelDidOpen = false
        guard wasOpen else { return }
        StatusPanelController.shared.stopTrackingClicks()
        if readout == .hidden {
            AppPresence.apply(menuPanelVisible: false)
            return
        }
        retainMenuBarItem()
    }

    /// 切到后台会拆掉菜单栏图标。电量/灵敏度下立刻装回去，不能把 showsMenuBar 设为 false。
    func retainMenuBarItem() {
        guard readout != .hidden else { return }
        showsMenuBar = true
        AppPresence.apply(menuPanelVisible: false)
        StatusPanelController.shared.ensureItem()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(80))
            guard self.readout != .hidden, self.showsMenuBar else { return }
            StatusPanelController.shared.ensureItem()
        }
    }

    func concealMenuBarIfNeeded() {
        guard Date().timeIntervalSince(revealedAt) > 0.7, !menuPanelVisible else { return }
        concealMenuBarNow()
    }

    func cancelOutsideConceal() {
        outsideHide?.cancel()
        outsideHide = nil
    }

    private func concealMenuBarNow() {
        guard readout == .hidden, menuBarRevealed else { return }
        outsideHide?.cancel()
        menuBarRevealed = false
        StatusPanelController.shared.closeFromOutsideClick()
        syncShowsMenuBar()
        disarmOutsideClick()
    }

    func shouldIgnoreOutsideClick() -> Bool {
        Date() < ignoreOutsideClickUntil
    }

    func concealForOutsideClick() {
        guard readout == .hidden, !shouldIgnoreOutsideClick() else { return }
        concealMenuBarNow()
    }

    private func armOutsideClick() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.scheduleConcealFromOutsideClick()
            }
        }
    }

    private func disarmOutsideClick() {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
        outsideHide?.cancel()
        outsideHide = nil
    }

    func scheduleConcealFromOutsideClick() {
        guard readout == .hidden else { return }
        if StatusPanelController.shared.clickHitsColorChooser(NSEvent.mouseLocation) { return }
        outsideHide?.cancel()
        outsideHide = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            guard self.readout == .hidden, !self.shouldIgnoreOutsideClick() else { return }
            self.concealMenuBarNow()
        }
    }

    private func syncShowsMenuBar() {
        showsMenuBar = readout != .hidden || menuBarRevealed
        if showsMenuBar {
            StatusPanelController.shared.ensureItem()
        } else {
            StatusPanelController.shared.removeItem()
        }
    }

    var menuTitle: String {
        switch readout {
        case .hidden:
            return ""
        case .battery:
            if let percentage = snapshot?.battery.percentage {
                return "\(percentage)%"
            }
            if let millivolts = snapshot?.battery.millivolts {
                return String(format: "%.2f V", Double(millivolts) / 1000)
            }
        case .dpi:
            if let dpi = snapshot?.dpi, dpi > 0 {
                return "\(dpi)"
            }
        }
        return "GHub Lite"
    }

    func refresh() async {
        await enqueue { await self.refreshNow() }
    }

    private func refreshNow() async {
        busy = true
        defer { busy = false }
        do {
            if !opened {
                try transport.open()
                opened = true
            }
            snapshot = try await session.snapshot()
            await repairLegacyMiddleClicks()
            adoptLights(snapshot?.lights ?? [])
            status = "已连接"
            statusFailed = false
            if snapshot != nil {
                syncDrafts()
            }
        } catch {
            await session.invalidate()
            snapshot = nil
            status = String(describing: error)
            statusFailed = true
        }
    }

    /// Builds before the bitmask fix stored middle click as 3. Rewrite those slots to 4.
    private func repairLegacyMiddleClicks() async {
        guard var shot = snapshot else { return }
        let wrong = ButtonAction.mouse(3)
        let middle = ButtonAction.mouse(4)
        for shifted in [false, true] {
            var slots = shifted ? shot.shiftSlots : shot.baseSlots
            for index in slots.indices where slots[index].action == wrong {
                do {
                    try await session.writeButton(slot: slots[index].index, shifted: shifted, action: middle)
                    slots[index].action = middle
                } catch {
                    status = String(describing: error)
                    statusFailed = true
                    return
                }
            }
            if shifted {
                shot.shiftSlots = slots
            } else {
                shot.baseSlots = slots
            }
        }
        snapshot = shot
    }

    func setDpi(_ dpi: Int) async {
        await write("DPI 已设为 \(dpi)", patch: { shot in
            shot.dpi = dpi
            shot.activeGear = DpiGears.matching(dpi: dpi, slot: shot.activeGear, gears: shot.dpiGears)
        }) { session in
            try await session.setDpi(dpi)
        }
    }

    func setReportRate(_ hertz: Int) async {
        await write("回报率已设为 \(hertz) Hz", patch: { shot in
            shot.reportRateHertz = hertz
        }) { session in
            try await session.setReportRate(hertz: hertz)
        }
    }

    func finishGearEditing() async {
        guard var gears = snapshot?.dpiGears, gears.count == DpiGears.count else { return }
        var changed = false
        for index in 0..<DpiGears.count {
            let raw = index < gearDrafts.count ? gearDrafts[index] : ""
            let digits = raw.filter(\.isNumber)
            let next: Int
            if digits.isEmpty {
                next = 0
            } else if let snapped = DpiGears.snapped(Int(digits) ?? 0) {
                next = snapped
            } else {
                gearDrafts[index] = gears[index] == 0 ? "" : String(gears[index])
                continue
            }
            if next != gears[index] {
                gears[index] = next
                changed = true
            }
            gearDrafts[index] = next == 0 ? "" : String(next)
        }
        guard changed else { return }
        let active = snapshot?.activeGear ?? 0
        let storedActive = (0..<DpiGears.count).contains(active) ? active : 0
        await write("灵敏度已保存", patch: { shot in
            shot.dpiGears = gears
            if gears.indices.contains(storedActive) {
                shot.dpi = gears[storedActive]
            }
        }) { session in
            try await session.setDpiGears(gears, active: storedActive)
        }
        if !statusFailed { syncDrafts() }
    }

    func commitGear(_ index: Int) async {
        guard snapshot?.dpiGears.count == DpiGears.count, index < gearDrafts.count else { return }
        var gears = snapshot?.dpiGears ?? []
        let digits = gearDrafts[index].filter(\.isNumber)
        if digits.isEmpty {
            gears[index] = 0
        } else if let snapped = DpiGears.snapped(Int(digits) ?? 0) {
            gears[index] = snapped
        } else {
            return
        }
        let active = snapshot?.activeGear ?? index
        let storedActive = (0..<DpiGears.count).contains(active) ? active : index
        await write("灵敏度档 \(index + 1) 已保存", patch: { shot in
            shot.dpiGears = gears
            if shot.activeGear == storedActive, gears.indices.contains(storedActive) {
                shot.dpi = gears[storedActive]
            }
        }) { session in
            try await session.setDpiGears(gears, active: storedActive)
        }
        if !statusFailed { syncDrafts() }
    }

    func selectGear(_ index: Int) async {
        guard let gears = snapshot?.dpiGears, index < gears.count, gears[index] > 0 else {
            status = "先填好这一档的灵敏度，回车保存"
            statusFailed = true
            return
        }
        let dpi = gears[index]
        await write("灵敏度已切到 \(dpi)", patch: { shot in
            shot.activeGear = index
            shot.dpi = dpi
        }) { session in
            try await session.setDpiGears(gears, active: index)
        }
    }

    func useProfile(_ sector: UInt16) async {
        await write("已切换到配置 \(sector)", rereadProfile: true) { session in
            try await session.activateProfile(sector: sector)
        }
    }

    func scheduleColorApply(zone: Int) {
        guard !ignoreLightEdits else { return }
        let epoch = lightEpoch
        colorApplyTasks[zone]?.cancel()
        colorApplyTasks[zone] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard let self, !Task.isCancelled else { return }
            guard self.lightEpoch == epoch, !self.ignoreLightEdits else { return }
            await self.applyLight(zone: zone)
        }
    }

    func applyLight(zone: Int) async {
        guard !ignoreLightEdits else { return }
        let light = zone == 0 ? primary : logo
        let ns = NSColor(light.color).usingColorSpace(.sRGB) ?? .white
        let red = UInt8(min(max(ns.redComponent, 0), 1) * 255)
        let green = UInt8(min(max(ns.greenComponent, 0), 1) * 255)
        let blue = UInt8(min(max(ns.blueComponent, 0), 1) * 255)
        let name = zone == 0 ? "主区域" : "品牌标识"
        await write("\(name) 灯光已设为 \(light.effect.title)") { session in
            try await session.setLight(
                zone: zone,
                effect: light.effect,
                red: red,
                green: green,
                blue: blue,
                brightness: UInt8(min(max(light.brightness, 1), 100))
            )
        }
    }

    private func syncDrafts() {
        let gears = snapshot?.dpiGears ?? []
        gearDrafts = (0..<DpiGears.count).map { index in
            let value = index < gears.count ? gears[index] : 0
            return value == 0 ? "" : String(value)
        }
    }

    func selectSlot(_ index: Int) {
        selectedSlot = index
        let slots = editingShift ? snapshot?.shiftSlots : snapshot?.baseSlots
        if let action = slots?.first(where: { $0.index == index })?.action {
            assignmentTab = AssignmentCatalog.tab(for: action)
        }
    }

    func assign(_ action: ButtonAction) async {
        guard let slotIndex = selectedSlot else { return }
        let shifted = editingShift
        let slots = shifted ? snapshot?.shiftSlots : snapshot?.baseSlots
        let name = slots?.first(where: { $0.index == slotIndex })?.name ?? "按键"
        let layer = shifted ? "G-Shift" : "基础"
        await write("\(layer) \(name) 已设为 \(AssignmentText.title(action))", patch: { shot in
            var rows = shifted ? shot.shiftSlots : shot.baseSlots
            if let row = rows.firstIndex(where: { $0.index == slotIndex }) {
                rows[row].action = action
            }
            if shifted {
                shot.shiftSlots = rows
            } else {
                shot.baseSlots = rows
            }
        }) { session in
            try await session.writeButton(slot: slotIndex, shifted: shifted, action: action)
        }
    }

    func beginRecording() {
        stopRecording()
        guard selectedSlot != nil else { return }
        recording = true
        assignmentTab = .key
        NSApp.activate()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode
            let command = event.modifierFlags.contains(.command)
            let shift = event.modifierFlags.contains(.shift)
            let option = event.modifierFlags.contains(.option)
            let control = event.modifierFlags.contains(.control)
            let consume = MainActor.assumeIsolated {
                self?.takeKey(keyCode: keyCode, command: command, shift: shift, option: option, control: control) ?? false
            }
            return consume ? nil : event
        }
    }

    func stopRecording() {
        recording = false
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private func takeKey(keyCode: UInt16, command: Bool, shift: Bool, option: Bool, control: Bool) -> Bool {
        if keyCode == 53 {
            stopRecording()
            return true
        }
        if HIDKey.isModifier(macKeyCode: keyCode) { return true }
        guard let usage = HIDKey.usage(forMacKeyCode: keyCode) else { return false }
        let modifiers = HIDKey.modifiers(command: command, shift: shift, option: option, control: control)
        stopRecording()
        let action = ButtonAction.key(modifiers: modifiers, usage: usage)
        Task { await assign(action) }
        return true
    }

    private func watchCharge() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            await enqueue { await self.pollCharge() }
        }
    }

    private func pollCharge() async {
        guard opened, snapshot != nil else { return }
        do {
            let live = try await session.liveReading()
            guard var shot = snapshot else { return }
            if live.activeProfile != 0, live.activeProfile != shot.activeProfile {
                await refreshNow()
                return
            }
            let gear = DpiGears.matching(dpi: live.dpi, slot: live.dpiSlot, gears: shot.dpiGears)
            guard shot.battery != live.battery || shot.dpi != live.dpi || shot.activeGear != gear || shot.reportRateHertz != live.reportRateHertz else { return }
            shot.battery = live.battery
            shot.dpi = live.dpi
            shot.activeGear = gear
            shot.reportRateHertz = live.reportRateHertz
            snapshot = shot
        } catch {
            return
        }
    }

    private func enqueue(_ work: @escaping @MainActor () async -> Void) async {
        let previous = tail
        let next = Task { @MainActor in
            await previous?.value
            await work()
        }
        tail = next
        await next.value
    }

    private func write(
        _ success: String,
        rereadProfile: Bool = false,
        patch: ((inout MouseSnapshot) -> Void)? = nil,
        _ body: @escaping (MouseSession) async throws -> Void
    ) async {
        await enqueue { await self.writeNow(success, rereadProfile: rereadProfile, patch: patch, body) }
    }

    private func writeNow(
        _ success: String,
        rereadProfile: Bool = false,
        patch: ((inout MouseSnapshot) -> Void)? = nil,
        _ body: (MouseSession) async throws -> Void
    ) async {
        do {
            if !opened {
                try transport.open()
                opened = true
            }
            try await session.ensureReady()
            try await body(session)
            if rereadProfile {
                let reading = try await session.profileReading()
                if var shot = snapshot {
                    shot.dpi = reading.dpi
                    shot.dpiGears = reading.gears
                    shot.activeGear = reading.activeGear
                    shot.profiles = reading.profiles
                    shot.activeProfile = reading.activeProfile
                    shot.reportRateHertz = reading.reportRateHertz
                    shot.baseSlots = reading.baseSlots
                    shot.shiftSlots = reading.shiftSlots
                    shot.lights = reading.lights
                    shot.onboardMode = reading.onboardMode
                    shot.buttonNote = reading.buttonNote
                    snapshot = shot
                    adoptLights(shot.lights)
                    syncDrafts()
                }
            } else if let patch, var shot = snapshot {
                patch(&shot)
                snapshot = shot
            }
            status = success
            statusFailed = false
        } catch {
            await session.invalidate()
            status = String(describing: error)
            statusFailed = true
        }
    }

    private var ignoreLightEdits = false
    private var lightEpoch = 0
    private var colorApplyTasks: [Int: Task<Void, Never>] = [:]

    private func adoptLights(_ lights: [LightReading]) {
        guard !lights.isEmpty else { return }
        lightEpoch += 1
        ignoreLightEdits = true
        if lights.indices.contains(0) { primary = zoneLight(lights[0]) }
        if lights.indices.contains(1) { logo = zoneLight(lights[1]) }
        let epoch = lightEpoch
        DispatchQueue.main.async { [weak self] in
            guard let self, self.lightEpoch == epoch else { return }
            self.ignoreLightEdits = false
        }
    }

    private func zoneLight(_ reading: LightReading) -> ZoneLight {
        ZoneLight(
            effect: reading.effect,
            color: Color(red: Double(reading.red) / 255, green: Double(reading.green) / 255, blue: Double(reading.blue) / 255),
            brightness: Int(reading.brightness)
        )
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        AppPresence.apply(menuPanelVisible: false)
        if let model = MenuBarRelay.model {
            StatusPanelController.shared.install(model)
        }
        DispatchQueue.main.async {
            StatusPanelController.shared.closeStrayWindows()
            guard let model = MenuBarRelay.model, model.readout == .hidden else { return }
            model.revealMenuBar()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        MenuBarRelay.model?.cancelOutsideConceal()
        StatusPanelController.shared.closeStrayWindows()
        guard let model = MenuBarRelay.model, model.readout == .hidden else { return }
        guard !StatusPanelController.shared.isPanelOnScreen else { return }
        model.revealMenuBar()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let model = MenuBarRelay.model else { return true }
        if model.readout == .hidden {
            model.revealMenuBar()
        } else {
            StatusPanelController.shared.openPanel()
        }
        return false
    }
}

@main
struct GHubLiteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = MouseModel()

    var body: some Scene {
        Settings {
            Color.clear.frame(width: 1, height: 1)
        }
        .commands {
            OpenPanelCommands()
        }
    }
}

private struct OpenPanelCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("打开 GHub Lite") {
                StatusPanelController.shared.closeStrayWindows()
                StatusPanelController.shared.openPanel()
            }
            .keyboardShortcut("o", modifiers: .command)
        }
    }
}

struct WindowChrome: NSViewRepresentable {
    var showsDockIcon: Bool
    var onVisible: () -> Void

    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.showsDockIcon = showsDockIcon
        context.coordinator.onVisible = onVisible
        context.coordinator.attach(to: nsView)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    final class Coordinator {
        var showsDockIcon = false
        var onVisible: () -> Void = {}
        private var observation: NSKeyValueObservation?
        private weak var observed: NSWindow?
        private var wasVisible = false

        func attach(to view: NSView) {
            guard let window = view.window else { return }
            if showsDockIcon {
                window.backgroundColor = .clear
                window.isOpaque = false
            } else {
                window.backgroundColor = .white
                window.isOpaque = true
            }
            guard window !== observed else { return }
            observed = window
            observation = window.observe(\.isVisible, options: [.new]) { [weak self] _, change in
                let visible = change.newValue ?? false
                Task { @MainActor in
                    self?.note(visible)
                }
            }
        }

        private func note(_ visible: Bool) {
            if showsDockIcon {
                MenuBarRelay.model?.noteMenuPanel(visible)
            }
            if visible, !wasVisible {
                wasVisible = true
                onVisible()
            } else if !visible {
                wasVisible = false
            }
        }
    }
}

private enum MenuMark {
    static let image: NSImage = {
        let points: CGFloat = 16
        let pixels = 32
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels,
            pixelsHigh: pixels,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        rep.size = NSSize(width: points, height: points)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        draw(size: points)
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: NSSize(width: points, height: points))
        image.addRepresentation(rep)
        image.isTemplate = true
        return image
    }()

    private static func draw(size: CGFloat) {
        NSColor.clear.setFill()
        NSRect(x: 0, y: 0, width: size, height: size).fill()
        let center = NSPoint(x: size * 0.42, y: size * 0.50)
        let radius = size * 0.26
        let stroke = size * 0.16
        let arc = NSBezierPath()
        arc.appendArc(withCenter: center, radius: radius, startAngle: 42, endAngle: 318, clockwise: false)
        arc.lineWidth = stroke
        arc.lineCapStyle = .butt
        NSColor.black.setStroke()
        arc.stroke()
        let barY = center.y - stroke / 2
        let barX = center.x - radius + stroke * 0.35
        NSColor.black.setFill()
        NSBezierPath(rect: NSRect(x: barX, y: barY, width: size * 0.48, height: stroke)).fill()
    }
}
