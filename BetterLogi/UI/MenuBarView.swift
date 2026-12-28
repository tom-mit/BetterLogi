import AppKit
import SwiftUI

struct MenuBarView: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let _ = model.layoutRevision

        VStack(alignment: .leading, spacing: 12) {
            // Header and status
            HStack(spacing: 10) {
                Image(systemName: model.isEffectivelyRunning ? "computermouse.fill" : "computermouse")
                    .font(.title2)
                    .foregroundStyle(statusColor)

                VStack(alignment: .leading, spacing: 2) {
                    Text("BetterLogi")
                        .font(.headline)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(statusColor)
                            .frame(width: 7, height: 7)
                        Text(model.statusSummaryText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Toggle(
                    "Remapping aktiv",
                    isOn: Binding(
                        get: { model.config.isEnabled },
                        set: { model.setEnabled($0) }
                    )
                )
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(!model.accessibilityGranted || model.isConfigReadOnly)
            }

            Divider()

            // Active profile and effective mappings
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Profil:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(model.activeProfileDisplayName)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }

                mappingLine(for: .back)
                mappingLine(for: .forward)
            }

            if !model.accessibilityGranted {
                Button {
                    model.requestAccessibilityPermission()
                } label: {
                    Label("Bedienungshilfen freigeben…", systemImage: "hand.raised.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            } else if shouldShowRestartButton {
                Button {
                    model.restartTap()
                } label: {
                    Label("Neu starten", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .controlSize(.small)
            }

            if model.isConfigReadOnly {
                HStack(spacing: 6) {
                    Image(systemName: "lock.doc.fill")
                        .foregroundStyle(.orange)
                    Text("Konfiguration schreibgeschützt – Einstellungen prüfen")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if let conflict = model.conflictingSoftware {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(.blue)
                    Text("\(conflict) läuft parallel")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            HStack {
                Button("Einstellungen…") {
                    SettingsWindowCoordinator.openSettingsWindow(using: openWindow)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Spacer()

                Button("Beenden") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(width: 265)
    }

    private var shouldShowRestartButton: Bool {
        guard model.accessibilityGranted && model.config.isEnabled else {
            return false
        }
        switch model.tapStatus {
        case .rearmBudgetExceeded, .failed:
            return true
        case .stopped, .running, .permissionDenied:
            return false
        }
    }

    private func mappingLine(for button: SideButton) -> some View {
        HStack {
            Text("\(button.displayName):")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(model.effectiveAction(for: button).liveSummary)
                .font(.caption.monospaced())
                .lineLimit(1)
        }
    }

    private var statusColor: Color {
        if !model.accessibilityGranted {
            return .orange
        }
        if !model.config.isEnabled {
            return .secondary
        }
        return model.tapStatus == .running ? .green : .red
    }
}
