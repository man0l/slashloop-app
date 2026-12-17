import SwiftUI

struct SettingsView: View {
    @Environment(SessionStore.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var server = AppConfig.apiBase.absoluteString
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var deleteError: String?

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
