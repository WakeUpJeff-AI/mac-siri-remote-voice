//
//  AppState.swift — the single source of truth the UI observes.
//
import AppKit
import Combine

struct TranscriptEntry: Codable, Hashable, Identifiable {
    var id = UUID()
    var date: Date
    var text: String
    var seconds: Double
}

enum HelperStatus: Equatable {
    case notInstalled          // no socket
    case connecting
    case idle                  // connected, helper not capturing yet
    case capturing
    case error(String)
}

final class AppState: ObservableObject {
    static let shared = AppState()

    // Settings (persisted by SettingsStore on every change).
    @Published var settings: AppSettings

    // Live status.
    @Published var activeMode: ModeID = .general          // effective app mode (auto or manual)
    @Published var manualMode: ModeID?                     // nil = follow frontmost app
    @Published var mouseMode = false
    @Published var remoteConnected = false
    /// The remote's battery (BLE Battery Service), nil when unknown.
    @Published var remoteBattery: RemoteBattery?
    @Published var helperStatus: HelperStatus = .notInstalled
    @Published var voiceState: VoiceState = .idle
    @Published var captureEnabled = true
    @Published var history: [TranscriptEntry] = []
    @Published var frontmostBundleID: String?

    // Wired by AppDelegate at launch.
    weak var hud: HUDPresenting?
    weak var wheel: AppWheelPresenting?
    weak var voice: VoiceControlling?
    weak var input: InputSystem?
    var openSettings: () -> Void = {}

    private var cancellables: Set<AnyCancellable> = []

    private init() {
        settings = SettingsStore.load()
        history = HistoryStore.load()
        $settings
            .dropFirst()
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { s in
                SettingsStore.save(s)
                AppState.shared.input?.settingsDidChange()
            }
            .store(in: &cancellables)
    }

    /// Resolver for the current moment (used by Input).
    var resolver: BindingResolver {
        BindingResolver(settings: settings, mode: activeMode, mouseOverlay: mouseMode)
    }

    var lastTranscript: String? { history.first?.text }

    func addTranscript(_ text: String, seconds: Double) {
        guard settings.historyEnabled else { return }
        history.insert(TranscriptEntry(date: Date(), text: text, seconds: seconds), at: 0)
        if history.count > 100 { history.removeLast(history.count - 100) }
        HistoryStore.save(history)
    }

    func clearHistory() {
        history = []
        HistoryStore.save(history)
    }

    func deleteTranscript(_ id: UUID) {
        history.removeAll { $0.id == id }
        HistoryStore.save(history)
    }

    /// Recompute the effective mode after a frontmost-app change or manual override.
    func updateActiveMode() {
        let auto = settings.autoMode(forBundleID: frontmostBundleID)
        let next = manualMode ?? auto
        if next != activeMode { activeMode = next }
    }

    /// cycleMode action: 自动 → 通用 → Claude → 浏览器 → ChatGPT → 自动.
    func cycleManualMode() {
        let order: [ModeID?] = [nil, .general, .claude, .chrome, .chatgpt]
        let i = order.firstIndex(where: { $0 == manualMode }) ?? 0
        manualMode = order[(i + 1) % order.count]
        updateActiveMode()      // shown in the menu bar, not as a popup
    }

    func setMouseMode(_ on: Bool) {
        guard on != mouseMode else { return }
        mouseMode = on          // shown in the menu bar, not as a popup
    }
}
