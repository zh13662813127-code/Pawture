import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Safe, opt-in macOS mischief engine for "捣乱模式":
/// - Playful paw-swat that nudges the system cursor slightly on pounce impact.
/// - Harmless "cat walking on keyboard" lowercase key burst (never presses Enter, Backspace, or Cmd/Ctrl).
@MainActor
final class DesktopMischiefController {
    static let shared = DesktopMischiefController()

    private var lastSwatAt: TimeInterval = 0
    private var lastTypeAt: TimeInterval = 0

    var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    func requestAccessibilityPrompt() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// Gently swats the macOS cursor aside over ~0.10s in the direction of the cat's paw swipe.
    func swatCursor(directionX: CGFloat) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastSwatAt >= 8.0 else { return false }
        guard NSEvent.pressedMouseButtons == 0 else { return false }
        lastSwatAt = now

        guard let event = CGEvent(source: nil) else { return false }
        let start = event.location
        let dx: CGFloat = (directionX >= 0 ? 1 : -1) * CGFloat.random(in: 58...105)
        let dy: CGFloat = CGFloat.random(in: -38...32)

        Task { @MainActor in
            let steps = 6
            for i in 1...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let ease = 1 - (1 - t) * (1 - t)
                let next = CGPoint(x: start.x + dx * ease, y: start.y + dy * ease)
                CGWarpMouseCursorPosition(next)
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
        return true
    }

    /// Types a short, completely harmless lowercase cat-paw burst (never Enter, Delete, or modifiers).
    /// Returns the typed string if sent, or nil if Accessibility permission is not granted or on cooldown.
    func typeCatPawBurst(ignoreCooldown: Bool = false) -> String? {
        let now = ProcessInfo.processInfo.systemUptime
        guard ignoreCooldown || now - lastTypeAt >= 24.0 else { return nil }
        guard isAccessibilityTrusted else { return nil }
        lastTypeAt = now

        // Virtual keycodes for harmless US-layout lowercase letters only (never Return/Delete/Cmd).
        let bursts: [(text: String, codes: [CGKeyCode])] = [
            ("asdf", [0, 1, 2, 3]),
            ("jjjk", [38, 38, 38, 40]),
            ("qwew", [12, 13, 14, 13]),
            ("lkjh", [37, 40, 38, 4]),
            ("miao", [46, 34, 0, 31]),
            ("zxcv", [6, 7, 8, 9])
        ]
        guard let pick = bursts.randomElement() else { return nil }

        Task { @MainActor in
            let source = CGEventSource(stateID: .hidSystemState)
            for code in pick.codes {
                guard let down = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true),
                      let up = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false) else { continue }
                down.flags = []
                up.flags = []
                down.post(tap: .cghidEventTap)
                try? await Task.sleep(for: .milliseconds(25))
                up.post(tap: .cghidEventTap)
                try? await Task.sleep(for: .milliseconds(55))
            }
        }
        return pick.text
    }
}
