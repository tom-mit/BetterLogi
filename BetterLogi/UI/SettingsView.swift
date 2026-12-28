import AppKit
import SwiftUI

struct SettingsView: View {
    @Bindable var model: AppModel

    @State private var showProcessSheet = false
    @State private var customProcessName = ""

    var body: some View {
        let _ = model.layoutRevision

        NavigationSplitView {
            ProfileSidebarView(model: model) {
                customProcessName = ""
                showProcessSheet = true
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 245, max: 290)
        } detail: {
            detailContent
        }
        .frame(minWidth: 780, minHeight: 580)
        .background(
            SettingsWindowAccessor { window in
                SettingsWindowCoordinator.registerSettingsWindow(window)
            }
        )
        .sheet(isPresented: $showProcessSheet) {
            customProcessSheet
        }
        .onChange(of: model.sidebarSelection) { _, _ in
            model.activeRecorderID = nil
        }
        .onAppear {
            model.refreshSystemStateAndEnsureEngine()
        }
    }

    // MARK: - Detailansicht

    private var detailContent: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    headerView
                    SettingsBannersView(model: model)

                    if let profile = model.selectedProfile {
                        appProfileControls(profile)
                    } else {
                        MouseDiagramView(
                            isRemappingEnabled: model.config.isEnabled,
                            backSummary: model.config.global.back.liveShortSummary,
                            forwardSummary: model.config.global.forward.liveShortSummary,
                            pressedButtons: model.livePressedButtons,
                            highlightedButton: model.highlightedButton,
                            onSelectButton: { model.highlightedButton = $0 }
                        )

                        if model.config.global.back == .passthrough && model.config.global.forward == .passthrough {
                            SafariFinderPresetBannerView(model: model)
                        }

                        RuleCardView(model: model, button: .forward)
                            .id("global-forward")
                        RuleCardView(model: model, button: .back)
                            .id("global-back")
                    }
                }
                .padding(22)
            }

            Divider()
            footerView
        }
    }

    private var headerView: some View {
        HStack(alignment: .center) {
            if let profile = model.selectedProfile {
                ProfileSidebarView.appIcon(for: profile.appPath)
                    .resizable()
                    .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 2) {
                    Text(profile.displayName)
                        .font(.title2.weight(.semibold))
                    Text("\(profile.matcher.kindLabel): \(profile.matcher.displayValue)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Toggle(
                    "Aktiv",
                    isOn: Binding(
                        get: { profile.isEnabled },
                        set: { model.setAppProfileEnabled($0, profileID: profile.id) }
                    )
                )
                .toggleStyle(.switch)
                .disabled(model.isConfigReadOnly)

                Button(role: .destructive) {
                    model.removeAppProfile(id: profile.id)
                } label: {
                    Image(systemName: "trash")
                }
                .help("Dieses App-Profil löschen")
                .disabled(model.isConfigReadOnly)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Globale Belegung")
                        .font(.title2.weight(.semibold))
                    Text("Gilt für alle Apps ohne eigenes Profil und für jede angeschlossene Maus.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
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
                .disabled(model.isConfigReadOnly)
            }
        }
    }

    @ViewBuilder
    private func appProfileControls(_ profile: AppProfile) -> some View {
        let resolvedBack = profile.back.resolve(global: model.config.global.back)
        let resolvedForward = profile.forward.resolve(global: model.config.global.forward)

        MouseDiagramView(
            isRemappingEnabled: model.config.isEnabled,
            backSummary: resolvedBack.liveShortSummary,
            forwardSummary: resolvedForward.liveShortSummary,
            pressedButtons: model.livePressedButtons,
            highlightedButton: model.highlightedButton,
            onSelectButton: { model.highlightedButton = $0 }
        )

        RuleCardView(model: model, button: .forward, profile: profile)
            .id("\(profile.id.uuidString)-forward")
        RuleCardView(model: model, button: .back, profile: profile)
            .id("\(profile.id.uuidString)-back")
    }

    private var footerView: some View {
        HStack(spacing: 16) {
            Toggle(
                "Bei Anmeldung starten",
                isOn: Binding(
                    get: { model.launchAtLogin },
                    set: { model.setLaunchAtLogin($0) }
                )
            )
            .toggleStyle(.checkbox)

            if let loginError = model.loginItemError {
                Text(loginError)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }

            Spacer()

            Label("\(100, format: .percent) lokal · Kein Netzwerk · Nur Maustasten 3 & 4", systemImage: "lock.shield")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var customProcessSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Profil nach Prozessname")
                .font(.headline)

            Text("Praktisch für Apps oder Hilfsprozesse ohne eindeutige macOS-Bundle-ID")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            TextField("Prozessname", text: $customProcessName)
                .textFieldStyle(.roundedBorder)

            HStack {
                Spacer()
                Button("Abbrechen") {
                    showProcessSheet = false
                }
                .keyboardShortcut(.cancelAction)

                Button("Hinzufügen") {
                    model.addCustomProcessProfile(name: customProcessName)
                    showProcessSheet = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(
                    model.isConfigReadOnly ||
                        customProcessName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    // MARK: - Hilfsfunktionen

    static func defaultAction(
        for kind: RuleActionKind,
        existing: ButtonAction,
        button: SideButton
    ) -> ButtonAction {
        switch kind {
        case .inherit, .passthrough:
            return .passthrough
        case .disabled:
            return .disabled
        case .keyCombo:
            if case .keyCombo = existing {
                return existing
            }
            let preset = KeyCodeFormatter.safariFinderBackForwardPresetKeyCodes()
            let defaultKeyCode = button == .back ? preset.back : preset.forward
            let modifiers: ModifierFlags = .command
            let combo = KeyCombo(
                keyCode: defaultKeyCode,
                modifiers: modifiers,
                displayLabel: KeyCodeFormatter.format(keyCode: defaultKeyCode, modifiers: modifiers)
            )
            return .keyCombo(combo, mode: .tap)
        }
    }
}

private struct SettingsWindowAccessor: NSViewRepresentable {
    let onAttach: (NSWindow) -> Void

    func makeNSView(context: Context) -> AccessorNSView {
        let view = AccessorNSView()
        view.onAttach = onAttach
        return view
    }

    func updateNSView(_ nsView: AccessorNSView, context: Context) {
        nsView.onAttach = onAttach
        nsView.notifyIfNeeded()
    }

    final class AccessorNSView: NSView {
        var onAttach: ((NSWindow) -> Void)?
        private weak var lastAttachedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            notifyIfNeeded()
        }

        func notifyIfNeeded() {
            guard let window, window !== lastAttachedWindow else { return }
            lastAttachedWindow = window
            let callback = onAttach
            DispatchQueue.main.async {
                callback?(window)
            }
        }
    }
}
