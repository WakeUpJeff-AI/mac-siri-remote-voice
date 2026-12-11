//
//  SettingsButtonsTab.swift — 按键 tab: mode picker, a drawn Siri Remote, and the binding
//  editor for the selected control. Writes go to state.settings.modes[mode].bindings.
//
import AppKit
import SwiftUI

enum RemoteSelection: Hashable {
    case control(RemoteControl)
    case touch
}

struct ButtonsSettingsTab: View {
    @ObservedObject var state: AppState
    @State private var mode: ModeID = .general
    @State private var selection: RemoteSelection = .control(.siri)
    @State private var sheet: BindingSheet?
    @State private var confirmReset = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("模式", selection: $mode) {
                ForEach(ModeID.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(Self.modeHint(mode))
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 6) {
                    RemoteDrawing(selection: $selection, badges: overriddenControls)
                    Text("点击遥控器上的按键来设置")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Form {
                    bindingSection
                    if ModeID.appModes.contains(mode) { bundleIDSection }
                    Section {
                        HStack {
                            Spacer()
                            Button("恢复这个模式的默认设置…") { confirmReset = true }
                        }
                    }
                }
                .formStyle(.grouped)
            }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .record(let trigger):
                ShortcutRecorderSheet { combo in
                    if let combo { set(trigger, .keystroke(combo)) }
                    self.sheet = nil
                }
            case .text(let trigger):
                TextInputSheet { text in
                    if let text { set(trigger, .typeText(text)) }
                    self.sheet = nil
                }
            }
        }
        .confirmationDialog("把「\(mode.displayName)」模式恢复为默认设置？", isPresented: $confirmReset) {
            Button("恢复默认", role: .destructive) { state.settings.resetMode(mode) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这个模式里你改过的按键和 App 列表都会被重置。")
        }
    }

    // MARK: Sections

    @ViewBuilder private var bindingSection: some View {
        switch selection {
        case .control(let control):
            if let function = control.systemFunction {
                Section(control.displayName) {
                    LabeledContent("功能", value: function)
                    Text("这个键由 macOS 直接处理，在所有模式里都是「\(function)」，不能自定义（macOS 不让 App 独占它，改了会和系统重复触发）。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Section(control.displayName) {
                    ForEach(PressKind.allCases, id: \.self) { kind in
                        bindingRow(.button(control, kind), label: kind.displayName)
                    }
                    if holdsVoice(control) {
                        Text("单击设为「按住说话」时，按住就是说话，所以「长按」不会触发；「双击」要快速点两下。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        case .touch:
            Section("触控面手势") {
                // Vertical one-finger drags always scroll, so swipe up / down can never fire.
                ForEach([TouchGesture.swipeLeft, .swipeRight], id: \.self) { g in
                    bindingRow(.gesture(g), label: g.displayName)
                }
                Text("一根手指上下拖动 = 滚动页面（方向和速度在「通用」里设置）。鼠标模式下触控板移动指针，左右滑动不触发。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("外圈转圈（手指在外圈上画圈）") {
                bindingRow(.gesture(.ringSpin), label: TouchGesture.ringSpin.displayName)
                Text("默认关闭。选一个动作就会开启：手指落在外圈上画圈时执行它（这时不会上下拖动滚动）。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var bundleIDSection: some View {
        Section("这些 App 在前台时自动使用「\(mode.displayName)」模式") {
            let ids = state.settings.mode(mode).bundleIDs
            if ids.isEmpty {
                Text("（没有，只能从菜单栏手动切换到这个模式）").foregroundStyle(.secondary)
            }
            ForEach(ids, id: \.self) { id in
                HStack {
                    Image(nsImage: UIAppLookup.icon(for: id)).resizable().frame(width: 20, height: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(UIAppLookup.name(for: id) ?? "（未安装）")
                        Text(id).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        updateMode { $0.bundleIDs.removeAll { $0 == id } }
                    } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .help("移除")
                }
            }
            HStack {
                Spacer()
                Button("添加 App…") {
                    guard let app = UIAppLookup.pickApplication(message: "选择一个 App：它在前台时自动使用「\(mode.displayName)」模式") else { return }
                    updateMode { if !$0.bundleIDs.contains(app.bundleID) { $0.bundleIDs.append(app.bundleID) } }
                }
            }
        }
    }

    private func bindingRow(_ trigger: Trigger, label: String) -> some View {
        let info = describe(trigger)
        return HStack(alignment: .center, spacing: 10) {
            Text(label).frame(width: 80, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(info.title)
                    .foregroundStyle(info.inheritedNote == nil ? .primary : .secondary)
                if let note = info.inheritedNote {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            ActionMenu(trigger: trigger, mode: mode,
                       onPick: { set(trigger, $0) },
                       onRemoveOverride: { set(trigger, nil) },
                       onRecord: { sheet = .record(trigger) },
                       onText: { sheet = .text(trigger) },
                       onApp: {
                           if let app = UIAppLookup.pickApplication(message: "选择按下时要打开的 App") {
                               set(trigger, .openApp(bundleID: app.bundleID, name: app.name))
                           }
                       })
        }
    }

    // MARK: Model helpers

    private struct BindingInfo {
        var title: String
        var inheritedNote: String?
    }

    private func describe(_ trigger: Trigger) -> BindingInfo {
        let settings = state.settings
        if let own = settings.mode(mode).bindings[trigger] {
            return BindingInfo(title: Catalog.title(for: own), inheritedNote: nil)
        }
        switch mode {
        case .general:
            return BindingInfo(title: "未设置", inheritedNote: nil)
        case .mouse:
            return BindingInfo(title: "—", inheritedNote: "沿用当前模式的设置")
        default:
            let base = settings.mode(.general).bindings[trigger]
            return BindingInfo(title: base.map { Catalog.title(for: $0) } ?? "未设置", inheritedNote: "继承通用")
        }
    }

    /// Controls that have their own bindings in the current (non-general) mode.
    private var overriddenControls: Set<RemoteSelection> {
        guard mode != .general else { return [] }
        var result: Set<RemoteSelection> = []
        for trigger in state.settings.mode(mode).bindings.keys {
            switch trigger {
            case .button(let c, _): result.insert(.control(c))
            case .gesture: result.insert(.touch)
            }
        }
        return result
    }

    /// The single press of `control` is hold-to-talk in this mode (directly or inherited).
    private func holdsVoice(_ control: RemoteControl) -> Bool {
        let resolver = BindingResolver(settings: state.settings, mode: mode == .mouse ? .general : mode,
                                       mouseOverlay: mode == .mouse)
        return resolver.action(for: .button(control, .single))?.isVoiceHold == true
    }

    private func set(_ trigger: Trigger, _ action: Action?) {
        updateMode { $0.bindings[trigger] = action }
    }

    private func updateMode(_ change: (inout Mode) -> Void) {
        var m = state.settings.mode(mode)
        change(&m)
        state.settings.modes[mode] = m
    }

    static func modeHint(_ mode: ModeID) -> String {
        switch mode {
        case .general: return "通用是基础层：其他模式没有改动的按键，都使用这里的设置。"
        case .mouse: return "鼠标模式开启时优先使用这里的设置；没设置的按键沿用当前模式。"
        default: return "只需设置与「通用」不同的按键；没改的按键继承通用。"
        }
    }
}

// MARK: - Action menu

private struct ActionMenu: View {
    let trigger: Trigger
    let mode: ModeID
    let onPick: (Action) -> Void
    let onRemoveOverride: () -> Void
    let onRecord: () -> Void
    let onText: () -> Void
    let onApp: () -> Void

    private var isSpin: Bool { trigger == .gesture(.ringSpin) }
    private var isSinglePress: Bool {
        if case .button(_, .single) = trigger { return true }
        return false
    }

    var body: some View {
        Menu("更改") {
            if isSpin {
                ForEach(Catalog.spinPresets.filter { $0.action != .none }) { p in
                    Button(p.title) { onPick(p.action) }
                }
            } else {
                ForEach(ActionCategory.allCases, id: \.self) { category in
                    let items = presets(in: category)
                    if !items.isEmpty {
                        Menu(category.displayName) {
                            ForEach(items) { p in Button(p.title) { onPick(p.action) } }
                        }
                    }
                }
                Divider()
                Button("录制快捷键…", action: onRecord)
                Button("打开某个 App…", action: onApp)
                Button("输入一段文字…", action: onText)
            }
            Divider()
            if mode != .general {
                Button(mode == .mouse ? "沿用当前模式" : "继承通用", action: onRemoveOverride)
            }
            Button("不做任何事") { onPick(.none) }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func presets(in category: ActionCategory) -> [ActionPreset] {
        Catalog.presets.filter { p in
            guard p.category == category, p.action != .none else { return false }
            // Hold-to-talk needs a press-and-hold, so only a button's single press can carry it.
            if p.action.isVoiceHold && !isSinglePress { return false }
            return true
        }
    }
}

// MARK: - Sheets

enum BindingSheet: Identifiable {
    case record(Trigger)
    case text(Trigger)

    var id: String {
        switch self {
        case .record(let t): return "record." + t.key
        case .text(let t): return "text." + t.key
        }
    }
}

private struct ShortcutRecorderSheet: View {
    let done: (KeyCombo?) -> Void
    @State private var combo: KeyCombo?
    @State private var monitor: Any?

    var body: some View {
        VStack(spacing: 16) {
            Text("录制快捷键").font(.headline)
            Text("现在在键盘上按下想要的组合键（例如 ⌘⇧T）。\n单独按 Esc 取消录制；单独按回车会录成「回车」。")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Text(combo?.display ?? "等待按键…")
                .font(.system(size: 28, weight: .semibold, design: .rounded))
                .frame(minWidth: 220, minHeight: 50)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(0.12)))
            HStack {
                Button("取消") { done(nil) }
                Spacer()
                Button("保存") { done(combo) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(combo == nil)
            }
        }
        .padding(24)
        .frame(width: 380)
        .onAppear {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                let f = event.modifierFlags
                let hasModifier = !f.intersection([.command, .shift, .option, .control]).isEmpty
                if event.keyCode == KeyCodes.escape && !hasModifier {
                    done(nil)   // plain Esc cancels; Esc with a modifier is recorded
                    return nil
                }
                combo = KeyCombo(event.keyCode, command: f.contains(.command), shift: f.contains(.shift),
                                 option: f.contains(.option), control: f.contains(.control))
                return nil   // swallow while recording (so ⌘W / ⌘Q are recorded, not executed)
            }
        }
        .onDisappear {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

private struct TextInputSheet: View {
    let done: (String?) -> Void
    @State private var text = ""
    private static let maxLength = 2000

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("输入一段文字").font(.headline)
            Text("按下时会把这段文字输入到当前位置（例如 /compact）。")
                .foregroundStyle(.secondary)
            TextEditor(text: $text)
                .font(.body.monospaced())
                .frame(height: 110)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                .onChange(of: text) { _, new in
                    if new.count > Self.maxLength { text = String(new.prefix(Self.maxLength)) }
                }
            HStack {
                Button("取消") { done(nil) }
                Spacer()
                Button("确定") { done(text) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(text.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 420)
    }
}

// MARK: - Drawn remote

private struct RemoteDrawing: View {
    @Binding var selection: RemoteSelection
    let badges: Set<RemoteSelection>

    private let width: CGFloat = 250
    private let height: CGFloat = 500
    private let bodyCenterX: CGFloat = 112

    var body: some View {
        ZStack {
            // Body
            RoundedRectangle(cornerRadius: 46, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.86), Color(white: 0.74)],
                                     startPoint: .top, endPoint: .bottom))
                .overlay(RoundedRectangle(cornerRadius: 46, style: .continuous)
                    .stroke(Color.black.opacity(0.15), lineWidth: 1))
                .frame(width: 190, height: 480)
                .position(x: bodyCenterX, y: height / 2)

            // Siri button on the right edge
            Capsule()
                .fill(fill(for: .control(.siri), base: Color(white: 0.55)))
                .overlay(Capsule().stroke(stroke(for: .control(.siri)), lineWidth: 2))
                .frame(width: 12, height: 64)
                .position(x: bodyCenterX + 97, y: 200)
                .onTapGesture { selection = .control(.siri) }
            VStack(spacing: 2) {
                Image(systemName: "mic.fill")
                Text("Siri").font(.caption2)
            }
            .foregroundStyle(isSelected(.control(.siri)) ? Color.accentColor : .secondary)
            .position(x: bodyCenterX + 122, y: 200)
            .onTapGesture { selection = .control(.siri) }

            // Power
            button(.power, symbol: "power", size: 28, at: CGPoint(x: bodyCenterX + 58, y: 36))

            // Clickpad
            clickpad.frame(width: 160, height: 160).position(x: bodyCenterX, y: 138)

            // Touch gestures entry
            Button {
                selection = .touch
            } label: {
                Label("触控手势 / 转圈", systemImage: "hand.draw")
                    .font(.caption)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Capsule().fill(isSelected(.touch) ? Color.accentColor.opacity(0.3) : Color.black.opacity(0.08)))
                    .overlay(Capsule().stroke(isSelected(.touch) ? Color.accentColor : .clear, lineWidth: 2))
                    .overlay(alignment: .topTrailing) { badge(.touch) }
            }
            .buttonStyle(.plain)
            .position(x: bodyCenterX, y: 240)

            // Back / TV
            button(.back, symbol: "chevron.left", at: CGPoint(x: bodyCenterX - 42, y: 296))
            button(.tv, symbol: "tv", at: CGPoint(x: bodyCenterX + 42, y: 296))
            // Play/Pause, Mute
            button(.playPause, symbol: "playpause.fill", at: CGPoint(x: bodyCenterX - 42, y: 362))
            button(.mute, symbol: "speaker.slash.fill", at: CGPoint(x: bodyCenterX - 42, y: 428))
            // Volume pill
            Capsule()
                .fill(Color(white: 0.22))
                .frame(width: 56, height: 122)
                .position(x: bodyCenterX + 42, y: 395)
            volumeHalf(.volumeUp, symbol: "plus", y: 365)
            volumeHalf(.volumeDown, symbol: "minus", y: 425)
        }
        .frame(width: width, height: height)
    }

    private var clickpad: some View {
        ZStack {
            Circle().fill(Color(white: 0.2))
            ringSegment(.ringUp, from: -135, to: -45, symbol: "chevron.up")
            ringSegment(.ringRight, from: -45, to: 45, symbol: "chevron.right")
            ringSegment(.ringDown, from: 45, to: 135, symbol: "chevron.down")
            ringSegment(.ringLeft, from: 135, to: 225, symbol: "chevron.left")
            Circle()
                .fill(fill(for: .control(.select), base: Color(white: 0.28)))
                .overlay(Circle().stroke(stroke(for: .control(.select)), lineWidth: 2))
                .frame(width: 70, height: 70)
                .overlay(Text("确认").font(.caption).foregroundStyle(.white.opacity(0.8)))
                .overlay(alignment: .topTrailing) { badge(.control(.select)) }
                .contentShape(Circle())
                .onTapGesture { selection = .control(.select) }
        }
    }

    private func ringSegment(_ control: RemoteControl, from: Double, to: Double, symbol: String) -> some View {
        let shape = RingSegmentShape(start: .degrees(from + 2), end: .degrees(to - 2), innerRatio: 0.5)
        let mid = (from + to) / 2 * Double.pi / 180
        return ZStack {
            shape.fill(fill(for: .control(control), base: Color(white: 0.2)))
            shape.stroke(stroke(for: .control(control)), lineWidth: 2)
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white.opacity(0.75))
                .offset(x: CGFloat(cos(mid)) * 60, y: CGFloat(sin(mid)) * 60)
            if badges.contains(.control(control)) {
                Circle().fill(Color.orange).frame(width: 7, height: 7)
                    .offset(x: CGFloat(cos(mid + 0.35)) * 64, y: CGFloat(sin(mid + 0.35)) * 64)
            }
        }
        .contentShape(shape)
        .onTapGesture { selection = .control(control) }
        .help(control.displayName)
    }

    private func button(_ control: RemoteControl, symbol: String, size: CGFloat = 52, at point: CGPoint) -> some View {
        Circle()
            .fill(fill(for: .control(control), base: Color(white: 0.22)))
            .overlay(Circle().stroke(stroke(for: .control(control)), lineWidth: 2))
            .overlay(Image(systemName: symbol)
                .font(.system(size: size * 0.34, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9)))
            .overlay(alignment: .topTrailing) { badge(.control(control)) }
            .frame(width: size, height: size)
            .contentShape(Circle())
            .onTapGesture { selection = .control(control) }
            .help(control.displayName)
            .position(point)
    }

    private func volumeHalf(_ control: RemoteControl, symbol: String, y: CGFloat) -> some View {
        Circle()
            .fill(fill(for: .control(control), base: Color(white: 0.22)))
            .overlay(Circle().stroke(stroke(for: .control(control)), lineWidth: 2))
            .overlay(Image(systemName: symbol)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white.opacity(0.9)))
            .overlay(alignment: .topTrailing) { badge(.control(control)) }
            .frame(width: 50, height: 50)
            .contentShape(Circle())
            .onTapGesture { selection = .control(control) }
            .help(control.displayName)
            .position(x: bodyCenterX + 42, y: y)
    }

    @ViewBuilder private func badge(_ s: RemoteSelection) -> some View {
        if badges.contains(s) {
            Circle().fill(Color.orange).frame(width: 9, height: 9).help("这个模式里改过")
        }
    }

    private func isSelected(_ s: RemoteSelection) -> Bool { selection == s }

    private func fill(for s: RemoteSelection, base: Color) -> Color {
        isSelected(s) ? Color.accentColor.opacity(0.85) : base
    }

    private func stroke(for s: RemoteSelection) -> Color {
        isSelected(s) ? Color.white : Color.clear
    }
}

/// An annular sector (angles in screen space: 0° = right, clockwise positive).
private struct RingSegmentShape: Shape {
    var start: Angle
    var end: Angle
    var innerRatio: CGFloat

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let outer = min(rect.width, rect.height) / 2
        let inner = outer * innerRatio
        var p = Path()
        p.addArc(center: c, radius: outer, startAngle: start, endAngle: end, clockwise: false)
        p.addArc(center: c, radius: inner, startAngle: end, endAngle: start, clockwise: true)
        p.closeSubpath()
        return p
    }
}
