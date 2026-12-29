import SwiftUI

struct SettingsView: View {
    @Environment(SessionStore.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var server = AppConfig.apiBase.absoluteString
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var deleteError: String?
    @AppStorage(AppTime.key) private var timeZone = ""
    @AppStorage(PostReminders.enabledKey) private var reminders = true
    @AppStorage(AccountScope.onlyMineKey) private var onlyMine = true
    @AppStorage(AccountScope.availableKey) private var onlyMineAvailable = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Account") {
                    LabeledContent("Signed in as", value: session.email ?? "—")
                    Button(session.isDemo ? "Leave the demo" : "Sign out", role: .destructive) {
                        Task {
                            await session.signOut()
                            dismiss()
                        }
                    }
                }
                Section {
                    NavigationLink {
                        TimeZonePicker(selection: $timeZone)
                    } label: {
                        LabeledContent("Time zone", value: timeZone.isEmpty ? "This iPhone's" : AppTime.label(AppTime.zone(for: timeZone)))
                    }
                } footer: {
                    Text("Days and post times show in this time zone. Pick the one your posts are planned for, like New York, if it isn't where you are.")
                }
                if !session.isDemo && onlyMineAvailable {
                    Section {
                        Toggle("Only my accounts", isOn: $onlyMine)
                    } footer: {
                        Text(onlyMine
                             ? "You see the reels for the accounts you connected. Turn this off to see every post on the team."
                             : "You see every post on the team. Turn this on to see only the accounts you connected.")
                    }
                }
                if !session.isDemo {
                    Section {
                        Toggle("Remind me to post", isOn: $reminders)
                    } footer: {
                        Text("A notification when it's time to post a reel you planned to post by hand. Turn notifications on for Slashloop in iOS Settings if they don't show.")
                    }
                    .onChange(of: reminders) { _, on in
                        if !on { Task { await PostReminders.shared.clear() } }
                    }
                }
                if !session.isDemo {
                    Section {
                        Button(role: .destructive) {
                            confirmDelete = true
                        } label: {
                            HStack {
                                Text("Delete account")
                                Spacer()
                                if deleting { ProgressView() }
                            }
                        }
                        .disabled(deleting)
                    } footer: {
                        Text("Deletes your slashloop account and all its data, including scheduled posts and connected accounts. We finish within 30 days and email you when it's done.")
                    }
                }
                Section {
                    TextField("Server", text: $server)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Use default server") { server = AppConfig.defaultAPIBase }
                } header: {
                    Text("Server")
                } footer: {
                    Text("Only change this to test against another slashloop deployment.")
                }
                Section("About") {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                }
            }
            .confirmationDialog("Delete your slashloop account?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete account", role: .destructive) {
                    Task {
                        deleting = true
                        defer { deleting = false }
                        do {
                            try await session.deleteAccount()
                            dismiss()
                        } catch {
                            deleteError = error.localizedDescription
                        }
                    }
                }
            } message: {
                Text("This deletes your account, workspaces, scheduled posts, uploaded media and connected social accounts on slashloop, not just this app. It can't be undone.")
            }
            .alert("Couldn't delete your account", isPresented: Binding(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text((deleteError ?? "") + " You can also email support@slashloop.dev.")
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if let url = URL(string: server.trimmingCharacters(in: .whitespaces)), url.scheme == "https" || url.scheme == "http" {
                            AppConfig.apiBase = url
                        }
                        dismiss()
                    }
                }
            }
        }
    }
}

/// The time zone list: this iPhone's, the US ones, then every zone (searchable).
struct TimeZonePicker: View {
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        List {
            if search.isEmpty {
                Section {
                    row("", title: "This iPhone's time zone", detail: AppTime.label(.current))
                }
                Section("United States") {
                    ForEach(AppTime.suggested, id: \.self) { id in
                        row(id, title: AppTime.label(AppTime.zone(for: id)), detail: id)
                    }
                }
            }
            Section(search.isEmpty ? "All time zones" : "Results") {
                ForEach(matches, id: \.self) { id in
                    row(id, title: AppTime.label(AppTime.zone(for: id)), detail: id)
                }
            }
        }
        .searchable(text: $search, prompt: "City or region")
        .navigationTitle("Time zone")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var matches: [String] {
        let all = TimeZone.knownTimeZoneIdentifiers
        guard !search.isEmpty else { return all }
        let query = search.replacingOccurrences(of: " ", with: "_")
        return all.filter { $0.localizedCaseInsensitiveContains(query) || $0.localizedCaseInsensitiveContains(search) }
    }

    private func row(_ id: String, title: String, detail: String) -> some View {
        Button {
            selection = id
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if selection == id {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor).fontWeight(.semibold)
                }
            }
        }
    }
}
