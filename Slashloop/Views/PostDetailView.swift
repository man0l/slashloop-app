import AVKit
import SwiftUI

struct PostDetailView: View {
    let group: PostGroup
    var onPosted: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var share = ReelShare()
    @State private var player: AVPlayer?
    @State private var captionCopied = false
    @State private var awaitingReturn = false
    @State private var showMarkPosted = false
    @State private var shareSheet: SharedFile?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                preview
                if group.isPending { autoPublishNote }
                captionCard
                if share.isRunning || !share.finished.isEmpty || share.errorMessage != nil {
                    ShareProgress(share: share)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                actions
                accounts
            }
            .padding()
            .animation(.snappy, value: share.isRunning)
        }
        .background(Color(.systemGroupedBackground))
        .overlay(alignment: .top) {
            if captionCopied {
                Label("Caption copied. Long-press the caption box in Instagram and tap Paste.", systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 8)
                    .padding(.horizontal)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: captionCopied)
        .navigationTitle(group.date.map { $0.formatted(.dateTime.weekday(.wide).hour().minute()) } ?? "Draft")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if player == nil, let url = group.video.flatMap({ URL(string: $0.url) }) {
                player = AVPlayer(url: VideoCache.cached(url) ?? url)
            }
        }
        .onDisappear { player?.pause() }
        .onChange(of: share.handoff) { _, handoff in
            switch handoff {
            case .reelsEditor, .instagramLibrary: awaitingReturn = true
            case .shareSheet(let url): shareSheet = SharedFile(url: url)
            case nil: break
            }
        }
        // Back from Instagram: put the caption back as plain text (the
        // handoff item expires) and ask whether it went out.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, awaitingReturn else { return }
            awaitingReturn = false
            ReelShare.copyCaption(group.content)
            showMarkPosted = true
        }
        .sheet(isPresented: $showMarkPosted) {
            MarkPostedSheet(group: group) {
                onPosted()
                dismiss()
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(item: $shareSheet, onDismiss: {
            if group.isPending { showMarkPosted = true }
        }) { file in
            ActivityView(items: [file.url])
                .presentationDetents([.medium, .large])
        }
        .sensoryFeedback(.success, trigger: share.handoff)
        .sensoryFeedback(.error, trigger: share.errorMessage)
    }

    // MARK: Sections

    private var preview: some View {
        ZStack {
            if let player {
                VideoPlayer(player: player)
            } else {
                Thumbnail(url: group.cover)
            }
        }
        .aspectRatio(9 / 16, contentMode: .fit)
        .frame(maxWidth: .infinity, maxHeight: 460)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 12, y: 6)
    }

    @ViewBuilder
    private var autoPublishNote: some View {
        let autoRows = group.posts.filter { $0.state == "QUEUE" }
        if group.state == .queued, !autoRows.isEmpty, let date = group.date {
            Label {
                Text("Slashloop will auto-publish to \(autoRows.map { Provider.name($0.provider) }.joined(separator: ", ")) at \(date.formatted(date: .omitted, time: .shortened)) unless you mark it posted.")
            } icon: {
                Image(systemName: "info.circle.fill")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    private var captionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Caption").font(.headline)
                Spacer()
                Button {
                    ReelShare.copyCaption(group.content)
                    captionCopied = UIPasteboard.general.string == group.content
                    Task {
                        try? await Task.sleep(for: .seconds(2.5))
                        captionCopied = false
                    }
                } label: {
                    Label(captionCopied ? "Copied" : "Copy", systemImage: captionCopied ? "checkmark" : "doc.on.doc")
                        .contentTransition(.symbolEffect(.replace))
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .disabled(group.content.isEmpty)
                .sensoryFeedback(.success, trigger: captionCopied) { _, new in new }
            }
            Text(group.content.isEmpty ? "No caption" : group.content)
                .font(.body)
                .foregroundStyle(group.content.isEmpty ? .secondary : .primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .animation(.snappy, value: captionCopied)
    }

    private var actions: some View {
        VStack(spacing: 12) {
            Button {
                player?.pause()
                Task { await share.postToReels(group) }
            } label: {
                Label("Post to Instagram Reels", systemImage: "paperplane.fill")
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(share.isRunning || group.video == nil)

            HStack(spacing: 12) {
                Button {
                    Task { await share.saveOnly(group) }
                } label: {
                    Label("Save video", systemImage: "square.and.arrow.down")
                }
                Button {
                    Task { await shareElsewhere() }
                } label: {
                    Label("Share…", systemImage: "square.and.arrow.up")
                }
            }
            .buttonStyle(SecondaryButtonStyle())
            .disabled(share.isRunning)

            if group.isPending {
                Button("I already posted it") { showMarkPosted = true }
                    .font(.subheadline.weight(.semibold))
                    .padding(.top, 4)
            }
        }
    }

    private var accounts: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Scheduled for").font(.headline)
            ForEach(group.posts) { post in
                HStack {
                    Image(systemName: Provider.symbol(post.provider))
                        .foregroundStyle(post.provider == "instagram" ? Color.brand : .secondary)
                    Text(post.label).font(.subheadline)
                    Spacer()
                    Text(post.state.capitalized)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    /// Any app (TikTok, Edits, …): caption on the clipboard, video in the share sheet.
    private func shareElsewhere() async {
        guard let remote = group.video.flatMap({ URL(string: $0.url) }) else { return }
        ReelShare.copyCaption(group.content)
        if let file = try? await VideoCache.fetch(remote, progress: { _ in }) {
            shareSheet = SharedFile(url: file)
        }
    }
}

/// The four steps, ticking off as they finish.
struct ShareProgress: View {
    let share: ReelShare

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(ReelShare.Step.allCases) { step in
                HStack(spacing: 12) {
                    ZStack {
                        if share.finished.contains(step) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                                .transition(.scale.combined(with: .opacity))
                        } else if share.current == step {
                            if step == .download && share.downloadProgress > 0 && share.downloadProgress < 1 {
                                ProgressView(value: share.downloadProgress)
                                    .progressViewStyle(.circular)
                            } else {
                                ProgressView()
                            }
                        } else {
                            Image(systemName: "circle")
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .frame(width: 22, height: 22)
                    Text(step.title)
                        .font(.subheadline)
                        .foregroundStyle(share.finished.contains(step) || share.current == step ? .primary : .secondary)
                }
            }
            if let handoff = share.handoff {
                Text(handoffHint(handoff))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
            }
            if let error = share.errorMessage {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .animation(.snappy, value: share.finished)
        .animation(.snappy, value: share.current)
    }

    private func handoffHint(_ handoff: ReelShare.Handoff) -> String {
        switch handoff {
        case .reelsEditor:
            return "In Instagram: add audio if you like, then long-press the caption box and tap Paste."
        case .instagramLibrary:
            return "This video is longer than Instagram's 60 s share limit, so it's saved to Photos. Pick it in Instagram › Reel, then paste the caption."
        case .shareSheet:
            return "Instagram isn't installed. The video is in Photos and the caption is copied."
        }
    }
}

/// UIActivityViewController for the share-sheet fallback.
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct SharedFile: Identifiable {
    let url: URL
    var id: URL { url }
}
