import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI

/// Focus-scoped shortcut recorder.
///
/// Security: installs `NSEvent.addLocalMonitorForEvents(matching: .keyDown)`
/// **strictly bound to the resolved hosting `NSWindow`** and **only while recording**.
/// Removed immediately on key capture, bare `Esc`, focus loss, app deactivation,
/// switching to another recorder, disabling, or `onDisappear`.
struct ShortcutRecorderView: View {
    let combo: KeyCombo
    let recorderID: UUID
    @Binding var activeRecorderID: UUID?
    let layoutRevision: UInt
    var isDisabled: Bool = false
    let onRecord: (KeyCombo) -> Void

    @State private var hostingWindow: NSWindow?
    @State private var controller = RecorderController()

    private var isRecording: Bool {
        controller.isRecording && activeRecorderID == recorderID
    }

    var body: some View {
        let _ = layoutRevision
        let formattedCombo = KeyCodeFormatter.format(combo: combo)

        VStack(alignment: .leading, spacing: 5) {
            Button {
                if isRecording {
                    controller.stopRecording(clearSelection: true)
                } else {
                    startRecording()
                }
            } label: {
                HStack(spacing: 6) {
                    if isRecording {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 7, height: 7)
                        Text("Taste drücken… (Esc = Abbruch)")
                            .font(.callout)
                    } else {
                        Image(systemName: "keyboard")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(formattedCombo)
                            .font(.callout.weight(.semibold).monospaced())
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(minWidth: 165)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isRecording ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            isRecording ? Color.accentColor : Color.secondary.opacity(0.35),
                            lineWidth: isRecording ? 1.5 : 1
                        )
                )
            }
            .buttonStyle(.plain)
            .disabled(isDisabled)
            .background(
                WindowResolver { resolvedWindow in
                    if hostingWindow !== resolvedWindow {
                        hostingWindow = resolvedWindow
                        if controller.isRecording {
                            controller.stopRecording(clearSelection: true)
                        }
                    }
                }
            )

            if let warning = criticalShortcutWarning(for: combo, formatted: formattedCombo) {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    Text(warning)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onChange(of: activeRecorderID) { _, newValue in
            if newValue != recorderID && controller.isRecording {
                controller.stopRecording(clearSelection: false)
            }
        }
        .onChange(of: isDisabled) { _, disabled in
            if disabled && controller.isRecording {
                controller.stopRecording(clearSelection: true)
            }
        }
        .onDisappear {
            controller.stopRecording(clearSelection: true)
        }
    }

    private func startRecording() {
        guard !isDisabled, let window = hostingWindow else { return }
        activeRecorderID = recorderID
        controller.startRecording(
            hostingWindow: window,
            onRecorded: { recorded in
                if activeRecorderID == recorderID {
                    activeRecorderID = nil
                }
                onRecord(recorded)
            },
            onCancelled: { clearSelection in
                if clearSelection, activeRecorderID == recorderID {
                    activeRecorderID = nil
                }
            }
        )
    }

    private func criticalShortcutWarning(for combo: KeyCombo, formatted: String) -> String? {
        let keyLabel = KeyCodeFormatter.keyLabel(for: combo.keyCode)
        if keyLabel.caseInsensitiveCompare("Q") == .orderedSame && combo.modifiers == .command {
            return String(localized: "Hinweis: \(formatted) beendet die aktive App sofort.")
        }
        if Int(combo.keyCode) == kVK_Escape && combo.modifiers == [.command, .option] {
            return String(localized: "Hinweis: \(formatted) öffnet „Programme sofort beenden“.")
        }
        if keyLabel.caseInsensitiveCompare("Q") == .orderedSame && combo.modifiers == [.command, .control] {
            return String(localized: "Hinweis: \(formatted) sperrt den Bildschirm sofort.")
        }
        return nil
    }
}

@MainActor
@Observable
private final class RecorderController {
    var isRecording = false

    private var keyMonitor: Any?
    private var windowResignObserver: NSObjectProtocol?
    private var appResignObserver: NSObjectProtocol?
    private var onCancelled: (@MainActor (Bool) -> Void)?

    func startRecording(
        hostingWindow: NSWindow,
        onRecorded: @escaping @MainActor (KeyCombo) -> Void,
        onCancelled: @escaping @MainActor (Bool) -> Void
    ) {
        stopRecording(clearSelection: false)
        self.onCancelled = onCancelled
        isRecording = true

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak hostingWindow] event in
            guard let self, let hostingWindow, event.window === hostingWindow else {
                return event
            }

            let modifiers = ModifierFlags(nsFlags: event.modifierFlags)
            let keyCode = event.keyCode

            // Bare Escape cancels recording without changing the binding.
            if Int(keyCode) == kVK_Escape && modifiers.isEmpty {
                self.stopRecording(clearSelection: true)
                return nil
            }

            let label = KeyCodeFormatter.format(keyCode: keyCode, modifiers: modifiers)
            let recorded = KeyCombo(
                keyCode: keyCode,
                modifiers: modifiers,
                displayLabel: label
            )
            self.stopRecording(clearSelection: false)
            onRecorded(recorded)
            return nil
        }

        windowResignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: hostingWindow,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stopRecording(clearSelection: true)
            }
        }

        appResignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.stopRecording(clearSelection: true)
            }
        }
    }

    func stopRecording(clearSelection: Bool) {
        let wasRecording = isRecording
        isRecording = false

        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let windowResignObserver {
            NotificationCenter.default.removeObserver(windowResignObserver)
            self.windowResignObserver = nil
        }
        if let appResignObserver {
            NotificationCenter.default.removeObserver(appResignObserver)
            self.appResignObserver = nil
        }

        let cancelCallback = onCancelled
        onCancelled = nil
        if wasRecording {
            cancelCallback?(clearSelection)
        }
    }
}

private struct WindowResolver: NSViewRepresentable {
    let onResolve: (NSWindow?) -> Void

    func makeNSView(context: Context) -> ResolverNSView {
        let view = ResolverNSView()
        view.onResolve = onResolve
        return view
    }

    func updateNSView(_ nsView: ResolverNSView, context: Context) {
        nsView.onResolve = onResolve
        let currentWindow = nsView.window
        DispatchQueue.main.async {
            onResolve(currentWindow)
        }
    }

    final class ResolverNSView: NSView {
        var onResolve: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let currentWindow = window
            let callback = onResolve
            DispatchQueue.main.async {
                callback?(currentWindow)
            }
        }
    }
}
