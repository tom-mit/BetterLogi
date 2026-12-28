import SwiftUI

struct SettingsBannersView: View {
    @Bindable var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !model.accessibilityGranted {
                warningBanner(
                    icon: "hand.raised.fill",
                    tint: .orange,
                    title: "Berechtigung „Bedienungshilfen“ erforderlich",
                    message: "BetterLogi benötigt ausschließlich Bedienungshilfen (kein Input Monitoring), um Seitentasten abzufangen und Tastatur-Keys zu senden.",
                    primaryTitle: "Einstellungen öffnen",
                    primaryAction: { model.requestAccessibilityPermission() },
                    secondaryTitle: "Erneut prüfen",
                    secondaryAction: { model.refreshSystemStateAndEnsureEngine() }
                )
            } else if model.config.isEnabled {
                switch model.tapStatus {
                case .rearmBudgetExceeded:
                    warningBanner(
                        icon: "exclamationmark.triangle.fill",
                        tint: .red,
                        title: "Event-Tap wurde pausiert",
                        message: "macOS hat den Event-Tap wiederholt deaktiviert. Starte den Tap neu, um fortzufahren.",
                        primaryTitle: "Neu starten",
                        primaryAction: { model.restartTap() }
                    )
                case let .failed(reason):
                    warningBanner(
                        icon: "exclamationmark.triangle.fill",
                        tint: .red,
                        title: "Event-Tap konnte nicht gestartet werden",
                        message: "Ursache: \(reason). Starte den Tap neu oder prüfe die Bedienungshilfen-Berechtigung.",
                        primaryTitle: "Neu starten",
                        primaryAction: { model.restartTap() }
                    )
                case .stopped, .running, .permissionDenied:
                    EmptyView()
                }
            }

            switch model.configProtection {
            case .writable:
                EmptyView()
            case let .corruptedUnconfirmed(message, backupURL):
                if let backupURL {
                    let filename = backupURL.lastPathComponent
                    warningBanner(
                        icon: "doc.badge.gearshape.fill",
                        tint: .red,
                        title: "Beschädigte Konfigurationsdatei erkannt",
                        message: "Datei wurde als „\(filename)“ gesichert (\(message)). Änderungen sind gesperrt, bis du auf Standardwerte zurücksetzt.",
                        primaryTitle: "Zurücksetzen",
                        primaryAction: { model.resetCorruptedConfigToDefaults() }
                    )
                } else {
                    warningBanner(
                        icon: "doc.badge.gearshape.fill",
                        tint: .red,
                        title: "Beschädigte Konfigurationsdatei erkannt",
                        message: "Konfigurationsdatei konnte nicht geladen werden (\(message)). Änderungen sind gesperrt, bis du auf Standardwerte zurücksetzt.",
                        primaryTitle: "Zurücksetzen",
                        primaryAction: { model.resetCorruptedConfigToDefaults() }
                    )
                }
            case let .unsupportedSchema(found, supported):
                warningBanner(
                    icon: "lock.doc.fill",
                    tint: .orange,
                    title: "Neuere Konfigurationsversion erkannt (Schreibschutz)",
                    message: "Die gespeicherte Konfiguration verwendet Schema-Version \(found) (unterstützt wird Version \(supported)). Um Datenverlust zu vermeiden, ist das Bearbeiten aktuell gesperrt.",
                    primaryTitle: "Neu laden",
                    primaryAction: { model.reloadConfigFromDisk() }
                )
            }

            if let conflict = model.conflictingSoftware {
                warningBanner(
                    icon: "info.circle.fill",
                    tint: .blue,
                    title: "Mögliche Doppelbelegung erkannt: \(conflict)",
                    message: "\(conflict) läuft im Hintergrund und könnte die Seitentasten parallel abfangen. Beende oder deaktiviere die Seiten-Tasten-Belegung dort bei Konflikten."
                )
            }

            if let saveError = model.lastSaveError {
                warningBanner(
                    icon: "externaldrive.badge.xmark",
                    tint: .red,
                    title: "Konfiguration konnte nicht gespeichert werden",
                    message: "Speicherfehler: \(saveError)"
                )
            }
        }
    }

    private func warningBanner(
        icon: String,
        tint: Color,
        title: LocalizedStringKey,
        message: LocalizedStringKey,
        primaryTitle: LocalizedStringKey? = nil,
        primaryAction: (() -> Void)? = nil,
        secondaryTitle: LocalizedStringKey? = nil,
        secondaryAction: (() -> Void)? = nil
    ) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(tint)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.callout.weight(.semibold))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if primaryTitle != nil || secondaryTitle != nil {
                    HStack(spacing: 8) {
                        if let primaryTitle, let primaryAction {
                            Button(primaryTitle, action: primaryAction)
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                        }
                        if let secondaryTitle, let secondaryAction {
                            Button(secondaryTitle, action: secondaryAction)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                    .padding(.top, 4)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(tint.opacity(0.11))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(tint.opacity(0.35), lineWidth: 1)
        )
    }
}

struct SafariFinderPresetBannerView: View {
    @Bindable var model: AppModel

    var body: some View {
        let _ = model.layoutRevision
        let preset = KeyCodeFormatter.safariFinderBackForwardPresetKeyCodes()
        let backLabel = KeyCodeFormatter.format(keyCode: preset.back, modifiers: .command)
        let forwardLabel = KeyCodeFormatter.format(keyCode: preset.forward, modifiers: .command)

        HStack(spacing: 12) {
            Image(systemName: "sparkles")
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text("Schnell-Vorlage für Safari & Finder")
                    .font(.callout.weight(.semibold))
                Text("Safari & Finder ignorieren Standard-Maustasten 4/5. Mit \(backLabel) / \(forwardLabel) funktionieren Zurück & Vorwärts auf deinem aktuellen Tastaturlayout systemweit.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button("Vorlage anwenden") {
                let currentPreset = KeyCodeFormatter.safariFinderBackForwardPresetKeyCodes()
                let mods: ModifierFlags = .command
                model.updateGlobalBinding(
                    .keyCombo(
                        KeyCombo(
                            keyCode: currentPreset.back,
                            modifiers: mods,
                            displayLabel: KeyCodeFormatter.format(keyCode: currentPreset.back, modifiers: mods)
                        ),
                        mode: .tap
                    ),
                    for: .back
                )
                model.updateGlobalBinding(
                    .keyCombo(
                        KeyCombo(
                            keyCode: currentPreset.forward,
                            modifiers: mods,
                            displayLabel: KeyCodeFormatter.format(keyCode: currentPreset.forward, modifiers: mods)
                        ),
                        mode: .tap
                    ),
                    for: .forward
                )
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(model.isConfigReadOnly)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.accentColor.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 1)
        )
    }
}
