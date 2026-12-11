//
//  Catalog.swift
//
//  The preset actions the Settings window offers, grouped and named in Chinese, plus a
//  human-readable title for any Action (also used by the HUD and menus).
//
import Foundation

struct ActionPreset: Hashable, Identifiable {
    let id: String
    let title: String
    let category: ActionCategory
    let action: Action
}

enum ActionCategory: String, CaseIterable, Hashable {
    case keys, editing, browser, claude, chatgpt, apps, windows, system, media, mouse, voice

    var displayName: String {
        switch self {
        case .keys: return "按键"
        case .editing: return "编辑"
        case .browser: return "浏览器"
        case .claude: return "Claude Code"
        case .chatgpt: return "ChatGPT"
        case .apps: return "App"
        case .windows: return "窗口"
        case .system: return "系统"
        case .media: return "媒体与音量"
        case .mouse: return "鼠标"
        case .voice: return "语音与本 App"
        }
    }
}

enum Catalog {
    private static func key(_ code: UInt16, cmd: Bool = false, shift: Bool = false,
                            opt: Bool = false, ctrl: Bool = false) -> Action {
        .keystroke(KeyCombo(code, command: cmd, shift: shift, option: opt, control: ctrl))
    }

    static let presets: [ActionPreset] = [
        // 按键
        .init(id: "key.return", title: "回车", category: .keys, action: key(KeyCodes.returnKey)),
        .init(id: "key.escape", title: "Esc", category: .keys, action: key(KeyCodes.escape)),
        .init(id: "key.tab", title: "Tab", category: .keys, action: key(KeyCodes.tab)),
        .init(id: "key.shiftTab", title: "⇧Tab", category: .keys, action: key(KeyCodes.tab, shift: true)),
        .init(id: "key.space", title: "空格", category: .keys, action: key(KeyCodes.space)),
        .init(id: "key.delete", title: "删除（退格）", category: .keys, action: key(KeyCodes.delete)),
        .init(id: "key.up", title: "方向键 ↑", category: .keys, action: key(KeyCodes.up)),
        .init(id: "key.down", title: "方向键 ↓", category: .keys, action: key(KeyCodes.down)),
        .init(id: "key.left", title: "方向键 ←", category: .keys, action: key(KeyCodes.left)),
        .init(id: "key.right", title: "方向键 →", category: .keys, action: key(KeyCodes.right)),
        .init(id: "key.pageUp", title: "上一页 PageUp", category: .keys, action: key(KeyCodes.pageUp)),
        .init(id: "key.pageDown", title: "下一页 PageDown", category: .keys, action: key(KeyCodes.pageDown)),
        .init(id: "key.ctrlC", title: "Ctrl-C（中断）", category: .keys, action: key(KeyCodes.c, ctrl: true)),
        // 编辑
        .init(id: "edit.undo", title: "撤销 ⌘Z", category: .editing, action: key(KeyCodes.z, cmd: true)),
        .init(id: "edit.redo", title: "重做 ⇧⌘Z", category: .editing, action: key(KeyCodes.z, cmd: true, shift: true)),
        .init(id: "edit.copy", title: "复制 ⌘C", category: .editing, action: key(KeyCodes.c, cmd: true)),
        .init(id: "edit.paste", title: "粘贴 ⌘V", category: .editing, action: key(KeyCodes.v, cmd: true)),
        .init(id: "edit.cut", title: "剪切 ⌘X", category: .editing, action: key(KeyCodes.x, cmd: true)),
        .init(id: "edit.selectAll", title: "全选 ⌘A", category: .editing, action: key(KeyCodes.a, cmd: true)),
        .init(id: "edit.find", title: "查找 ⌘F", category: .editing, action: key(KeyCodes.f, cmd: true)),
        // 浏览器
        .init(id: "browser.back", title: "后退", category: .browser, action: key(KeyCodes.leftBracket, cmd: true)),
        .init(id: "browser.forward", title: "前进", category: .browser, action: key(KeyCodes.rightBracket, cmd: true)),
        .init(id: "browser.reload", title: "刷新", category: .browser, action: key(KeyCodes.r, cmd: true)),
        .init(id: "browser.newTab", title: "新标签页", category: .browser, action: key(KeyCodes.t, cmd: true)),
        .init(id: "browser.closeTab", title: "关闭标签页", category: .browser, action: key(KeyCodes.w, cmd: true)),
        .init(id: "browser.reopenTab", title: "重新打开关闭的标签页", category: .browser, action: key(KeyCodes.t, cmd: true, shift: true)),
        .init(id: "browser.nextTab", title: "下一个标签页", category: .browser, action: key(KeyCodes.tab, ctrl: true)),
        .init(id: "browser.prevTab", title: "上一个标签页", category: .browser, action: key(KeyCodes.tab, shift: true, ctrl: true)),
        .init(id: "browser.addressBar", title: "地址栏", category: .browser, action: key(KeyCodes.l, cmd: true)),
        // Claude Code
        .init(id: "claude.interrupt", title: "打断 Claude（Esc）", category: .claude, action: key(KeyCodes.escape)),
        .init(id: "claude.ctrlC", title: "Ctrl-C", category: .claude, action: key(KeyCodes.c, ctrl: true)),
        .init(id: "claude.toggleMode", title: "切换工作模式（⇧Tab）", category: .claude, action: key(KeyCodes.tab, shift: true)),
        .init(id: "claude.compact", title: "输入 /compact", category: .claude, action: .typeText("/compact")),
        .init(id: "claude.clear", title: "输入 /clear", category: .claude, action: .typeText("/clear")),
        .init(id: "claude.model", title: "输入 /model", category: .claude, action: .typeText("/model")),
        .init(id: "claude.send", title: "发送（回车）", category: .claude, action: key(KeyCodes.returnKey)),
        // ChatGPT
        .init(id: "chatgpt.newChat", title: "新对话 ⌘N", category: .chatgpt, action: key(KeyCodes.n, cmd: true)),
        .init(id: "chatgpt.send", title: "发送（回车）", category: .chatgpt, action: key(KeyCodes.returnKey)),
        // App
        .init(id: "app.wheel", title: "App 切换转盘", category: .apps, action: .app(.appWheel)),
        .init(id: "app.cmdTab", title: "切换到上一个 App（⌘Tab）", category: .apps, action: key(KeyCodes.tab, cmd: true)),
        .init(id: "app.sameAppWindow", title: "同一 App 切换窗口（⌘`）", category: .apps, action: key(KeyCodes.grave, cmd: true)),
        .init(id: "app.claude", title: "打开 Claude", category: .apps, action: .openApp(bundleID: "com.anthropic.claudefordesktop", name: "Claude")),
        .init(id: "app.chrome", title: "打开 Chrome", category: .apps, action: .openApp(bundleID: "com.google.Chrome", name: "Chrome")),
        .init(id: "app.chatgpt", title: "打开 ChatGPT", category: .apps, action: .openApp(bundleID: "com.openai.chat", name: "ChatGPT")),
        .init(id: "app.terminal", title: "打开终端", category: .apps, action: .openApp(bundleID: "com.apple.Terminal", name: "终端")),
        .init(id: "app.finder", title: "打开访达", category: .apps, action: .openApp(bundleID: "com.apple.finder", name: "访达")),
        // 窗口
        .init(id: "window.leftHalf", title: "窗口放左半屏", category: .windows, action: .window(.leftHalf)),
        .init(id: "window.rightHalf", title: "窗口放右半屏", category: .windows, action: .window(.rightHalf)),
        .init(id: "window.maximize", title: "窗口铺满", category: .windows, action: .window(.maximize)),
        .init(id: "window.center", title: "窗口居中", category: .windows, action: .window(.center)),
        .init(id: "window.minimize", title: "最小化窗口", category: .windows, action: .window(.minimize)),
        .init(id: "window.close", title: "关闭窗口", category: .windows, action: .window(.close)),
        .init(id: "window.fullScreen", title: "全屏 / 退出全屏", category: .windows, action: .window(.toggleFullScreen)),
        // 系统
        .init(id: "system.missionControl", title: "调度中心", category: .system, action: .system(.missionControl)),
        .init(id: "system.appExpose", title: "当前 App 的所有窗口", category: .system, action: .system(.appExpose)),
        .init(id: "system.showDesktop", title: "显示桌面", category: .system, action: .system(.showDesktop)),
        .init(id: "system.prevDesktop", title: "切到左边的桌面", category: .system, action: .system(.previousDesktop)),
        .init(id: "system.nextDesktop", title: "切到右边的桌面", category: .system, action: .system(.nextDesktop)),
        .init(id: "system.screenshotArea", title: "截图（选区域）", category: .system, action: .system(.screenshotArea)),
        .init(id: "system.screenshotFull", title: "截图（全屏）", category: .system, action: .system(.screenshotFull)),
        .init(id: "system.lock", title: "锁屏", category: .system, action: .system(.lockScreen)),
        .init(id: "system.displaySleep", title: "关闭显示器", category: .system, action: .system(.displaySleep)),
        // 媒体
        .init(id: "media.playPause", title: "播放/暂停", category: .media, action: .media(.playPause)),
        .init(id: "media.next", title: "下一首", category: .media, action: .media(.next)),
        .init(id: "media.previous", title: "上一首", category: .media, action: .media(.previous)),
        .init(id: "media.volumeUp", title: "音量 +", category: .media, action: .media(.volumeUp)),
        .init(id: "media.volumeDown", title: "音量 −", category: .media, action: .media(.volumeDown)),
        .init(id: "media.mute", title: "静音", category: .media, action: .media(.mute)),
        // 鼠标
        .init(id: "mouse.toggle", title: "开关鼠标模式", category: .mouse, action: .mouse(.toggleMouseMode)),
        .init(id: "mouse.exit", title: "退出鼠标模式", category: .mouse, action: .mouse(.exitMouseMode)),
        .init(id: "mouse.leftClick", title: "鼠标左键", category: .mouse, action: .mouse(.leftClick)),
        .init(id: "mouse.rightClick", title: "鼠标右键", category: .mouse, action: .mouse(.rightClick)),
        .init(id: "mouse.scrollUp", title: "向上滚动", category: .mouse, action: .mouse(.scrollUp)),
        .init(id: "mouse.scrollDown", title: "向下滚动", category: .mouse, action: .mouse(.scrollDown)),
        // 语音与本 App
        .init(id: "voice.hold", title: "按住说话", category: .voice, action: .app(.voiceHold)),
        .init(id: "voice.pasteLast", title: "再粘贴一次上一条", category: .voice, action: .app(.pasteLastTranscript)),
        .init(id: "app.cycleMode", title: "切换模式", category: .voice, action: .app(.cycleMode)),
        .init(id: "app.settings", title: "打开设置", category: .voice, action: .app(.openSettings)),
        .init(id: "none", title: "不做任何事", category: .keys, action: .none),
    ]

    /// Presets valid for the ring spin.
    static let spinPresets: [ActionPreset] = [
        .init(id: "spin.scroll", title: "滚动页面", category: .mouse, action: .scroll(speed: 1)),
        .init(id: "spin.scrollFast", title: "快速滚动页面", category: .mouse, action: .scroll(speed: 2)),
        .init(id: "spin.volume", title: "调音量", category: .media,
              action: .spinSteps(clockwise: .media(.volumeUp), counterClockwise: .media(.volumeDown), stepDegrees: 30)),
        .init(id: "spin.tabs", title: "切换标签页", category: .browser,
              action: .spinSteps(clockwise: key(KeyCodes.tab, ctrl: true),
                                 counterClockwise: key(KeyCodes.tab, shift: true, ctrl: true), stepDegrees: 45)),
        .init(id: "spin.arrowsVertical", title: "方向键 ↑↓", category: .keys,
              action: .spinSteps(clockwise: key(KeyCodes.down), counterClockwise: key(KeyCodes.up), stepDegrees: 30)),
        .init(id: "spin.undoRedo", title: "撤销 / 重做", category: .editing,
              action: .spinSteps(clockwise: key(KeyCodes.z, cmd: true, shift: true),
                                 counterClockwise: key(KeyCodes.z, cmd: true), stepDegrees: 45)),
        .init(id: "spin.desktops", title: "切换桌面", category: .system,
              action: .spinSteps(clockwise: .system(.nextDesktop), counterClockwise: .system(.previousDesktop), stepDegrees: 90)),
        .init(id: "none", title: "不做任何事", category: .keys, action: .none),
    ]

    static func preset(for action: Action) -> ActionPreset? {
        presets.first { $0.action == action } ?? spinPresets.first { $0.action == action }
    }

    /// Readable title for any action, preset or custom.
    static func title(for action: Action) -> String {
        if let p = preset(for: action) { return p.title }
        switch action {
        case .none: return "不做任何事"
        case .keystroke(let k): return "快捷键 \(k.display)"
        case .typeText(let s): return "输入「\(s.count > 20 ? String(s.prefix(20)) + "…" : s)」"
        case .openApp(_, let name): return "打开 \(name)"
        case .scroll(let speed): return speed == 1 ? "滚动页面" : "滚动页面 ×\(speed)"
        case .spinSteps(let cw, let ccw, _): return "顺时针：\(title(for: cw)) / 逆时针：\(title(for: ccw))"
        case .macro(let list): return "连续操作：" + list.map { title(for: $0) }.joined(separator: " → ")
        case .media(let m): return "媒体 \(m.rawValue)"
        case .system(let s): return "系统 \(s.rawValue)"
        case .window(let w): return "窗口 \(w.rawValue)"
        case .mouse(let m): return "鼠标 \(m.rawValue)"
        case .app(let a): return "App \(a.rawValue)"
        }
    }
}
