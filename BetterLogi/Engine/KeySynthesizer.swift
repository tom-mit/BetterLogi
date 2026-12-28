import CoreGraphics
import Dispatch
import Foundation
import os

/// Abstracted sink for keyboard edges (production: `KeySynthesizer`, tests: recording sink).
nonisolated protocol KeyEdgeSink: Sendable {
    func enqueue(_ edges: [KeyStrokeEdge])
    func flushSync(_ edges: [KeyStrokeEdge])
}

/// Abstracted event poster for deterministic unit tests without emitting real HID events.
nonisolated protocol KeyEventPosting: Sendable {
    func post(_ edge: KeyStrokeEdge)
}

/// Production poster that sends synthetic keyboard events to `.cghidEventTap`.
nonisolated final class LiveKeyEventPoster: KeyEventPosting, @unchecked Sendable {
    private static let logger = Logger(subsystem: "local.BetterLogi", category: "KeySynthesizer")
    private let source: CGEventSource? = CGEventSource(stateID: .hidSystemState)

    init() {}

    func post(_ edge: KeyStrokeEdge) {
        let activeSource = source ?? CGEventSource(stateID: .hidSystemState)
        guard let event = CGEvent(
            keyboardEventSource: activeSource,
            virtualKey: edge.keyCode,
            keyDown: edge.isDown
        ) else {
            Self.logger.warning("Failed to create CGEvent for virtualKey \(edge.keyCode, privacy: .public) (isDown: \(edge.isDown, privacy: .public))")
            return
        }
        event.flags = edge.flags
        // Defense-in-depth tag; synthesized keyboard edges do not enter the mouse-only session tap.
        event.setIntegerValueField(.eventSourceUserData, value: betterLogiEventTag)
        event.post(tap: .cghidEventTap)
    }
}

/// Asynchronous, strictly ordered FIFO keyboard synthesizer on a dedicated serial queue
/// so the `CGEventTap` callback never blocks on WindowServer back-pressure.
///
/// Posts explicit modifier edges (`KeyStrokeEdge`) to `.cghidEventTap` so Finder, Safari,
/// menu shortcuts, Spaces (e.g., `⌃←`/`⌃→`), and apps  receive them like physical keystrokes.
nonisolated final class KeySynthesizer: KeyEdgeSink, Sendable {
    private static let logger = Logger(subsystem: "local.BetterLogi", category: "KeySynthesizer")
    private static let queueKey = DispatchSpecificKey<UInt8>()
    private static let queueMarker: UInt8 = 1

    private let queue: DispatchQueue
    private let poster: any KeyEventPosting

    init(poster: any KeyEventPosting = LiveKeyEventPoster()) {
        let queue = DispatchQueue(
            label: "local.BetterLogi.key-synth",
            qos: .userInteractive
        )
        queue.setSpecific(key: Self.queueKey, value: Self.queueMarker)
        self.queue = queue
        self.poster = poster
    }

    func enqueue(_ edges: [KeyStrokeEdge]) {
        guard !edges.isEmpty else { return }
        let poster = self.poster
        queue.async {
            for edge in edges {
                poster.post(edge)
            }
        }
    }

    /// Synchronously drains queued work plus optional trailing edges.
    /// Guards against re-entrant calls from inside `poster.post(_:)` to prevent serial-queue deadlocks.
    func flushSync(_ edges: [KeyStrokeEdge]) {
        let poster = self.poster
        if DispatchQueue.getSpecific(key: Self.queueKey) == Self.queueMarker {
            Self.logger.fault("flushSync(_:) called re-entrantly on KeySynthesizer queue; executing inline to avoid deadlock")
            for edge in edges {
                poster.post(edge)
            }
            return
        }
        queue.sync {
            for edge in edges {
                poster.post(edge)
            }
        }
    }
}
