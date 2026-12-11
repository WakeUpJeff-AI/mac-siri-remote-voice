//
//  SettingsOtherTabs.swift — App 转盘, 状态 and 历史 tabs of the Settings window.
//
import AppKit
import ApplicationServices
import Combine
import IOKit.hid
import SwiftUI

// MARK: - App 转盘

struct WheelSettingsTab: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("按 TV 键打开 App 转盘：在外圈上画圈或按方向键选择，按确认键打开。顺序从正上方开始，顺时针排列。")
                .foregroundStyle(.secondary)
            List {
                ForEach(Array(state.settings.wheelApps.enumerated()), id: \.offset) { index, app in
                    HStack(spacing: 10) {
                        Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 20)
                        Image(nsImage: UIAppLookup.icon(for: app.bundleID))
                            .resizable().frame(width: 28, height: 28)
                            .opacity(UIAppLookup.isInstalled(app.bundleID) ? 1 : 0.4)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(app.name + (UIAppLookup.isInstalled(app.bundleID) ? "" : "（未安装）"))
                            Text(app.bundleID).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { move(index, by: -1) } label: { Image(systemName: "arrow.up") }
                            .disabled(index == 0).help("上移")
                        Button { move(index, by: 1) } label: { Image(systemName: "arrow.down") }
                            .disabled(index == state.settings.wheelApps.count - 1).help("下移")
                        Button(role: .destructive) {
                            state.settings.wheelApps.remove(at: index)
                        } label: { Image(systemName: "trash") }
                        .help("移除")
                    }
                    .buttonStyle(.borderless)
                    .padding(.vertical, 2)
                }
                .onMove { from, to in state.settings.wheelApps.move(fromOffsets: from, toOffset: to) }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            HStack {
                Button("添加 App…") {
                    guard let app = UIAppLookup.pickApplication(message: "选择要放进 App 转盘的 App") else { return }
                    if !state.settings.wheelApps.contains(where: { $0.bundleID == app.bundleID }) {
                        state.settings.wheelApps.append(app)
                    }
                }
                Spacer()
                Button("恢复默认列表") { state.settings.wheelApps = InstalledDefaults.wheelApps() }
            }
        }
        .padding(8)
    }

    private func move(_ index: Int, by delta: Int) {
        let target = index + delta
        guard state.settings.wheelApps.indices.contains(index),
              state.settings.wheelApps.indices.contains(target) else { return }
        state.settings.wheelApps.swapAt(index, target)
    }
}

// MARK: - 状态

final class PermissionStatus: ObservableObject {
    @Published var accessibility = false
    @Published var inputMonitoring = false
    @Published var packetLogger = false
    @Published var apiKey = false
    @Published var helperInstalled = false

    static let packetLoggerPath = "/Applications/PacketLogger.app"

    private var timer: Timer?

    /// Runs `refresh` every 2 s while `on`; no timer exists otherwise (the old one kept firing
    /// with the window closed).
    func setPolling(_ on: Bool) {
        if on {
            guard timer == nil else { return }
            let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.refresh() }
            t.tolerance = 0.5
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else {
            timer?.invalidate()
            timer = nil
        }
    }

    deinit { timer?.invalidate() }

    /// Cheap checks, run every 2 s while the 状态 tab is visible.
    func refresh() {
        AppState.shared.voice?.refreshHelperPresence()
        accessibility = AXIsProcessTrusted()
        inputMonitoring = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
        packetLogger = FileManager.default.fileExists(atPath: Self.packetLoggerPath)
        helperInstalled = HelperInstaller.isInstalled
    }

    /// API key lookup: only on appear (the key is saved from this window, which re-runs it).
    func refreshAPIKey() {
        apiKey = APIKeyStore.hasAPIKey
    }
}

struct StatusSettingsTab: View {
    @ObservedObject var state: AppState
    @ObservedObject var nav: SettingsNavigation
    @StateObject private var status = PermissionStatus()
    @State private var helperBusy = false
    @State private var helperMessage: String?
    @State private var confirmUninstall = false

    var body: some View {
        Form {
            Section {
                row(ok: state.remoteConnected,
                    title: "遥控器",
                    detail: state.remoteConnected ? "已连接" : "未连接。配对方法：同时按住「返回」和「音量 +」约 5 秒，然后在 系统设置 › 蓝牙 里点「连接」。") {
                    Button("打开蓝牙设置") { open("x-apple.systempreferences:com.apple.BluetoothSettings") }
                }
                if state.remoteConnected { batteryRow }
                helperRow
                row(ok: status.packetLogger,
                    title: "PacketLogger",
                    detail: status.packetLogger
                        ? "已找到 \(PermissionStatus.packetLoggerPath)"
                        : "没找到。请从 Apple 开发者网站下载「Additional Tools for Xcode」，把其中的 PacketLogger.app 拖到「应用程序」。") {
                    Button("打开下载页面") { open("https://developer.apple.com/download/all/") }
                }
                row(ok: status.accessibility,
                    title: "辅助功能",
                    detail: status.accessibility ? "已允许（用于发送按键、粘贴、窗口操作）" : "未允许：无法发送按键和粘贴文字。") {
                    Button("去允许") {
                        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                        _ = AXIsProcessTrustedWithOptions(options)
                        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                    }
                }
                row(ok: status.inputMonitoring,
                    title: "输入监控",
                    detail: status.inputMonitoring ? "已允许（用于读取遥控器按键）" : "未允许：无法读取遥控器按键。") {
                    Button("去允许") {
                        _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
                        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")
                    }
                }
                row(ok: status.apiKey,
                    title: "OpenAI API Key",
                    detail: status.apiKey ? "已保存" : "还没有保存，语音转文字需要它。") {
                    Button("去填写") { nav.tab = .general }
                }
            } header: {
                Text("所有项目都是绿色时，就可以开始使用了。")
            }
        }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) { AppVersionFooter() }
        .onAppear {
            status.refresh()
            status.refreshAPIKey()
            status.setPolling(nav.windowVisible && nav.tab == .status)
        }
        .onDisappear { status.setPolling(false) }
        .onChange(of: nav.tab) { _, tab in
            if tab == .status { status.refreshAPIKey() }
            status.setPolling(nav.windowVisible && tab == .status)
        }
        .onChange(of: nav.windowVisible) { _, visible in
            if visible && nav.tab == .status { status.refresh() }
            status.setPolling(visible && nav.tab == .status)
        }
        .confirmationDialog("卸载后台服务？", isPresented: $confirmUninstall) {
            Button("卸载", role: .destructive) { runHelper(install: false) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("卸载后将无法使用遥控器的麦克风，需要输入管理员密码。")
        }
    }

    private var batteryRow: some View {
        let battery = state.remoteBattery
        let low = battery?.isLow == true
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: Self.batterySymbol(battery))
                .foregroundStyle(low ? Color.orange : (battery == nil ? Color.secondary : Color.green))
                .font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                Text("遥控器电量").font(.headline)
                if let battery {
                    Text(battery.display + (low ? "  电量低，请用 USB-C 充电" : ""))
                        .font(.callout).foregroundStyle(low ? Color.orange : .secondary)
                } else {
                    Text("读取中…。如果一直没有数字，请在 系统设置 › 隐私与安全性 › 蓝牙 里允许 Siri Remote Voice。")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            if battery == nil {
                Button("打开蓝牙权限") { open("x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") }
            }
        }
        .padding(.vertical, 3)
    }

    static func batterySymbol(_ battery: RemoteBattery?) -> String {
        guard let battery else { return "battery.0" }
        if battery.charging == true { return "battery.100.bolt" }
        switch battery.percent {
        case ..<13: return "battery.0"
        case ..<38: return "battery.25"
        case ..<63: return "battery.50"
        case ..<88: return "battery.75"
        default: return "battery.100"
        }
    }

    private var helperRow: some View {
        let ok: Bool
        let text: String
        switch state.helperStatus {
        case .idle, .capturing:
            ok = true
            text = StatusMenuController.helperText(state.helperStatus)
        case .connecting:
            ok = false
            text = "连接中…"
        case .error(let message):
            ok = false
            text = "出错：\(message)"
        case .notInstalled:
            ok = false
            text = status.helperInstalled ? "已安装但没有运行，可以尝试重新安装。" : "未安装。它负责从蓝牙数据中取出遥控器的语音，需要管理员密码安装一次。"
        }
        return row(ok: ok, title: "后台服务", detail: helperMessage.map { text + "\n" + $0 } ?? text) {
            HStack {
                if helperBusy { ProgressView().controlSize(.small) }
                Button(status.helperInstalled ? "重新安装" : "安装") { runHelper(install: true) }
                    .disabled(helperBusy)
                if status.helperInstalled {
                    Button("卸载") { confirmUninstall = true }.disabled(helperBusy)
                }
            }
        }
    }

    private func row<Fix: View>(ok: Bool, title: String, detail: String,
                                @ViewBuilder fix: () -> Fix) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(ok ? Color.green : Color.red)
                .font(.title3)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            fix()
        }
        .padding(.vertical, 3)
    }

    private func runHelper(install: Bool) {
        helperBusy = true
        helperMessage = nil
        let done: (HelperInstaller.Outcome) -> Void = { outcome in
            helperBusy = false
            status.refresh()
            switch outcome {
            case .success:
                helperMessage = install ? "✓ 已安装" : "✓ 已卸载"
                if install, state.captureEnabled {
                    // Reconnect the voice pipeline to the fresh helper.
                    state.voice?.setCaptureEnabled(false)
                    state.voice?.setCaptureEnabled(true)
                }
            case .cancelled:
                helperMessage = "已取消"
            case .failed(let message):
                helperMessage = (install ? "安装失败：" : "卸载失败：") + message
            }
        }
        if install { HelperInstaller.install(completion: done) } else { HelperInstaller.uninstall(completion: done) }
    }

    private func open(_ string: String) {
        if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }
}

// MARK: - 历史

struct HistorySettingsTab: View {
    @ObservedObject var state: AppState
    @State private var confirmClear = false

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日 HH:mm"
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Toggle("保存转写历史（最多 100 条，仅存在本机）", isOn: $state.settings.historyEnabled)
                Spacer()
                Button("全部清除…", role: .destructive) { confirmClear = true }
                    .disabled(state.history.isEmpty)
            }
            if state.history.isEmpty {
                VStack {
                    Spacer()
                    Text("还没有转写记录").foregroundStyle(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                List {
                    ForEach(state.history) { entry in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(Self.dateFormatter.string(from: entry.date))
                                    Text(String(format: "%.1f 秒", entry.seconds))
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                Text(entry.text)
                                    .textSelection(.enabled)
                                    .lineLimit(4)
                            }
                            Spacer()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(entry.text, forType: .string)
                            } label: { Image(systemName: "doc.on.doc") }
                            .help("复制")
                            Button(role: .destructive) {
                                state.deleteTranscript(entry.id)
                            } label: { Image(systemName: "trash") }
                            .help("删除")
                        }
                        .buttonStyle(.borderless)
                        .padding(.vertical, 3)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
        .padding(8)
        .confirmationDialog("清除全部转写历史？", isPresented: $confirmClear) {
            Button("全部清除", role: .destructive) { state.clearHistory() }
            Button("取消", role: .cancel) {}
        }
    }
}
