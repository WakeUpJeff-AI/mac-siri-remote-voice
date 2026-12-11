//
//  TextOutput.swift — puts a transcript on the clipboard and, when allowed, pastes it (⌘V) into
//  the frontmost app, optionally followed by Return. Pasting needs Accessibility.
//
import AppKit
import ApplicationServices

enum TextOutput {
    /// Returns true if ⌘V was posted.
    static func deliver(_ text: String, autoPaste: Bool, pressEnter: Bool) -> Bool {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        guard autoPaste, AXIsProcessTrusted() else { return false }
        postKey(9, flags: .maskCommand)                 // ⌘V
        if pressEnter {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { postKey(36, flags: []) }  // Return
        }
        return true
    }

    private static func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: keyDown)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }
}
