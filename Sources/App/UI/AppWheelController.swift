//
//  AppWheelController.swift — the app-switcher wheel. Apps sit on a circle (first one at the
//  top, then clockwise); the remote moves the highlight, Select / confirm() activates it.
//
import AppKit
import SwiftUI

final class AppWheelModel: ObservableObject {
    @Published var apps: [AppRef] = []
    @Published var selected = 0
}

/// Accepts key status only so Esc reaches it after the user clicked the wheel with the mouse.
private final class WheelPanel: NSPanel {
    var onEscape: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onEscape?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == KeyCodes.escape { onEscape?() } else { super.keyDown(with: event) }
    }
}

final class AppWheelController: AppWheelPresenting {
    private let model = AppWheelModel()
    private var panel: WheelPanel?
    private var idleWork: DispatchWorkItem?
    private var keyMonitor: Any?
    private var clickMonitor: Any?
    private var localKeyMonitor: Any?
    private var open_ = false

    private static let size = NSSize(width: 520, height: 520)
    private static let idleTimeout: TimeInterval = 8

    var isOpen: Bool { UIThread.sync { open_ } }

    func open(apps: [AppRef]) {
        UIThread.sync {
            guard !apps.isEmpty else {
                AppState.shared.hud?.showToast("App 转盘是空的，请在设置里添加 App", systemImage: "circle.dashed")
                return
            }
            model.apps = apps
            // Start on the frontmost app if it is in the wheel, else the first one.
            let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            model.selected = apps.firstIndex { $0.bundleID == front } ?? 0
            let panel = ensurePanel()
            center(panel)
            if !open_ {
                open_ = true
                panel.alphaValue = 0
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.15
                    panel.animator().alphaValue = 1
                }
                installMonitors()
            }
            touch()
        }
    }

    func moveSelection(by delta: Int) {
        UIThread.sync {
            guard open_, !model.apps.isEmpty else { return }
            let n = model.apps.count
            model.selected = ((model.selected + delta) % n + n) % n
            touch()
        }
    }

    func pointSelection(angle: Double) {
        UIThread.sync {
            guard open_, !model.apps.isEmpty, angle.isFinite else { return }
            let index = AppWheelGeometry.index(forAngle: angle, count: model.apps.count)
            if index != model.selected { model.selected = index }
            touch()
        }
    }

    @discardableResult
    func confirm() -> AppRef? {
        UIThread.sync {
            guard open_, model.apps.indices.contains(model.selected) else { return nil }
            let app = model.apps[model.selected]
            closeNow()
            activate(app)
            return app
        }
    }

    func close() {
        UIThread.sync { closeNow() }
    }

    // MARK: Internals

    private func select(_ index: Int) {
        guard model.apps.indices.contains(index) else { return }
        model.selected = index
        confirm()
    }

    private func touch() {
        idleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.closeNow() }
        idleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleTimeout, execute: work)
    }

    private func closeNow() {
        idleWork?.cancel()
        idleWork = nil
        removeMonitors()
        guard open_, let panel else { return }
        open_ = false
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.open_ else { return }
            panel.orderOut(nil)
        })
    }

    /// Activates (or launches) the app. NSWorkspace.openApplication is used for running apps too:
    /// a direct NSRunningApplication.activate() from an accessory app can be refused by
    /// macOS 14 cooperative activation.
    private func activate(_ app: AppRef) {
        guard let url = UIAppLookup.url(for: app.bundleID) else {
            AppState.shared.hud?.showError("没有找到「\(app.name)」，可能没有安装")
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            if let error {
                Log.error("wheel: open \(app.bundleID) failed: \(error.localizedDescription)")
                DispatchQueue.main.async { AppState.shared.hud?.showError("打开「\(app.name)」失败") }
            }
        }
    }

    private func installMonitors() {
        removeMonitors()
        // Esc closes the wheel — locally when the wheel became key after a click, and globally
        // otherwise (global key monitoring works because the app has Accessibility access).
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == KeyCodes.escape { self?.closeNow() }
        }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.closeNow()   // click outside the wheel
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.panel, event.keyCode == KeyCodes.escape else { return event }
            self.closeNow()
            return nil
        }
    }

    private func removeMonitors() {
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        if let m = clickMonitor { NSEvent.removeMonitor(m) }
        if let m = localKeyMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil
        clickMonitor = nil
        localKeyMonitor = nil
    }

    private func ensurePanel() -> WheelPanel {
        if let panel { return panel }
        let p = WheelPanel(contentRect: NSRect(origin: .zero, size: Self.size),
                           styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: true)
        p.level = .popUpMenu
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.becomesKeyOnlyIfNeeded = false   // a mouse click makes it key, so Esc reaches it
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.onEscape = { [weak self] in self?.closeNow() }
        let host = NSHostingView(rootView: AppWheelView(model: model,
                                                        onHover: { [weak self] i in
                                                            self?.model.selected = i
                                                            self?.touch()
                                                        },
                                                        onClick: { [weak self] i in self?.select(i) }))
        host.frame = NSRect(origin: .zero, size: Self.size)
        p.contentView = host
        panel = p
        return p
    }

    private func center(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        panel.setFrame(NSRect(x: frame.midX - Self.size.width / 2, y: frame.midY - Self.size.height / 2,
                              width: Self.size.width, height: Self.size.height), display: false)
    }
}

/// Item i sits at angle π/2 − i·2π/n (top first, then clockwise), in maths orientation
/// (0 = right, counter-clockwise positive) — the same convention as pointSelection(angle:).
enum AppWheelGeometry {
    static func angle(of index: Int, count: Int) -> Double {
        Double.pi / 2 - Double(index) * 2 * Double.pi / Double(max(count, 1))
    }

    static func index(forAngle angle: Double, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let step = 2 * Double.pi / Double(count)
        let fromTopClockwise = (Double.pi / 2 - angle)
        let wrapped = fromTopClockwise.truncatingRemainder(dividingBy: 2 * Double.pi)
        let positive = wrapped < 0 ? wrapped + 2 * Double.pi : wrapped
        return Int((positive / step).rounded()) % count
    }
}

// MARK: - SwiftUI

private struct AppWheelView: View {
    @ObservedObject var model: AppWheelModel
    let onHover: (Int) -> Void
    let onClick: (Int) -> Void

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let radius = side / 2 - 100
            ZStack {
                Circle()
                    .fill(Color.black.opacity(0.72))
                    .frame(width: side - 12, height: side - 12)
                    .position(center)
                Circle()
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                    .frame(width: radius * 2, height: radius * 2)
                    .position(center)
                if model.apps.indices.contains(model.selected) {
                    VStack(spacing: 4) {
                        Text(model.apps[model.selected].name)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text("确认键打开 · 返回键 / Esc 关闭")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    .frame(width: radius * 1.3)
                    .position(center)
                }
                ForEach(Array(model.apps.enumerated()), id: \.offset) { i, app in
                    let a = AppWheelGeometry.angle(of: i, count: model.apps.count)
                    WheelItem(app: app, highlighted: i == model.selected)
                        .position(x: center.x + radius * CGFloat(cos(a)), y: center.y - radius * CGFloat(sin(a)))
                        .onHover { inside in if inside { onHover(i) } }
                        .onTapGesture { onClick(i) }
                }
            }
        }
        .animation(.spring(response: 0.22, dampingFraction: 0.8), value: model.selected)
    }
}

private struct WheelItem: View {
    let app: AppRef
    let highlighted: Bool

    var body: some View {
        let installed = UIAppLookup.isInstalled(app.bundleID)
        VStack(spacing: 4) {
            Image(nsImage: UIAppLookup.icon(for: app.bundleID))
                .resizable()
                .interpolation(.high)
                .frame(width: 64, height: 64)
                .opacity(installed ? 1 : 0.35)
                .overlay(alignment: .bottomTrailing) {
                    if !installed {
                        Image(systemName: "questionmark.circle.fill")
                            .foregroundStyle(.white, .gray)
                            .font(.system(size: 18))
                    }
                }
            Text(installed ? app.name : "\(app.name)（未安装）")
                .font(.system(size: 12, weight: highlighted ? .semibold : .regular))
                .foregroundStyle(.white.opacity(highlighted ? 1 : 0.75))
                .lineLimit(1)
                .frame(maxWidth: 110)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.white.opacity(highlighted ? 0.22 : 0))
        )
        .scaleEffect(highlighted ? 1.3 : 1)
        .contentShape(Rectangle())
    }
}
