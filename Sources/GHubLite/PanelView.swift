import AppKit
import GHubCore
import SwiftUI

private enum PanelTab: String, CaseIterable, Identifiable {
    case performance
    case lighting
    case buttons

    var id: String { rawValue }

    var title: String {
        switch self {
        case .performance: return "性能"
        case .lighting: return "灯光"
        case .buttons: return "按键"
        }
    }
}

struct PanelView: View {
    var showsDockIcon = false
    @Environment(MouseModel.self) private var model
    @State private var selectedTab: PanelTab = .performance

    var body: some View {
        VStack(spacing: 0) {
            headerBar
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 10)

            Divider()

            if let snapshot = model.snapshot {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 10) {
                        batterySection(snapshot)
                        menuBarRow
                        profileSection(snapshot)
                    }
                    .padding(12)
                }
            } else {
                disconnectedView
            }
        }
        .frame(width: PanelMetrics.width, height: PanelMetrics.height)
        .background(VisualEffectBackground())
        .background {
            WindowChrome(showsDockIcon: showsDockIcon) {
                Task { await model.refresh() }
            }
        }
        .onAppear {
            PanelBridge.open = { StatusPanelController.shared.openPanel() }
        }
        .onDisappear {
            guard showsDockIcon else { return }
            model.noteMenuPanel(false)
        }
        .task { await model.refresh() }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("GHub Lite")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                    if let snapshot = model.snapshot {
                        Text(snapshot.name)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                HStack(spacing: 5) {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 6, height: 6)
                    Text(model.status)
                        .font(.system(size: 11))
                        .foregroundStyle(model.statusFailed ? Color.red : Color.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(model.status)
                }
            }

            Spacer(minLength: 8)

            if model.busy {
                ProgressView()
                    .controlSize(.small)
            }

            HeaderIconButton(systemName: "arrow.clockwise", help: "刷新设备状态", disabled: model.busy) {
                Task { await model.refresh() }
            }

            HeaderIconButton(systemName: "power", help: "退出 GHub Lite") {
                NSApp.terminate(nil)
            }
        }
    }

    private var statusDotColor: Color {
        if model.statusFailed { return .red }
        return model.snapshot == nil ? .orange : .green
    }

    // MARK: - Disconnected State

    private var disconnectedView: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: model.statusFailed ? "exclamationmark.triangle" : "computermouse")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(model.statusFailed ? Color.orange : Color.secondary)
            VStack(spacing: 6) {
                Text(model.statusFailed ? "无法连接鼠标" : "正在连接接收器")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(model.status)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(4)
                    .padding(.horizontal, 24)
            }
            Button("重新连接") {
                Task { await model.refresh() }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(model.busy)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Battery & Menu Bar

    private func batterySection(_ snapshot: MouseSnapshot) -> some View {
        let reading = snapshot.battery
        let percentage = reading.percentage ?? chargeFraction(reading.millivolts)
        let runtime = BatteryText.runtimeText(
            percentage: reading.percentage,
            status: reading.status,
            reportRateHertz: snapshot.reportRateHertz,
            lightLoads: [lightLoad(model.primary), lightLoad(model.logo)],
            spec: snapshot.spec
        )
        let barColor = batteryColor(percentage: percentage, status: reading.status)

        return GroupBoxContainer {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(reading.percentage.map { "\($0)%" } ?? reading.level)
                        .font(.system(size: 26, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.primary)

                    if let runtime {
                        Text(runtime)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 4)
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 2) {
                        if !reading.status.isEmpty {
                            Text(reading.status)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(barColor)
                        }
                        if let millivolts = reading.millivolts {
                            Text("\(millivolts) mV")
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                GeometryReader { proxy in
                    let fraction = CGFloat(min(max(percentage ?? 0, 0), 100)) / 100
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.08))
                        Capsule()
                            .fill(barColor)
                            .frame(width: max(6, proxy.size.width * fraction))
                    }
                }
                .frame(height: 5)
            }
        }
    }

    private var menuBarRow: some View {
        GroupBoxContainer(verticalPadding: 8) {
            HStack {
                Text("菜单栏显示")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
                Picker("菜单栏显示", selection: Bindable(model).readout) {
                    Text("电量").tag(MenuReadout.battery)
                    Text("灵敏度").tag(MenuReadout.dpi)
                    Text("隐藏").tag(MenuReadout.hidden)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 176)
                .focusEffectDisabled()
                .background(SegmentFocusGate())
            }
        }
    }

    // MARK: - Profile & Tabs

    private func profileSection(_ snapshot: MouseSnapshot) -> some View {
        GroupBoxContainer(verticalPadding: 0, horizontalPadding: 0) {
            VStack(spacing: 0) {
                profileHeader(snapshot)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)

                Divider()

                Picker("功能模块", selection: $selectedTab) {
                    ForEach(PanelTab.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 8)

                Group {
                    switch selectedTab {
                    case .performance:
                        performanceTab(snapshot)
                    case .lighting:
                        lightingTab
                    case .buttons:
                        buttonsTab(snapshot)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
        }
    }

    private func profileHeader(_ snapshot: MouseSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("板载配置")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
                if snapshot.profiles.isEmpty {
                    Text("未读取到")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            if !snapshot.profiles.isEmpty {
                HStack(spacing: 4) {
                    ForEach(snapshot.profiles) { profile in
                        let fallback = snapshot.profiles.first { $0.enabled && !$0.empty }?.sector
                        let selected = snapshot.activeProfile == profile.sector
                            || (snapshot.activeProfile == 0 && profile.sector == fallback)
                        Button {
                            Task { await model.useProfile(profile.sector) }
                        } label: {
                            Text(profile.title)
                                .font(.system(size: 11, weight: selected ? .semibold : .regular))
                                .lineLimit(1)
                                .foregroundStyle(selected ? Color.white : (profile.empty ? Color.secondary.opacity(0.5) : Color.primary))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(
                                    selected ? Color.accentColor : Color.primary.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(profile.empty)
                    }
                }
            }
        }
    }

    // MARK: - Performance Tab

    private func performanceTab(_ snapshot: MouseSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("灵敏度 (DPI)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text("100 – 25,600 · 回车保存")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }

                HStack(spacing: 6) {
                    ForEach(0..<DpiGears.count, id: \.self) { index in
                        gearCard(index, snapshot: snapshot)
                    }
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("回报率")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(snapshot.reportRateHertz.map { "\($0) Hz" } ?? "不可用")
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                if !snapshot.reportRateChoices.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(snapshot.reportRateChoices, id: \.self) { value in
                            let selected = snapshot.reportRateHertz == value
                            Button {
                                Task { await model.setReportRate(value) }
                            } label: {
                                Text("\(value) Hz")
                                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                                    .monospacedDigit()
                                    .foregroundStyle(selected ? Color.white : Color.primary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                                    .background(
                                        selected ? Color.accentColor : Color.primary.opacity(0.06),
                                        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(.top, 4)
    }

    private func gearCard(_ index: Int, snapshot: MouseSnapshot) -> some View {
        let active = snapshot.activeGear == index
        return VStack(spacing: 6) {
            TextField("—", text: gearBinding(index))
                .multilineTextAlignment(.center)
                .font(.system(size: 13, weight: active ? .semibold : .regular))
                .monospacedDigit()
                .textFieldStyle(.plain)
                .foregroundStyle(.primary)
                .padding(.vertical, 6)
                .padding(.horizontal, 4)
                .background(Color(nsColor: .textBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .onSubmit { Task { await model.commitGear(index) } }

            Button {
                Task { await model.selectGear(index) }
            } label: {
                Text(active ? "当前" : "启用")
                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? Color.white : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
                    .background(
                        active ? Color.accentColor : Color.primary.opacity(0.06),
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
        }
        .padding(6)
        .frame(maxWidth: .infinity)
        .background(
            active ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.03),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(active ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.08), lineWidth: active ? 1.5 : 1)
        }
    }

    // MARK: - Lighting Tab

    private var lightingTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            lightZone("主区域", zone: 0, light: Bindable(model).primary)
            Divider()
            lightZone("品牌标识", zone: 1, light: Bindable(model).logo)
        }
        .padding(.top, 4)
    }

    private func lightZone(_ title: String, zone: Int, light: Binding<ZoneLight>) -> some View {
        let current = light.wrappedValue
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
                Text(current.effect == .off ? "关闭" : "\(current.effect.title) · \(current.brightness)%")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Picker(title, selection: light.effect) {
                ForEach(LightEffect.allCases) { effect in
                    Text(effect.title).tag(effect)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .onChange(of: current.effect) { _, _ in
                Task { await model.applyLight(zone: zone) }
            }

            if current.effect != .off {
                HStack(spacing: 10) {
                    Text("亮度")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, alignment: .leading)
                    Slider(value: brightnessBinding(light), in: 10...100, step: 10) { editing in
                        if !editing { Task { await model.applyLight(zone: zone) } }
                    }
                    if current.effect == .solid || current.effect == .breathe {
                        ColorPicker(title, selection: light.color, supportsOpacity: false)
                            .labelsHidden()
                            .onChange(of: current.color) { _, _ in
                                model.scheduleColorApply(zone: zone)
                            }
                    }
                }
            }
        }
    }

    // MARK: - Buttons Tab

    private func buttonsTab(_ snapshot: MouseSnapshot) -> some View {
        let slots = model.editingShift ? snapshot.shiftSlots : snapshot.baseSlots
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("按键层")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
                Picker("层", selection: Bindable(model).editingShift) {
                    Text("基础").tag(false)
                    Text("G-Shift").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 140)
            }

            VStack(spacing: 0) {
                ForEach(Array(slots.enumerated()), id: \.element.id) { idx, slot in
                    slotRow(slot)
                    if idx < slots.count - 1 {
                        Divider()
                            .padding(.horizontal, 8)
                    }
                }
            }
            .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
            }
        }
        .padding(.top, 4)
    }

    private func slotRow(_ slot: ButtonSlot) -> some View {
        let selected = model.selectedSlot == slot.index
        return VStack(alignment: .leading, spacing: 8) {
            Button {
                if selected {
                    model.stopRecording()
                    model.selectedSlot = nil
                } else {
                    model.selectSlot(slot.index)
                }
            } label: {
                HStack(spacing: 8) {
                    Text(slot.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 44, alignment: .leading)

                    Spacer()

                    Text(AssignmentText.title(slot.action))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            selected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.06),
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                        .lineLimit(1)

                    Image(systemName: selected ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if selected {
                editor(slot)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
            }
        }
        .background(selected ? Color.accentColor.opacity(0.05) : Color.clear)
    }

    private func editor(_ slot: ButtonSlot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("类型", selection: Bindable(model).assignmentTab) {
                Text("命令").tag(AssignmentTab.command)
                Text("按键").tag(AssignmentTab.key)
                Text("系统").tag(AssignmentTab.system)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            switch model.assignmentTab {
            case .command:
                choiceMenu(AssignmentCatalog.commands, current: slot.action)
            case .system:
                choiceMenu(AssignmentCatalog.system, current: slot.action)
            case .key:
                HStack(spacing: 8) {
                    if case .key = slot.action {
                        Text(AssignmentText.title(slot.action))
                            .font(.system(size: 12, weight: .semibold, design: .rounded))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    Button {
                        model.beginRecording()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: model.recording ? "record.circle.fill" : "keyboard")
                                .font(.system(size: 11))
                            Text(model.recording ? "请按下组合键（Esc 取消）" : "录制按键")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(model.recording ? Color.white : Color.accentColor)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(
                            model.recording ? Color.accentColor : Color.accentColor.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func choiceMenu(_ choices: [AssignmentChoice], current: ButtonAction) -> some View {
        let groups = Array(Set(choices.map(\.group))).sorted { lhs, rhs in
            groupOrder(lhs) < groupOrder(rhs)
        }
        let hasCurrent = AssignmentCatalog.all.contains(where: { $0.action == current && choices.contains($0) })
        return Menu {
            ForEach(groups, id: \.self) { group in
                Section(group) {
                    ForEach(choices.filter { $0.group == group }) { choice in
                        Button {
                            Task { await model.assign(choice.action) }
                        } label: {
                            Text(choice.action == current ? "\(choice.title)  ✓" : choice.title)
                        }
                    }
                }
            }
        } label: {
            HStack {
                Text(hasCurrent ? AssignmentText.title(current) : "选择动作…")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 10)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .disabled(model.recording)
    }

    // MARK: - Helpers

    private func gearBinding(_ index: Int) -> Binding<String> {
        Binding(
            get: { index < model.gearDrafts.count ? model.gearDrafts[index] : "" },
            set: { value in
                guard index < model.gearDrafts.count else { return }
                model.gearDrafts[index] = value
            }
        )
    }

    private func brightnessBinding(_ light: Binding<ZoneLight>) -> Binding<Double> {
        Binding(
            get: { Double(light.wrappedValue.brightness) },
            set: { light.wrappedValue.brightness = Int($0) }
        )
    }

    private func lightLoad(_ light: ZoneLight) -> Int {
        switch light.effect {
        case .off: return 0
        case .solid: return light.brightness
        case .breathe: return light.brightness * 3 / 5
        case .cycle: return light.brightness * 7 / 10
        }
    }

    private func chargeFraction(_ millivolts: Int?) -> Int? {
        guard let millivolts else { return nil }
        let span = min(max(millivolts - 3400, 0), 800)
        return span * 100 / 800
    }

    private func batteryColor(percentage: Int?, status: String) -> Color {
        if status == "充电中" || status == "即将充满" || status == "已充满" || status == "慢充" {
            return .green
        }
        guard let percentage else { return .green }
        if percentage <= 15 { return .red }
        if percentage <= 30 { return .orange }
        return .green
    }

    private func groupOrder(_ group: String) -> Int {
        switch group {
        case "鼠标": return 0
        case "滚轮": return 1
        case "灵敏度": return 2
        case "设备": return 3
        case "媒体": return 4
        case "其他": return 5
        case "编辑": return 6
        case "系统": return 7
        default: return 8
        }
    }
}

// MARK: - Native Chrome & Components

private struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private struct GroupBoxContainer<Content: View>: View {
    var verticalPadding: CGFloat = 10
    var horizontalPadding: CGFloat = 12
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(.vertical, verticalPadding)
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            }
    }
}

private struct HeaderIconButton: View {
    var systemName: String
    var help: String
    var disabled = false
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(disabled ? Color.secondary.opacity(0.4) : Color.secondary)
                .frame(width: 26, height: 26)
                .background(
                    hovering && !disabled ? Color.primary.opacity(0.08) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
        .onHover { hovering = $0 }
    }
}

private struct SegmentFocusGate: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { Self.silence(around: nsView) }
    }

    private static func silence(around anchor: NSView) {
        var node = anchor.superview
        var level = 0
        while let current = node, level < 8 {
            if let control = find(in: current, around: anchor) {
                control.refusesFirstResponder = true
                control.focusRingType = .none
                if let responder = control.window?.firstResponder as? NSView,
                   responder === control || responder.isDescendant(of: control) {
                    control.window?.makeFirstResponder(nil)
                }
                return
            }
            node = current.superview
            level += 1
        }
    }

    private static func find(in root: NSView, around anchor: NSView) -> NSSegmentedControl? {
        if let control = root as? NSSegmentedControl, overlaps(control, anchor) {
            return control
        }
        for subview in root.subviews {
            if let found = find(in: subview, around: anchor) { return found }
        }
        return nil
    }

    private static func overlaps(_ control: NSSegmentedControl, _ anchor: NSView) -> Bool {
        guard let host = control.superview else { return false }
        let point = anchor.convert(CGPoint(x: anchor.bounds.midX, y: anchor.bounds.midY), to: host)
        return control.frame.insetBy(dx: -6, dy: -10).contains(point)
    }
}
