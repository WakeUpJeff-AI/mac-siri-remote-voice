//
//  StatusMenuController.swift — the menu bar icon (reflects state) and its menu.
//
import AppKit
import Combine

final class StatusMenuController: NSObject, NSMenuDelegate {
    private let state: AppState
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var cancellables: Set<AnyCancellable> = []
    private var statusTip = ""
    private var modeTip = ""

    init(state: AppState) {
        self.state = state
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        item.button?.toolTip = "Siri Remote Voice"

        Publishers.CombineLatest4(state.$remoteConnected, state.$voiceState,
                                  state.$captureEnabled, state.$helperStatus)
            .receive(on: RunLoop.main)
            .sink { [weak self] connected, voice, capture, helper in
                self?.updateIcon(connected: connected, voice: voice, capture: capture, helper: helper)
            }
            .store(in: &cancellables)

        // The current mode as tiny text next to the icon (instead of popups on every switch).
        Publishers.CombineLatest4(state.$activeMode, state.$mouseMode, state.$manualMode,
                                  state.$settings.map(\.showModeInMenuBar).removeDuplicates())
            .receive(on: RunLoop.main)
            .sink { [weak self] mode, mouse, manual, show in
                self?.updateModeLabel(mode: mode, mouse: mouse, pinned: manual != nil, show: show)
            }
            .store(in: &cancellables)
    }

    // MARK: Mode label

    static func shortName(_ mode: ModeID) -> String {
        switch mode {
        case .general: return "通用"
        case .claude: return "Claude"
        case .chrome: return "浏览器"
        case .chatgpt: return "GPT"
        case .mouse: return "鼠标"
        }
    }

    private func updateModeLabel(mode: ModeID, mouse: Bool, pinned: Bool, show: Bool) {
        guard let button = item.button else { return }
        guard show else {
            button.attributedTitle = NSAttributedString(string: "")
            button.imagePosition = .imageOnly
            modeTip = ""
            refreshToolTip()
            return
        }
        var text = Self.shortName(mode)
        if pinned { text += "·固定" }
        if mouse { text += "·鼠标" }
        button.attributedTitle = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 10, weight: .medium),
            .baselineOffset: 1,
        ])
        button.imagePosition = .imageLeading
        modeTip = "当前模式：\(mode.displayName)\(pinned ? "（手动固定）" : "")\(mouse ? "，鼠标模式开" : "")"
        refreshToolTip()
    }

    /// One tooltip from both the status and the mode, whichever changed last.
    private func refreshToolTip() {
        item.button?.toolTip = (["Siri Remote Voice — \(statusTip)"] + (modeTip.isEmpty ? [] : [modeTip]))
            .joined(separator: "\n")
    }

    // MARK: Icon

    private func updateIcon(connected: Bool, voice: VoiceState, capture: Bool, helper: HelperStatus) {
        let symbol: String
        var tint: NSColor?
        var description: String
        switch voice {
        case .recording:
            symbol = "mic.fill"; tint = .systemRed; description = "正在录音"
        case .transcribing:
            symbol = "ellipsis.bubble.fill"; description = "转文字中"
        case .error:
            symbol = "exclamationmark.triangle.fill"; tint = .systemOrange; description = "出错了"
        case .idle:
            if !capture {
                symbol = "mic.slash"; description = "语音输入已暂停"
            } else if !connected {
                symbol = "appletvremote.gen4"; description = "遥控器未连接"
            } else if case .notInstalled = helper {
                symbol = "appletvremote.gen4"; tint = .systemOrange; description = "后台服务未安装"
            } else if case .error = helper {
                symbol = "exclamationmark.triangle"; tint = .systemOrange; description = "后台服务出错"
            } else {
                symbol = "appletvremote.gen4.fill"; description = "就绪"
            }
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
            ?? NSImage(systemSymbolName: "questionmark.circle", accessibilityDescription: description)
        image?.isTemplate = true
        item.button?.image = image
        item.button?.contentTintColor = tint
        item.button?.alphaValue = (!connected && voice == .idle && capture) ? 0.55 : 1
        statusTip = description
        refreshToolTip()
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        menu.addItem(info("遥控器：\(state.remoteConnected ? "已连接" : "未连接")"))
        if state.remoteConnected {
            let battery = info("遥控器电量：\(state.remoteBattery?.display ?? "读取中…")")
            if state.remoteBattery?.isLow == true {
                battery.attributedTitle = NSAttributedString(string: battery.title + "  电量低，请充电",
                                                             attributes: [.foregroundColor: NSColor.systemOrange])
            }
            menu.addItem(battery)
        }
        menu.addItem(info("后台服务：\(Self.helperText(state.helperStatus))"))
        if case .error(let message) = state.voiceState {
            menu.addItem(info("语音：\(message)"))
        }
        menu.addItem(.separator())

        let modeItem = NSMenuItem(title: "当前模式：\(modeTitle)", action: nil, keyEquivalent: "")
        let modeMenu = NSMenu()
        let autoItem = NSMenuItem(title: "自动（跟随前台 App）", action: #selector(chooseMode(_:)), keyEquivalent: "")
        autoItem.target = self
        autoItem.representedObject = nil
        autoItem.state = state.manualMode == nil ? .on : .off
        modeMenu.addItem(autoItem)
        modeMenu.addItem(.separator())
        for id in [ModeID.general] + ModeID.appModes {
            let m = NSMenuItem(title: id.displayName, action: #selector(chooseMode(_:)), keyEquivalent: "")
            m.target = self
            m.representedObject = id.rawValue
            m.state = state.manualMode == id ? .on : .off
            modeMenu.addItem(m)
        }
        modeItem.submenu = modeMenu
        menu.addItem(modeItem)

        let mouse = NSMenuItem(title: "鼠标模式", action: #selector(toggleMouseMode), keyEquivalent: "")
        mouse.target = self
        mouse.state = state.mouseMode ? .on : .off
        menu.addItem(mouse)

        let pause = NSMenuItem(title: "暂停语音输入", action: #selector(toggleCapture), keyEquivalent: "")
        pause.target = self
        pause.state = state.captureEnabled ? .off : .on
        menu.addItem(pause)

        menu.addItem(.separator())
        let recent = NSMenuItem(title: "最近转写", action: nil, keyEquivalent: "")
        recent.isEnabled = false
        menu.addItem(recent)
        let entries = state.history.prefix(5)
        if entries.isEmpty {
            menu.addItem(info("  （还没有）"))
        } else {
            for entry in entries {
                let flat = entry.text.replacingOccurrences(of: "\n", with: " ")
                let title = flat.count > 36 ? String(flat.prefix(36)) + "…" : flat
                let m = NSMenuItem(title: title, action: #selector(copyTranscript(_:)), keyEquivalent: "")
                m.target = self
                m.representedObject = entry.text
                m.toolTip = "点击复制"
                m.indentationLevel = 1
                menu.addItem(m)
            }
        }

        menu.addItem(.separator())
        menu.addItem(info(AppInfo.versionLine))
        if !AppInfo.isInstalledInApplications {
            let hint = info("⚠︎ 请从「应用程序」打开")
            hint.toolTip = AppInfo.notInApplicationsHint
            menu.addItem(hint)
        }
        let settings = NSMenuItem(title: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        let quit = NSMenuItem(title: "退出 Siri Remote Voice", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
    }

    private var modeTitle: String {
        if state.manualMode == nil { return "自动（\(state.activeMode.displayName)）" }
        return state.activeMode.displayName
    }

    private func info(_ title: String) -> NSMenuItem {
        let m = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        m.isEnabled = false
        return m
    }

    static func helperText(_ status: HelperStatus) -> String {
        switch status {
        case .notInstalled: return "未安装或未运行"
        case .connecting: return "连接中…"
        case .idle: return "运行中（待命）"
        case .capturing: return "运行中（正在接收）"
        case .error(let message): return "出错：\(message)"
        }
    }

    // MARK: Actions

    @objc private func chooseMode(_ sender: NSMenuItem) {
        state.manualMode = (sender.representedObject as? String).flatMap(ModeID.init(rawValue:))
        state.updateActiveMode()
    }

    @objc private func toggleMouseMode() {
        state.setMouseMode(!state.mouseMode)
    }

    @objc private func toggleCapture() {
        let enable = !state.captureEnabled
        state.captureEnabled = enable
        state.voice?.setCaptureEnabled(enable)
        state.hud?.showToast(enable ? "语音输入已恢复" : "语音输入已暂停",
                             systemImage: enable ? "mic.fill" : "mic.slash.fill")
    }

    @objc private func copyTranscript(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        state.hud?.showToast("已复制", systemImage: "doc.on.doc")
    }

    @objc private func openSettings() {
        state.openSettings()
    }
}
