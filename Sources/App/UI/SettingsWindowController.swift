//
//  SettingsWindowController.swift — the single Settings window (SwiftUI TabView in an NSWindow).
//
import AppKit
import ServiceManagement
import SwiftUI

enum SettingsTab: Hashable {
    case general, buttons, wheel, status, history
}

/// Window-level state the tabs share (selected tab, whether the window is on screen).
final class SettingsNavigation: ObservableObject {
    @Published var tab: SettingsTab = .general
    @Published var windowVisible = false
}

final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let state: AppState
    private let nav = SettingsNavigation()
    private var window: NSWindow?
    private var hasSavedFrame = false
    private static let frameName = "SettingsWindow"

    init(state: AppState) {
        self.state = state
        super.init()
    }

    /// Opens the window; on first launch it opens on the 状态 tab (onboarding).
    func show() {
        UIThread.async { [self] in present(tab: Onboarding.isComplete ? nil : .status) }
    }

    func show(tab: SettingsTab) {
        UIThread.async { [self] in present(tab: tab) }
    }

    private func present(tab: SettingsTab?) {
        Onboarding.markComplete()
        if let tab { nav.tab = tab }
        let window = ensureWindow()
        nav.windowVisible = true
        NSApp.activate(ignoringOtherApps: true)
        if !window.isVisible && !hasSavedFrame { window.center() }
        hasSavedFrame = true   // from now on keep wherever the user put it
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        nav.windowVisible = false
    }

    private func ensureWindow() -> NSWindow {
        if let window { return window }
        let root = SettingsRootView(state: state, nav: nav)
        let controller = NSHostingController(rootView: root)
        let w = NSWindow(contentViewController: controller)
        w.title = "Siri Remote Voice 设置"
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        w.setContentSize(NSSize(width: 820, height: 640))
        w.contentMinSize = NSSize(width: 760, height: 560)
        w.isReleasedWhenClosed = false
        w.delegate = self
        // setFrameAutosaveName restores a saved frame if there is one; centre only the first time.
        hasSavedFrame = w.setFrameUsingName(Self.frameName)
        w.setFrameAutosaveName(Self.frameName)
        window = w
        return w
    }
}

// MARK: - Root

private struct SettingsRootView: View {
    @ObservedObject var state: AppState
    @ObservedObject var nav: SettingsNavigation

    var body: some View {
        TabView(selection: $nav.tab) {
            GeneralSettingsTab(state: state)
                .tabItem { Label("通用", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            ButtonsSettingsTab(state: state)
                .tabItem { Label("按键", systemImage: "appletvremote.gen4") }
                .tag(SettingsTab.buttons)
            WheelSettingsTab(state: state)
                .tabItem { Label("App 转盘", systemImage: "circle.circle") }
                .tag(SettingsTab.wheel)
            StatusSettingsTab(state: state, nav: nav)
                .tabItem { Label("状态", systemImage: "checkmark.shield") }
                .tag(SettingsTab.status)
            HistorySettingsTab(state: state)
                .tabItem { Label("历史", systemImage: "clock.arrow.circlepath") }
                .tag(SettingsTab.history)
        }
        .padding(12)
        .frame(minWidth: 740, minHeight: 540)
    }
}

// MARK: - 通用

private struct GeneralSettingsTab: View {
    @ObservedObject var state: AppState
    @State private var keyInput = ""
    @State private var hasKey = false   // read on appear, not on every view init
    @State private var keyMessage: String?
    @State private var languagesText = ""
    @State private var loginState: LaunchAtLogin.State = .disabled
    @State private var loginFailed = false

    var body: some View {
        Form {
            Section("OpenAI 转写") {
                HStack {
                    SecureField("API Key（sk-…）", text: $keyInput)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(saveKey)
                    Button("保存", action: saveKey)
                        .disabled(keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                HStack(spacing: 6) {
                    Image(systemName: hasKey ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(hasKey ? .green : .red)
                    Text(hasKey ? "已保存 API Key（出于安全不显示内容）" : "还没有保存 API Key")
                        .foregroundStyle(.secondary)
                    Spacer()
                    if hasKey {
                        Button("删除已保存的 Key", role: .destructive) {
                            APIKeyStore.deleteAPIKey()
                            hasKey = APIKeyStore.hasAPIKey
                            keyMessage = hasKey ? "删除失败" : "已删除"
                        }
                    }
                }
                if let keyMessage {
                    Text(keyMessage).font(.caption).foregroundStyle(.secondary)
                }
                TextField("模型", text: $state.settings.voice.model)
                TextField("语言（逗号分隔，如 zh, en）", text: $languagesText)
                    .onChange(of: languagesText) { _, text in
                        state.settings.voice.languages = Self.parseLanguages(text)
                    }
                TextField("提示词（专有名词、风格提示，可留空）", text: $state.settings.voice.prompt, axis: .vertical)
                    .lineLimit(2...4)
            }
            Section("转写之后") {
                Toggle("自动粘贴到当前输入位置", isOn: $state.settings.voice.autoPaste)
                Toggle("粘贴后按回车", isOn: $state.settings.voice.pressEnterAfterPaste)
                    .disabled(!state.settings.voice.autoPaste)
                Toggle("提示音", isOn: $state.settings.soundsEnabled)
                Toggle("保存转写历史", isOn: $state.settings.historyEnabled)
            }
            Section("遥控器与系统") {
                Toggle("开机自动启动", isOn: Binding(
                    get: { loginState != .disabled },
                    set: { on in
                        LaunchAtLogin.apply(on)
                        loginState = LaunchAtLogin.state
                        // Store what actually happened, so a failed register doesn't read as "on".
                        state.settings.launchAtLogin = loginState != .disabled
                        if on && loginState == .disabled { loginFailed = true }
                    }))
                if loginState == .requiresApproval {
                    HStack {
                        Text("还需要在 系统设置 › 通用 › 登录项 里允许 Siri Remote Voice。")
                            .font(.callout).foregroundStyle(.orange)
                        Spacer()
                        Button("打开登录项设置") { SMAppService.openSystemSettingsLoginItems() }
                    }
                } else if loginFailed {
                    Text("设置开机自动启动失败，可以在 系统设置 › 通用 › 登录项 里手动添加。")
                        .font(.callout).foregroundStyle(.red)
                }
                Toggle("独占遥控器（避免 macOS 同时响应遥控器按键）", isOn: $state.settings.seizeRemote)
                Toggle("菜单栏图标旁显示当前模式", isOn: $state.settings.showModeInMenuBar)
                Toggle("遥控器断开 1 分钟后暂停后台抓包（更省电）", isOn: $state.settings.pauseCaptureWhenRemoteAway)
                Text("默认关闭：只要 App 开着、语音没暂停，后台服务就一直在读蓝牙数据，这样随时按住就能说。打开后，遥控器休眠或断开 1 分钟，后台服务就停止读取并还原蓝牙调试设置，遥控器一连上再自动恢复；代价是隔了一阵再拿起遥控器，第一句话开头的一两秒可能录不到。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("滚动与指针") {
                Picker("滚动方向", selection: $state.settings.naturalScroll) {
                    Text("自然滚动（像 Mac 触控板：手指往上，内容往上）").tag(true)
                    Text("传统滚动（手指往上，内容往下）").tag(false)
                }
                .pickerStyle(.radioGroup)
                Text("对触控板单指上下拖动、鼠标模式的双指滚动、外圈转圈滚动都有效，改了马上生效。")
                    .font(.caption).foregroundStyle(.secondary)
                speedSlider("滚动速度", value: $state.settings.dragScrollSpeed, range: AppSettings.dragScrollSpeedRange)
                speedSlider("鼠标模式指针速度", value: $state.settings.pointerSpeed, range: AppSettings.pointerSpeedRange)
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) { AppVersionFooter() }
        .onAppear {
            hasKey = APIKeyStore.hasAPIKey
            languagesText = state.settings.voice.languages.joined(separator: ", ")
            loginState = LaunchAtLogin.state
        }
    }

    private func speedSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        LabeledContent(title) {
            HStack {
                Slider(value: value, in: range)
                Text(String(format: value.wrappedValue < 1 ? "%.2f×" : "%.1f×", value.wrappedValue))
                    .monospacedDigit()
                    .frame(width: 44, alignment: .trailing)
                Button("默认") { value.wrappedValue = 1 }
                    .disabled(abs(value.wrappedValue - 1) < 0.01)
            }
        }
    }

    private func saveKey() {
        let trimmed = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let ok = APIKeyStore.saveAPIKey(trimmed)
        keyInput = ""
        hasKey = APIKeyStore.hasAPIKey
        keyMessage = ok ? "已保存" : "保存失败，请重试"
    }

    static func parseLanguages(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == "，" || $0 == " " })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

// MARK: - Version footer

struct AppVersionFooter: View {
    var body: some View {
        VStack(spacing: 4) {
            if !AppInfo.isInstalledInApplications {
                Text(AppInfo.notInApplicationsHint)
                    .font(.caption).foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
            }
            Text(AppInfo.versionLine)
                .font(.caption).foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }
}
