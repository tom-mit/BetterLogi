import SwiftUI

enum RuleActionKind: String, Hashable {
    case inherit
    case passthrough
    case keyCombo
    case disabled

    static func from(action: ButtonAction) -> RuleActionKind {
        switch action {
        case .passthrough: .passthrough
        case .disabled: .disabled
        case .keyCombo: .keyCombo
        }
    }

    static func from(rule: AppRuleAction) -> RuleActionKind {
        switch rule {
        case .inheritGlobal: .inherit
        case let .override(action): from(action: action)
        }
    }
}

struct RuleCardView: View {
    @Bindable var model: AppModel
    let button: SideButton
    let profile: AppProfile?

    @State private var recorderID = UUID()

    init(model: AppModel, button: SideButton, profile: AppProfile? = nil) {
        self.model = model
        self.button = button
        self.profile = profile
    }

    var body: some View {
        let _ = model.layoutRevision
        let isHighlighted = model.highlightedButton == button

        VStack(alignment: .leading, spacing: 12) {
            if let profile {
                appProfileContent(profile)
            } else {
                globalContent
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isHighlighted ? Color.accentColor.opacity(0.06) : Color.primary.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isHighlighted ? Color.accentColor.opacity(0.45) : Color.secondary.opacity(0.18),
                    lineWidth: 1
                )
        )
    }

    @ViewBuilder
    private var globalContent: some View {
        let current = model.config.global.action(for: button)

        HStack {
            Label("\(button.displayName)-Taste", systemImage: button.systemImage)
                .font(.headline)
            Text(button.shortBadge)
                .font(.caption.monospaced())
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(.quaternary))
                .foregroundStyle(.secondary)
            Spacer()
            actionModePicker(
                selection: RuleActionKind.from(action: current),
                includeInherit: false,
                onChange: { kind in
                    model.updateGlobalBinding(
                        SettingsView.defaultAction(for: kind, existing: current, button: button),
                        for: button
                    )
                }
            )
        }

        if case let .keyCombo(combo, mode) = current {
            keyComboEditor(
                combo: combo,
                mode: mode,
                onComboChange: { newCombo in
                    model.updateGlobalBinding(.keyCombo(newCombo, mode: mode), for: button)
                },
                onModeChange: { newMode in
                    model.updateGlobalBinding(.keyCombo(combo, mode: newMode), for: button)
                }
            )
        } else {
            actionHintText(for: current)
        }
    }

    @ViewBuilder
    private func appProfileContent(_ profile: AppProfile) -> some View {
        let rule = profile.rule(for: button)
        let globalAction = model.config.global.action(for: button)

        HStack {
            Label("\(button.displayName)-Taste", systemImage: button.systemImage)
                .font(.headline)
            Text(button.shortBadge)
                .font(.caption.monospaced())
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(.quaternary))
                .foregroundStyle(.secondary)
            Spacer()
            actionModePicker(
                selection: RuleActionKind.from(rule: rule),
                includeInherit: true,
                onChange: { kind in
                    switch kind {
                    case .inherit:
                        model.updateAppRule(.inheritGlobal, for: button, profileID: profile.id)
                    default:
                        let existing: ButtonAction = if case let .override(a) = rule { a } else { globalAction }
                        let next = SettingsView.defaultAction(for: kind, existing: existing, button: button)
                        model.updateAppRule(.override(next), for: button, profileID: profile.id)
                    }
                }
            )
        }

        switch rule {
        case .inheritGlobal:
            let summary = globalAction.liveSummary
            Text("Übernimmt global: \(summary)")
                .font(.caption)
                .foregroundStyle(.secondary)

        case let .override(action):
            if case let .keyCombo(combo, mode) = action {
                keyComboEditor(
                    combo: combo,
                    mode: mode,
                    onComboChange: { newCombo in
                        model.updateAppRule(
                            .override(.keyCombo(newCombo, mode: mode)),
                            for: button,
                            profileID: profile.id
                        )
                    },
                    onModeChange: { newMode in
                        model.updateAppRule(
                            .override(.keyCombo(combo, mode: newMode)),
                            for: button,
                            profileID: profile.id
                        )
                    }
                )
            } else {
                actionHintText(for: action)
            }
        }
    }

    private func actionModePicker(
        selection: RuleActionKind,
        includeInherit: Bool,
        onChange: @escaping @MainActor @Sendable (RuleActionKind) -> Void
    ) -> some View {
        Picker(
            "Aktion",
            selection: Binding(
                get: { selection },
                set: onChange
            )
        ) {
            if includeInherit {
                Text("Global übernehmen").tag(RuleActionKind.inherit)
                Divider()
            }
            Text("Standard (Maus)").tag(RuleActionKind.passthrough)
            Text("Tastenkombination").tag(RuleActionKind.keyCombo)
            Text("Deaktiviert").tag(RuleActionKind.disabled)
        }
        .labelsHidden()
        .frame(width: 175)
        .disabled(model.isConfigReadOnly)
    }

    private func keyComboEditor(
        combo: KeyCombo,
        mode: TriggerMode,
        onComboChange: @escaping (KeyCombo) -> Void,
        onModeChange: @escaping @MainActor @Sendable (TriggerMode) -> Void
    ) -> some View {
        let preset = KeyCodeFormatter.safariFinderBackForwardPresetKeyCodes()
        let backLabel = KeyCodeFormatter.format(keyCode: preset.back, modifiers: .command)
        let forwardLabel = KeyCodeFormatter.format(keyCode: preset.forward, modifiers: .command)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Text("Tastenkombination:")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: 130, alignment: .leading)

                ShortcutRecorderView(
                    combo: combo,
                    recorderID: recorderID,
                    activeRecorderID: $model.activeRecorderID,
                    layoutRevision: model.layoutRevision,
                    isDisabled: model.isConfigReadOnly,
                    onRecord: onComboChange
                )

                Spacer()
            }

            HStack(spacing: 14) {
                Text("Auslöse-Modus:")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(width: 130, alignment: .leading)

                Picker(
                    "Auslöse-Modus",
                    selection: Binding(
                        get: { mode },
                        set: onModeChange
                    )
                ) {
                    ForEach(TriggerMode.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 240)
                .disabled(model.isConfigReadOnly)

                Spacer()
            }

            if mode == .hold {
                Text("Gedrückt halten: 1:1 Down/Up")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Tippen: Sendet einmalig Key Down + Up – ideal für Shortcuts wie \(backLabel) / \(forwardLabel) oder ⌘C.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func actionHintText(for action: ButtonAction) -> some View {
        switch action {
        case .passthrough:
            let preset = KeyCodeFormatter.safariFinderBackForwardPresetKeyCodes()
            let backLabel = KeyCodeFormatter.format(keyCode: preset.back, modifiers: .command)
            let forwardLabel = KeyCodeFormatter.format(keyCode: preset.forward, modifiers: .command)
            Text("Das originale Maus-Event (Button 4/5) wird unverändert durchgereicht. Hinweis: Chrome & Firefox reagieren nativ darauf – für Finder & Safari wähle „Tastenkombination“ (z. B. \(backLabel) / \(forwardLabel)).")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .disabled:
            Text("Die Taste wird stummgeschaltet und löst keine Aktion aus.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .keyCombo:
            EmptyView()
        }
    }
}
