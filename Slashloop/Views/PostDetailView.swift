import AVKit
import Combine
import SwiftUI

/// One reel or slideshow, a page of `PostPager`.
struct PostDetailView: View {
    let group: PostGroup
    /// Whether this is the page on screen; the video stops when it isn't.
    var isCurrent = true
    var onPosted: () -> Void

    @Environment(\.scenePhase) private var scenePhase
    @State private var share = ReelShare()
    @State private var player: AVPlayer?
    @State private var captionCopied = false
    @State private var banner: String?
    /// Handed off to another app; ask "Did you post it?" once back from it.
    @State private var awaitingReturn = false
    @State private var leftApp = false
    @State private var showMarkPosted = false
    @State private var shareSheet: SharedFile?
    @State private var shareCompleted = false
    /// The platform last tapped (nil for Save/Share…), for "Did you post it?".
    @State private var postedTo: Platform?
    /// Back from the TikTok inbox: ask whether the draft went out.
    @State private var confirmingInbox = false
    /// Whether every slide is on the phone, so posting starts right away; nil while they download.
    @State private var slidesReady: Bool?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                preview
                if group.isPending { autoPublishNote }
                captionCard
                if share.isRunning || !share.finished.isEmpty || share.errorMessage != nil {
                    ShareProgress(share: share, caption: group.content)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                postButtons
                moreActions
                accounts
            }
            .padding()
            .animation(.snappy, value: share.isRunning)
        }
        .background(Color(.systemGroupedBackground))
        .overlay(alignment: .top) {
            if let banner {
                Label(banner, systemImage: "checkmark.circle.fill")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.top, 8)
                    .padding(.horizontal)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: banner)
        .onAppear {
            if player == nil, let url = group.video.flatMap({ URL(string: $0.url) }) {
                player = AVPlayer(url: VideoCache.cached(url) ?? url)
            }
        }
        .task(id: group.slides) {
            guard group.isSlideshow else { return }
            slidesReady = (try? await ReelShare.files(for: group)) != nil
        }
        .onDisappear { player?.pause() }
        .onChange(of: isCurrent) { _, current in
            if !current { player?.pause() }
        }
        .onChange(of: share.handoffCount) {
            guard let handoff = share.handoff else { return }
            awaitingReturn = true
            leftApp = false
            if !handoff.files.isEmpty { present(handoff.files) }
            if case .shareSheet(_, let platform) = handoff {
                flash("Caption copied. Tap \(platform.name) in the share sheet.")
            }
        }
        // Back from the app: put the caption back as plain text (Instagram's
        // handoff item expires) and ask whether it went out.
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, awaitingReturn { leftApp = true }
            guard phase == .active, leftApp else { return }
            awaitingReturn = false
            leftApp = false
            ReelShare.copyCaption(group.content)
            if shareSheet == nil { askIfPosted() } else { shareCompleted = true }
        }
        .sheet(isPresented: $showMarkPosted) {
            MarkPostedSheet(group: group, platform: postedTo) { onPosted() }
            .presentationDetents([.medium, .large])
        }
        .sheet(item: $shareSheet, onDismiss: {
            if shareCompleted { askIfPosted() }
        }) { file in
            ActivityView(items: file.urls) { completed in
                shareCompleted = shareCompleted || completed
                shareSheet = nil
            }
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog("Did you post it on TikTok?", isPresented: $confirmingInbox, titleVisibility: .visible) {
            Button("Posted") { postedFromInbox() }
            Button("Not yet", role: .cancel) {}
        } message: {
            Text("Slashloop links the post by itself once it finds it on the account.")
        }
        .sensoryFeedback(.success, trigger: share.handoffCount)
        .sensoryFeedback(.error, trigger: share.errorMessage)
    }

    // MARK: Sections

    @ViewBuilder
    private var preview: some View {
        if group.isSlideshow {
            VStack(alignment: .leading, spacing: 10) {
                SlideStrip(slides: group.slides)
                slidesLabel
                    .contentTransition(.symbolEffect(.replace))
                    .font(.footnote.weight(.medium))
            }
        } else {
            reelPreview
        }
    }

    @ViewBuilder
    private var slidesLabel: some View {
        switch slidesReady {
        case true?: Label("\(slideCount), ready on this iPhone", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case false?: Label("Couldn't download every slide. Posting tries again.", systemImage: "exclamationmark.circle.fill").foregroundStyle(.orange)
        case nil: Label("Getting \(slideCount) ready…", systemImage: "arrow.down.circle").foregroundStyle(.secondary)
        }
    }

    private var slideCount: String { group.slides.count == 1 ? "1 slide" : "\(group.slides.count) slides" }

    private var reelPreview: some View {
        ZStack {
            if let player {
                ReelPlayer(player: player, cover: group.coverSource)
            } else {
                Thumbnail(source: group.coverSource)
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
        if group.isInTikTokInbox {
            Label {
                Text("It's in the TikTok inbox of \(group.posts.filter(\.isTikTokDraft).map(\.handle).joined(separator: ", ")), with the slides loaded. It isn't public until you post it from there.")
            } icon: {
                Image(systemName: "tray.full.fill")
            }
            .font(.footnote)
            .foregroundStyle(.orange)
        } else if group.isSlideshow, group.state == .queued, let date = group.date, autoRows.allSatisfy({ $0.provider == "tiktok" }) {
            Label {
                Text("Slashloop will send it to your TikTok inbox as a draft at \(date.formatted(AppTime.dateTime.hour().minute())), for you to post, unless you mark it posted.")
            } icon: {
                Image(systemName: "info.circle.fill")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        } else if group.state == .queued, !autoRows.isEmpty, let date = group.date {
            Label {
                Text("Slashloop will auto-publish to \(autoRows.map { Provider.name($0.provider) }.joined(separator: ", ")) at \(date.formatted(AppTime.dateTime.hour().minute())) unless you mark it posted.")
            } icon: {
                Image(systemName: "info.circle.fill")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        } else if group.needsManualPost, let date = group.date {
            let manualRows = group.posts.filter(\.isManualToPost)
            Label {
                Text("You planned to post this by hand to \(Set(manualRows.map { Provider.name($0.provider) }).sorted().joined(separator: ", ")) at \(date.formatted(AppTime.dateTime.hour().minute())). Slashloop won't publish it, so mark it posted once it's up.")
            } icon: {
                Image(systemName: "hand.tap.fill")
            }
            .font(.footnote)
            .foregroundStyle(.orange)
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
                    if captionCopied { flash("Caption copied. Long-press the caption box and tap Paste.") }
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

    /// One button per platform; each saves, copies and hands the reel over.
    private var postButtons: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Post to").font(.headline)
            HStack(spacing: 10) {
                ForEach(Platform.choices(for: group)) { platform in
                    Button {
                        post(to: platform)
                    } label: {
                        PlatformTile(platform: platform,
                                     status: platform.status(in: group),
                                     isRunning: share.isRunning && share.platform == platform)
                    }
                    .buttonStyle(TileButtonStyle())
                }
            }
            .disabled(share.isRunning || group.media.isEmpty)
            Text(postHint)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var postHint: String {
        if group.isInTikTokInbox { return "Opens TikTok, where the draft with your slides waits in the inbox. The caption is copied too." }
        let saved = group.isSlideshow ? "the slides in order" : "the video"
        return "Saves \(saved), copies the caption and opens the app, so you can add a sound before you post."
    }

    private var moreActions: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    Task { await share.saveOnly(group) }
                } label: {
                    Label(group.isSlideshow ? "Save slides" : "Save video", systemImage: "square.and.arrow.down")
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
                Button("I already posted it") {
                    postedTo = nil
                    if group.posts.contains(where: \.isOpen) { showMarkPosted = true } else { postedFromInbox() }
                }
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
                        .foregroundStyle(Platform(rawValue: post.provider)?.tint ?? .secondary)
                    Text(post.label).font(.subheadline)
                    Spacer()
                    Text(group.isInTikTokInbox && post.isTikTokDraft ? "In inbox" : post.state.capitalized)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding()
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func post(to platform: Platform) {
        player?.pause()
        postedTo = platform
        Task {
            if case .inInbox = platform.status(in: group) {
                await share.openTikTokInbox(group)
            } else {
                await share.post(group, to: platform)
            }
        }
    }

    /// Any other app (Edits, CapCut, …): caption on the clipboard, video or slides in the share sheet.
    private func shareElsewhere() async {
        ReelShare.copyCaption(group.content)
        if let files = try? await ReelShare.files(for: group) {
            postedTo = nil
            present(files)
        }
    }

    private func present(_ files: [URL]) {
        shareCompleted = false
        shareSheet = SharedFile(urls: files)
    }

    private func postedFromInbox() {
        InboxPosts.add(group.groupId)
        onPosted()
    }

    /// "Did you post it?", when there's something left to mark: for a
    /// platform, only if the reel is scheduled there.
    private func askIfPosted() {
        if share.handoff == .tiktokInbox {
            confirmingInbox = true
            return
        }
        let open = group.posts.filter(\.isOpen)
        if let postedTo, !open.contains(where: { $0.provider == postedTo.rawValue }) { return }
        if !open.isEmpty { showMarkPosted = true }
    }

    private func flash(_ text: String) {
        banner = text
        Task {
            try? await Task.sleep(for: .seconds(3))
            if banner == text { banner = nil }
        }
    }
}

/// The reel's video, with its cover in place of a black box until it has loaded.
struct ReelPlayer: View {
    let player: AVPlayer
    let cover: CoverSource
    @State private var isLoading: Bool

    init(player: AVPlayer, cover: CoverSource) {
        self.player = player
        self.cover = cover
        _isLoading = State(initialValue: player.currentItem?.status == .unknown)
    }

    var body: some View {
        VideoPlayer(player: player) {
            ZStack {
                if isLoading {
                    Thumbnail(source: cover)
                        .overlay { ProgressView().controlSize(.large).tint(.white).shadow(radius: 4) }
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.3), value: isLoading)
            .allowsHitTesting(false)
        }
        // A video that can't load leaves "unknown" too; the player then says so.
        .onReceive(status) { if $0 != .unknown { isLoading = false } }
    }

    private var status: AnyPublisher<AVPlayerItem.Status, Never> {
        guard let item = player.currentItem else { return Empty().eraseToAnyPublisher() }
        return item.publisher(for: \.status).receive(on: DispatchQueue.main).eraseToAnyPublisher()
    }
}

/// A platform's button: its mark, its name and what the reel has there.
struct PlatformTile: View {
    let platform: Platform
    let status: Platform.Status
    var isRunning = false

    var body: some View {
        VStack(spacing: 8) {
            PlatformBadge(platform: platform)
                .overlay {
                    if isRunning {
                        RoundedRectangle(cornerRadius: 13.5, style: .continuous).fill(.black.opacity(0.45))
                        ProgressView().tint(.white)
                    }
                }
            Text(platform.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            statusLabel
                .font(.caption2.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(isScheduled ? platform.tint.opacity(0.55) : Color(.separator).opacity(0.4), lineWidth: isScheduled ? 1.5 : 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Post to \(platform.name)")
        .accessibilityValue(accessibilityStatus)
    }

    private var isScheduled: Bool {
        switch status {
        case .scheduled, .inInbox: return true
        case .notScheduled, .posted: return false
        }
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch status {
        case .notScheduled:
            Text("Not scheduled").foregroundStyle(.tertiary)
        case .scheduled(let accounts):
            Text(accounts.count == 1 ? accounts[0] : "\(accounts.count) accounts").foregroundStyle(.secondary)
        case .inInbox:
            Label("Ready in your inbox", systemImage: "tray.full.fill").foregroundStyle(.orange)
        case .posted:
            Label("Posted", systemImage: "checkmark").foregroundStyle(.green)
        }
    }

    private var accessibilityStatus: String {
        switch status {
        case .notScheduled: return "Not scheduled"
        case .scheduled(let accounts): return "Scheduled for " + accounts.joined(separator: ", ")
        case .inInbox(let accounts): return "In the TikTok inbox of " + accounts.joined(separator: ", ")
        case .posted: return "Posted"
        }
    }
}

struct TileButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? 1 : 0.5)
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// A slideshow's slides side by side, each in its own shape (9:16, 3:4, …).
struct SlideStrip: View {
    let slides: [URL]

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 10) {
                ForEach(Array(slides.enumerated()), id: \.offset) { index, slide in
                    SlideImage(slide: slide)
                        .overlay(alignment: .topTrailing) {
                            Text("\(index + 1)/\(slides.count)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .foregroundStyle(.white)
                                .background(.black.opacity(0.55), in: Capsule())
                                .padding(10)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("Slide \(index + 1) of \(slides.count)")
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .frame(height: 400)
    }
}

/// One slide, from the file that gets posted: the list's small covers are too
/// coarse to read.
struct SlideImage: View {
    let slide: URL
    @State private var image: UIImage?

    init(slide: URL) {
        self.slide = slide
        _image = State(initialValue: VideoCache.cached(slide).flatMap { CoverCache.shared.inMemory(CoverSource(image: $0, video: nil)) })
    }

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fit)
            } else {
                Rectangle().fill(Color(.tertiarySystemFill))
                    .aspectRatio(9 / 16, contentMode: .fit)
                    .overlay { ProgressView() }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .task(id: slide) {
            guard let file = try? await SlideCache.shared.files([slide]).first else { return }
            if let loaded = await CoverCache.shared.load(CoverSource(image: file, video: nil)) { image = loaded }
        }
    }
}

/// The steps, ticking off as they finish.
struct ShareProgress: View {
    let share: ReelShare
    let caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(share.steps) { step in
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
                    Text(step.title(share.platform, slides: share.slideCount))
                        .font(.subheadline)
                        .foregroundStyle(share.finished.contains(step) || share.current == step ? .primary : .secondary)
                }
            }
            if let handoff = share.handoff {
                Text(handoffHint(handoff))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .transition(.opacity)
                if case .shareSheet(_, let platform) = handoff {
                    Button("Not in the share sheet? Open \(platform.name)") {
                        Task { await share.openInstead(platform, caption: caption) }
                    }
                    .font(.footnote.weight(.semibold))
                }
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
        case .app(.tiktok):
            return "In TikTok tap +, then Upload. Your reel is the newest video. Add a sound, then long-press the caption box and tap Paste."
        case .app(.youtube):
            return "In YouTube tap +, then Short, and pick the newest video. Add a sound, then paste the caption."
        case .app(.instagram):
            return "In Instagram tap +, then Reel, and pick the newest video. Then long-press the caption box and tap Paste."
        case .slides(let platform, let count):
            let pick = count == 1 ? "pick the newest photo" : "pick the first \(count) photos from left to right: they're your slides, in order"
            return "In \(platform.name) tap +, then \(platform == .tiktok ? "Upload" : "Post"), and \(pick). Then long-press the caption box and tap Paste."
        case .tiktokInbox:
            return "In TikTok tap Inbox and open the draft from Slashloop: your slides are in it. If the caption is empty, long-press it and tap Paste."
        case .shareSheet(_, let platform):
            return "Tap \(platform.name) in the share sheet (under More if it isn't in the row). It opens the upload with your reel, and the caption is copied."
        case .notInstalled(_, let platform):
            return "\(platform.name) isn't installed. It's all in Photos and the caption is copied."
        }
    }
}

/// UIActivityViewController for the share-sheet fallback.
struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    /// Whether an activity (an app, Save Video, …) ran.
    var onComplete: (Bool) -> Void = { _ in }

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in onComplete(completed) }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct SharedFile: Identifiable {
    let urls: [URL]
    var id: [URL] { urls }
}
