//
//  HUDController.swift — the capsule at the top of the screen (recording / transcribing /
//  result / error / toast). A borderless, non-activating panel that ignores the mouse, so it
//  never takes focus away from the app the user is dictating into.
//
import AppKit
import SwiftUI

final class HUDModel: ObservableObject {
    enum Content: Equatable {
        case hidden
        case recording(elapsed: TimeInterval, warning: String?)
        case transcribing
        case result(text: String, pasted: Bool)
        case error(String)
        case toast(String, systemImage: String)
    }

    @Published var content: Content = .hidden
    /// Recent input levels (oldest first), drives the level bars.
    @Published var levels: [Float] = Array(repeating: 0, count: HUDModel.barCount)

    static let barCount = 9
}

final class HUDController: HUDPresenting {
    private let model = HUDModel()
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private var visible = false

    private static let panelSize = NSSize(width: 600, height: 64)

    // MARK: HUDPresenting

    func showRecording(elapsed: TimeInterval, level: Float, warning: String?) {
        UIThread.async { [self] in
            var levels = model.levels
            levels.removeFirst()
            levels.append(max(0, min(1, level.isFinite ? level : 0)))
            model.levels = levels
            present(.recording(elapsed: elapsed, warning: warning), hideAfter: nil)
        }
    }

    func showTranscribing() {
        UIThread.async { [self] in present(.transcribing, hideAfter: nil) }
    }

    func showResult(_ text: String, pasted: Bool) {
        UIThread.async { [self] in present(.result(text: text, pasted: pasted), hideAfter: 2) }
    }

    func showError(_ message: String) {
        UIThread.async { [self] in present(.error(message), hideAfter: 4) }
    }

    func showToast(_ message: String, systemImage: String) {
        UIThread.async { [self] in
            // A toast must not cut off a recording or hide "转文字中…" (its 1.5 s timer would
            // fade the capsule out while the transcription is still running).
            if visible {
                switch model.content {
                case .recording, .transcribing: return
                default: break
                }
            }
            present(.toast(message, systemImage: systemImage), hideAfter: 1.5)
        }
    }

    func hide() {
        UIThread.async { [self] in fadeOut() }
    }

    // MARK: Panel

    private func present(_ content: HUDModel.Content, hideAfter seconds: TimeInterval?) {
        if case .recording = content {} else { model.levels = Array(repeating: 0, count: HUDModel.barCount) }
        model.content = content
        let panel = ensurePanel()
        position(panel)
        hideWork?.cancel()
        hideWork = nil
        if !visible {
            visible = true
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                panel.animator().alphaValue = 1
            }
        } else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
        }
        if let seconds {
            let work = DispatchWorkItem { [weak self] in self?.fadeOut() }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
    }

    private func fadeOut() {
        hideWork?.cancel()
        hideWork = nil
        guard visible, let panel else { return }
        visible = false
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.25
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.visible else { return }
            panel.orderOut(nil)
            self.model.content = .hidden
        })
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: Self.panelSize),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: true)
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.becomesKeyOnlyIfNeeded = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        let host = NSHostingView(rootView: HUDView(model: model))
        host.frame = NSRect(origin: .zero, size: Self.panelSize)
        p.contentView = host
        panel = p
        return p
    }

    /// Top-centre of the screen with the mouse pointer, just under the menu bar.
    private func position(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let size = Self.panelSize
        panel.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 6,
                              width: size.width, height: size.height), display: false)
    }
}

// MARK: - SwiftUI

private struct HUDView: View {
    @ObservedObject var model: HUDModel

    var body: some View {
        VStack {
            if model.content != .hidden {
                capsule
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Capsule().fill(background))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                    .foregroundStyle(.white)
                    .transition(.opacity)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .padding(.top, 4)
        .animation(.easeInOut(duration: 0.15), value: model.content)
    }

    private var background: Color {
        if case .error = model.content { return Color(red: 0.62, green: 0.1, blue: 0.1).opacity(0.92) }
        return Color.black.opacity(0.8)
    }

    @ViewBuilder private var capsule: some View {
        switch model.content {
        case .hidden:
            EmptyView()
        case .recording(let elapsed, let warning):
            HStack(spacing: 10) {
                PulsingDot()
                Text(Self.clock(elapsed))
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                LevelBars(levels: model.levels)
                if let warning, !warning.isEmpty {
                    Text(warning)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.orange)
                        .lineLimit(1)
                }
            }
        case .transcribing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small).tint(.white)
                Text("转文字中…").font(.system(size: 14, weight: .medium))
            }
        case .result(let text, let pasted):
            HStack(spacing: 8) {
                Text(pasted ? "✓ 已粘贴" : "✓ 已复制")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.green)
                Text(Self.preview(text))
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        case .error(let message):
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(message).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.tail)
            }
        case .toast(let message, let symbol):
            HStack(spacing: 8) {
                Image(systemName: symbol)
                Text(message).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.tail)
            }
        }
    }

    static func clock(_ t: TimeInterval) -> String {
        let s = max(0, Int(t.isFinite ? t : 0))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }

    static func preview(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return flat.count > 40 ? String(flat.prefix(40)) + "…" : flat
    }
}

private struct PulsingDot: View {
    @State private var on = false
    var body: some View {
        Circle()
            .fill(Color.red)
            .frame(width: 10, height: 10)
            .opacity(on ? 1 : 0.35)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true)) { on = true }
            }
    }
}

private struct LevelBars: View {
    let levels: [Float]
    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(levels.indices, id: \.self) { i in
                Capsule()
                    .fill(Color.white.opacity(0.9))
                    .frame(width: 3, height: 3 + CGFloat(levels[i]) * 17)
            }
        }
        .frame(height: 20)
        .animation(.linear(duration: 0.1), value: levels)
    }
}
