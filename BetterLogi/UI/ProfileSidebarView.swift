import AppKit
import SwiftUI

struct ProfileSidebarView: View {
    @Bindable var model: AppModel
    let onShowProcessSheet: () -> Void

    var body: some View {
        List(selection: $model.sidebarSelection) {
            Section("Standard") {
                Label {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Global")
                            .fontWeight(.medium)
                        Text("Alle übrigen Apps")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "globe")
                        .foregroundStyle(Color.accentColor)
                }
                .tag(SidebarSelection.global)
            }

            Section("App-Profile") {
                if model.config.appProfiles.isEmpty {
                    Text("Noch keine eigenen App-Profile angelegt.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                } else {
                    ForEach(model.config.appProfiles) { profile in
                        profileRow(profile)
                            .tag(SidebarSelection.appProfile(profile.id))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Divider()
                HStack {
                    Menu {
                        Button {
                            model.pickAndAddAppProfile()
                        } label: {
                            Label("App auswählen…", systemImage: "plus.app")
                        }

                        if !model.recentApps.isEmpty {
                            Menu("Kürzlich aktive Apps") {
                                ForEach(model.recentApps) { app in
                                    Button(app.localizedName) {
                                        model.addAppProfile(from: app)
                                    }
                                }
                            }
                        }

                        Divider()

                        Button {
                            onShowProcessSheet()
                        } label: {
                            Label("Nach Prozessname…", systemImage: "terminal")
                        }
                    } label: {
                        Label("App-Profil hinzufügen", systemImage: "plus")
                            .font(.callout)
                    }
                    .menuStyle(.borderlessButton)
                    .disabled(model.isConfigReadOnly)

                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .background(.bar)
        }
    }

    private func profileRow(_ profile: AppProfile) -> some View {
        let isCurrentlyActive = model.activeMatchedProfile?.id == profile.id

        return HStack(spacing: 8) {
            Self.appIcon(for: profile.appPath)
                .resizable()
                .frame(width: 20, height: 20)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(profile.displayName)
                        .fontWeight(.medium)
                        .foregroundStyle(profile.isEnabled ? .primary : .secondary)
                        .lineLimit(1)
                    if isCurrentlyActive {
                        Circle()
                            .fill(.green)
                            .frame(width: 6, height: 6)
                            .help("Dieses Profil ist für die aktive App wirksam")
                    }
                }
                Text("\(profile.matcher.kindLabel): \(profile.matcher.displayValue)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 0)
        }
        .contextMenu {
            Toggle(
                "Profil aktiv",
                isOn: Binding(
                    get: { profile.isEnabled },
                    set: { model.setAppProfileEnabled($0, profileID: profile.id) }
                )
            )
            .disabled(model.isConfigReadOnly)

            Divider()

            Button(role: .destructive) {
                model.removeAppProfile(id: profile.id)
            } label: {
                Label("Profil löschen", systemImage: "trash")
            }
            .disabled(model.isConfigReadOnly)
        }
    }

    static func appIcon(for path: String?) -> Image {
        if let path, FileManager.default.fileExists(atPath: path) {
            return Image(nsImage: NSWorkspace.shared.icon(forFile: path))
        }
        return Image(systemName: "app.dashed")
    }
}
