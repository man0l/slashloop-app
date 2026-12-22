import SwiftUI

/// "Did it go out?" — marks the chosen rows posted by hand so slashloop
/// won't auto-publish them, optionally with the reel's link.
struct MarkPostedSheet: View {
    let group: PostGroup
    /// Where it was just posted (ticks that platform's accounts); nil when unknown.
    var platform: Platform? = nil
    var onDone: () -> Void

    @Environment(SessionStore.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var link = ""
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var succeeded = false
    @State private var captionCopied = false

    private var openPosts: [Post] { group.posts.filter(\.isOpen) }

    var body: some View {
        NavigationStack {
            Form {
                if !group.content.isEmpty {
                    Section {
                        Button {
                            ReelShare.copyCaption(group.content)
                            captionCopied = UIPasteboard.general.string == group.content
                        } label: {
                            Label(captionCopied ? "Caption copied" : "Copy caption", systemImage: captionCopied ? "checkmark" : "doc.on.doc")
                                .contentTransition(.symbolEffect(.replace))
                        }
                        .sensoryFeedback(.success, trigger: captionCopied) { _, new in new }
                    } footer: {
                        Text("Not posted yet? Copy the caption, tap Not yet, switch back to \((platform ?? .instagram).name), then long-press the caption box and tap Paste.")
                    }
                }

                Section {
                    ForEach(openPosts) { post in
                        Toggle(isOn: binding(for: post.id)) {
                            Label(post.label, systemImage: Provider.symbol(post.provider))
                        }
                    }
                } header: {
                    Text("Posted to")
                } footer: {
                    Text("Slashloop won't publish these itself anymore.")
                }

                Section {
                    HStack {
                        TextField(Self.linkPlaceholder(platform), text: $link)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        PasteButton(payloadType: String.self) { strings in
                            if let value = strings.first { link = value.trimmingCharacters(in: .whitespacesAndNewlines) }
                        }
                        .labelStyle(.iconOnly)
                        .buttonBorderShape(.capsule)
                    }
                } header: {
                    Text("Link (optional)")
                } footer: {
                    Text(Self.linkHint(platform))
                }

                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.footnote)
                }
            }
            .navigationTitle("Did you post it?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Not yet") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Mark posted") { Task { await save() } }
                            .disabled(selected.isEmpty)
                            .fontWeight(.semibold)
                    }
                }
            }
            .onAppear {
                guard selected.isEmpty else { return }
                selected = Self.preselected(openPosts, platform: platform)
            }
            .sensoryFeedback(.success, trigger: succeeded)
        }
    }

    /// The accounts on the platform it went out on; without one, the
    /// Instagram ones (or everything when there are none).
    static func preselected(_ open: [Post], platform: Platform?) -> Set<String> {
        if let platform {
            return Set(open.filter { $0.provider == platform.rawValue }.map(\.id))
        }
        let instagram = open.filter { $0.provider == "instagram" }
        return Set((instagram.isEmpty ? open : instagram).map(\.id))
    }

    static func linkPlaceholder(_ platform: Platform?) -> String {
        switch platform {
        case .tiktok?: return "tiktok.com/@you/video/…"
        case .youtube?: return "youtube.com/shorts/…"
        case .instagram?, nil: return "instagram.com/reel/…"
        }
    }

    static func linkHint(_ platform: Platform?) -> String {
        switch platform {
        case .tiktok?: return "In TikTok tap Share › Copy link on the video. A link lets slashloop track its stats."
        case .youtube?: return "In YouTube tap Share › Copy link on the Short. A link lets slashloop track its stats."
        case .instagram?, nil: return "In Instagram tap ⋯ › Copy link on the reel. Without it, slashloop finds the Instagram post on your account by itself."
        }
    }

    private func binding(for id: String) -> Binding<Bool> {
        Binding(
            get: { selected.contains(id) },
            set: { on in if on { selected.insert(id) } else { selected.remove(id) } }
        )
    }

    private func save() async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        let api = SlashloopAPI(session: session)
        let url = link.isEmpty ? nil : link
        do {
            if selected.count == openPosts.count {
                // The whole group at once; the server routes the link to its platform.
                try await api.markPosted(groupId: group.groupId, postId: nil, releaseUrl: url)
            } else {
                for post in openPosts where selected.contains(post.id) {
                    let ownLink = url.flatMap { LinkRouting.matches($0, provider: post.provider) ? $0 : nil }
                    try await api.markPosted(groupId: group.groupId, postId: post.id, releaseUrl: ownLink)
                }
            }
            succeeded = true
            dismiss()
            onDone()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Which platform a pasted link belongs to (the server re-checks).
enum LinkRouting {
    static func matches(_ link: String, provider: String) -> Bool {
        guard let host = URL(string: link.hasPrefix("http") ? link : "https://\(link)")?.host()?.lowercased() else { return false }
        let hosts: [String: [String]] = [
            "instagram": ["instagram.com"],
            "tiktok": ["tiktok.com"],
            "youtube": ["youtube.com", "youtu.be"],
            "threads": ["threads.net", "threads.com"],
            "facebook": ["facebook.com", "fb.watch"],
            "pinterest": ["pinterest.com", "pin.it"],
        ]
        return hosts[provider, default: []].contains { host == $0 || host.hasSuffix("." + $0) }
    }
}
