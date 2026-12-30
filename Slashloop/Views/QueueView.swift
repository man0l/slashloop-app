import SwiftUI

/// The reels and TikTok slideshows to post by hand on one day (today by default), soonest first.
@MainActor
@Observable
final class QueueModel {
    enum Filter: String, CaseIterable, Identifiable {
        case toPost = "To post"
        case posted = "Posted"
        var id: String { rawValue }
    }

    private(set) var groups: [PostGroup] = []
    private(set) var loaded = false
    /// Covers to fetch before anyone scrolls to them.
    private(set) var coversAhead: [CoverSource] = []
    var errorMessage: String?
    /// A swipe or delete that didn't go through.
    var actionError: ActionError?

    struct ActionError {
        var title = "Couldn't change the post"
        let message: String
    }
    /// The day on screen (start of day, in the app's time zone).
    var day = AppTime.calendar.startOfDay(for: Date())

    /// Today also lists what's still overdue from the last few days.
    nonisolated static let lookBack: TimeInterval = 3 * 86_400
    /// An open reel swipes on to the reels of the days around `day`, so load those too.
    static let pagesBefore = 14
    static let pagesAfter = 30

    var isToday: Bool { AppTime.calendar.isDateInToday(day) }

    func load(_ session: SessionStore) async {
        do {
            let now = Date()
            let calendar = AppTime.calendar
            let from = min(calendar.date(byAdding: .day, value: -Self.pagesBefore, to: day)!, now - Self.lookBack)
            let to = calendar.date(byAdding: .day, value: Self.pagesAfter + 1, to: day)!
            let response = try await SlashloopAPI(session: session).posts(from: from, to: to)
            // Another day or other lanes were picked meanwhile: that load fills the queue.
            try Task.checkCancellation()
            if !session.isDemo { AccountScope.remember(response) }
            var seen = Set<String>()
            let all = (response.groups + response.drafts).filter { seen.insert($0.groupId).inserted }
            withAnimation(.snappy) {
                groups = all.filter { $0.video != nil || $0.isSlideshow }
                    .map { InboxPosts.contains($0.groupId) ? $0.postedFromTikTokInbox() : $0 }
                loaded = true
                errorMessage = nil
            }
            coversAhead = Self.coversAhead(of: groups, around: day)
            // Today's load covers every reel still ahead (the next month), so it
            // rebuilds the "time to post" reminders.
            if isToday && !session.isDemo { await PostReminders.shared.sync(groups) }
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            withAnimation(.snappy) {
                errorMessage = error.localizedDescription
                loaded = true
            }
        }
    }

    /// The reels closest to `day`, whichever tab they're under. At up to 30 KB
    /// each that's 2 or 3 MB the first time, then only what's new.
    static func coversAhead(of groups: [PostGroup], around day: Date, limit: Int = 80) -> [CoverSource] {
        // A reel without a time is listed under every day.
        func distance(_ group: PostGroup) -> TimeInterval { group.date.map { abs($0.timeIntervalSince(day)) } ?? 0 }
        var seen = Set<CoverSource>()
        return Array(groups.sorted { distance($0) < distance($1) }.map(\.coverSource).filter { seen.insert($0).inserted }.prefix(limit))
    }

    func items(for filter: Filter) -> [PostGroup] {
        let calendar = AppTime.calendar
        let todayStart = calendar.startOfDay(for: Date())
        func onDay(_ group: PostGroup) -> Bool {
            guard let date = group.date else { return false }
            if calendar.isDate(date, inSameDayAs: day) { return true }
            return isToday && filter == .toPost && group.isPending && date < todayStart && date >= Date() - Self.lookBack
        }
        switch filter {
        case .toPost:
            return groups.filter { $0.isPending && onDay($0) }.sorted { $0.publishDate < $1.publishDate }
        case .posted:
            return groups.filter { $0.isDone && onDay($0) }.sorted { $0.publishDate > $1.publishDate }
        }
    }

    /// Drafts with no time yet; they belong to no day, so they're listed under every day.
    var undatedDrafts: [PostGroup] {
        groups.filter { $0.isPending && $0.date == nil }.sorted { $0.groupId < $1.groupId }
    }

    /// Every reel on screen under `filter`, what Select All picks.
    func listed(for filter: Filter) -> [PostGroup] {
        items(for: filter) + (filter == .toPost ? undatedDrafts : [])
    }

    /// What an open reel swipes through: the reels under `filter` on every loaded
    /// day, not just `day`, in the list's order (to post: soonest first, drafts
    /// without a time last; posted: latest first).
    func pages(for filter: Filter) -> [PostGroup] {
        switch filter {
        case .toPost:
            let since = min(day, Date() - Self.lookBack)
            return groups.filter { $0.isPending && ($0.date ?? .distantPast) >= since }
                .sorted { $0.publishDate < $1.publishDate } + undatedDrafts
        case .posted:
            return groups.filter(\.isDone).sorted { $0.publishDate > $1.publishDate }
        }
    }

    func group(_ groupId: String) -> PostGroup? {
        groups.first { $0.groupId == groupId }
    }

    /// Optimistic: a post marked as posted moves tabs right away.
    func markedPosted(_ groupId: String) {
        replace(groupId) { group in
            // One posted from the TikTok inbox is published already; only the draft goes.
            group.isInTikTokInbox && InboxPosts.contains(groupId) ? group.postedFromTikTokInbox() : group.with(state: .postedManually)
        }
        PostReminders.shared.cancel([groupId])
    }

    /// Swipe: scheduled → draft (slashloop stops auto-publishing it).
    func moveToDraft(_ group: PostGroup, session: SessionStore) async {
        await change(group, to: group.with(state: .draft)) {
            try await SlashloopAPI(session: session).moveToDraft(groupId: group.groupId)
        }
    }

    /// Swipe: draft → scheduled at `date`.
    func schedule(_ group: PostGroup, at date: Date, session: SessionStore) async {
        await change(group, to: group.with(state: .queued, date: date)) {
            try await SlashloopAPI(session: session).schedule(groupId: group.groupId, at: date)
        }
    }

    /// Tap and hold → Delete: removes the groups from slashloop for good, all at once.
    /// Anything that didn't go (say, a post publishing right now) comes back on reload.
    func delete(_ groupIds: Set<String>, session: SessionStore) async {
        guard !groupIds.isEmpty else { return }
        withAnimation(.snappy) { groups.removeAll { groupIds.contains($0.groupId) } }
        PostReminders.shared.cancel(groupIds)
        let api = SlashloopAPI(session: session)
        let failures = await withTaskGroup(of: Error?.self) { tasks in
            for groupId in groupIds {
                tasks.addTask { @MainActor in
                    do {
                        try await api.delete(groupId: groupId)
                        return nil
                    } catch {
                        return error
                    }
                }
            }
            var failures: [Error] = []
            for await case let error? in tasks { failures.append(error) }
            return failures
        }
        guard let first = failures.first else { return }
        actionError = ActionError(
            title: failures.count == groupIds.count ? "Couldn't delete" : "\(failures.count) of \(groupIds.count) weren't deleted",
            message: first.localizedDescription
        )
        await load(session)
    }

    private func change(_ group: PostGroup, to updated: PostGroup, _ write: () async throws -> Void) async {
        replace(group.groupId) { _ in updated }
        do {
            try await write()
        } catch {
            replace(group.groupId) { _ in group }
            actionError = ActionError(message: error.localizedDescription)
        }
    }

    private func replace(_ groupId: String, _ transform: (PostGroup) -> PostGroup) {
        guard let index = groups.firstIndex(where: { $0.groupId == groupId }) else { return }
        withAnimation(.snappy) { groups[index] = transform(groups[index]) }
    }
}

struct QueueView: View {
    @Environment(SessionStore.self) private var session
    @State private var model = QueueModel()
    @State private var filter: QueueModel.Filter = .toPost
    @State private var path: [PostGroup] = []
    @State private var scheduling: PostGroup?
    /// The ticked reels while selecting (tap and hold a reel to start); nil otherwise.
    @State private var selection: Set<String>?
    @State private var confirmingDelete = false
    @AppStorage(AppTime.key) private var timeZone = ""
    @AppStorage(AccountScope.onlyMineKey) private var onlyMine = true
    @AppStorage(AccountScope.shownKey) private var shownLanes = LaneSet()
    @Namespace private var zoom

    /// What the loaded feed depends on; a change loads it again.
    private struct Feed: Equatable {
        let day: Date
        let onlyMine: Bool
        let lanes: LaneSet
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if session.isDemo && !Screenshots.isRunning {
                    Section {
                        Label("Demo with sample reels. Sign in to see the reels you schedule in slashloop.", systemImage: "sparkles")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                Section {
                    VStack(spacing: 10) {
                        Picker("Show", selection: $filter) {
                            ForEach(QueueModel.Filter.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        DayBar(day: $model.day)
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                Section {
                    ForEach(model.items(for: filter)) { group in
                        row(group)
                    }
                }

                if filter == .toPost && !model.undatedDrafts.isEmpty {
                    Section("Drafts without a time") {
                        ForEach(model.undatedDrafts) { group in
                            row(group)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .animation(.snappy, value: filter)
            .overlay { emptyState }
            .refreshable { await model.load(session) }
            .navigationTitle(title)
            .navigationDestination(for: PostGroup.self) { group in
                PostPager(model: model, filter: filter, start: group)
                    .zoomTransition(id: group.groupId, in: zoom)
            }
            .toolbar {
                if let selection {
                    let listed = Set(model.listed(for: filter).map(\.groupId))
                    let allSelected = !listed.isEmpty && listed.isSubset(of: selection)
                    ToolbarItem(placement: .topBarLeading) {
                        Button(allSelected ? "Deselect All" : "Select All") {
                            withAnimation(.snappy) { self.selection = allSelected ? [] : listed }
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { withAnimation(.snappy) { self.selection = nil } }
                            .fontWeight(.semibold)
                    }
                    ToolbarItem(placement: .bottomBar) {
                        Button(role: .destructive) {
                            confirmingDelete = true
                        } label: {
                            Label("Delete", systemImage: "trash")
                                .labelStyle(.titleAndIcon)
                        }
                        .tint(.red)
                        .disabled(selection.isEmpty)
                    }
                } else {
                    ToolbarItem(placement: .topBarTrailing) { AccountMenu() }
                }
            }
            .confirmationDialog(deleteTitle, isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button(selectedCount == 1 ? "Delete Post" : "Delete \(selectedCount) Posts", role: .destructive) {
                    let ids = selection ?? []
                    withAnimation(.snappy) { selection = nil }
                    Task { await model.delete(ids, session: session) }
                }
            } message: {
                Text("They're deleted from slashloop for good, on every account, so they won't publish. Anything already on Instagram stays there. You can't undo this.")
            }
            // Selecting belongs to one list; switching tab or day ends it.
            .onChange(of: filter) { selection = nil }
            .onChange(of: model.day) { selection = nil }
            // A new time zone moves where days start: back to its today.
            .onChange(of: timeZone) { model.day = AppTime.calendar.startOfDay(for: Date()) }
            // Other accounts to see: back to today, whose load also rebuilds the reminders.
            .onChange(of: onlyMine) { model.day = AppTime.calendar.startOfDay(for: Date()) }
            .onChange(of: shownLanes) { model.day = AppTime.calendar.startOfDay(for: Date()) }
            .task(id: Feed(day: model.day, onlyMine: onlyMine, lanes: shownLanes)) {
                await model.load(session)
                Screenshots.open(model: model, filter: &filter, path: &path, selection: &selection)
                openFromReminder()
            }
            // Slides download ahead of time, so they're there when you open or post one.
            .task(id: SlideCache.upcoming(model.groups).map(\.groupId)) { await SlideCache.shared.preload(model.groups) }
            .task(id: model.coversAhead) { await CoverCache.shared.prefetch(model.coversAhead) }
            // A tapped "time to post" reminder opens its reel.
            .onChange(of: PostReminders.shared.opened) { openFromReminder() }
            .onAppear {
                VideoCache.prune()
                CoverCache.shared.prune()
            }
            .sheet(item: $scheduling) { group in
                ScheduleSheet(group: group) { date in
                    Task { await model.schedule(group, at: date, session: session) }
                }
            }
            .alert(model.actionError?.title ?? "", isPresented: Binding(get: { model.actionError != nil }, set: { if !$0 { model.actionError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.actionError?.message ?? "")
            }
        }
    }

    /// Opens the reel a tapped reminder points to, once it's loaded.
    private func openFromReminder() {
        guard let groupId = PostReminders.shared.opened, model.loaded else { return }
        PostReminders.shared.opened = nil
        guard let group = model.group(groupId) else { return }
        selection = nil
        filter = group.isDone ? .posted : .toPost
        path = [group]
    }

    private var title: String {
        if let selection {
            return selection.isEmpty ? "Select Reels" : "\(selection.count) Selected"
        }
        return model.isToday ? "Today" : model.day.formatted(AppTime.dateTime.weekday(.wide).day().month(.abbreviated))
    }

    private var selectedCount: Int { selection?.count ?? 0 }

    private var deleteTitle: String {
        selectedCount == 1 ? "Delete this post?" : "Delete \(selectedCount) posts?"
    }

    private func row(_ group: PostGroup) -> some View {
        let isSelected = selection?.contains(group.groupId) == true
        return HStack(spacing: 12) {
            if selection != nil {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            PostRow(group: group)
                .zoomSource(id: group.groupId, in: zoom)
            Spacer(minLength: 0)
            if selection == nil {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
        // Tap opens the reel, or ticks it while selecting. Tap and hold starts selecting.
        // (The tap gesture goes first so the long press doesn't block scrolling.)
        .onTapGesture {
            if selection != nil {
                toggle(group)
            } else {
                path.append(group)
            }
        }
        .onLongPressGesture(minimumDuration: 0.4) { startSelecting(group) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: "Select") { startSelecting(group) }
        .listRowBackground(isSelected ? Color.accentColor.opacity(0.12) : nil)
        // Swipe either way to switch between Draft and Scheduled (not while selecting).
        .swipeActions(edge: .leading, allowsFullSwipe: true) { if selection == nil { draftToggle(group) } }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) { if selection == nil { draftToggle(group) } }
    }

    private func startSelecting(_ group: PostGroup) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.snappy) { selection = (selection ?? []).union([group.groupId]) }
    }

    private func toggle(_ group: PostGroup) {
        UISelectionFeedbackGenerator().selectionChanged()
        withAnimation(.snappy) {
            if selection?.remove(group.groupId) == nil { selection?.insert(group.groupId) }
        }
    }

    @ViewBuilder
    private func draftToggle(_ group: PostGroup) -> some View {
        if group.isScheduled {
            Button {
                Task { await model.moveToDraft(group, session: session) }
            } label: {
                Label("Draft", systemImage: "square.and.pencil")
            }
            .tint(.gray)
        } else if group.isDraft {
            Button {
                // A draft with a time still ahead is scheduled for it; otherwise pick one.
                if let date = group.date, date > Date().addingTimeInterval(ScheduleSheet.lead) {
                    Task { await model.schedule(group, at: date, session: session) }
                } else {
                    scheduling = group
                }
            } label: {
                Label("Schedule", systemImage: "calendar.badge.clock")
            }
            .tint(.blue)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if !model.loaded {
            ProgressView()
        } else if let error = model.errorMessage, model.groups.isEmpty {
            ContentUnavailableView {
                Label("Couldn't load posts", systemImage: "wifi.exclamationmark")
            } description: {
                Text(error)
            } actions: {
                Button("Try again") { Task { await model.load(session) } }
            }
        } else if model.items(for: filter).isEmpty && (filter == .posted || model.undatedDrafts.isEmpty) {
            ContentUnavailableView(
                filter == .toPost ? "Nothing to post" : "Nothing posted",
                systemImage: filter == .toPost ? "checkmark.seal" : "tray",
                description: Text((filter == .toPost
                    ? "Reels and TikTok slideshows you schedule in slashloop for this day show up here, ready to post."
                    : "Reels and slideshows posted on this day show up here.")
                    + (session.isDemo || shownLanes.isEmpty ? "" : " You see the lanes you picked in Settings."))
            )
        }
    }
}

/// The small day switcher: ‹ [date] › and a way back to today.
struct DayBar: View {
    @Binding var day: Date

    var body: some View {
        HStack(spacing: 6) {
            Button { shift(-1) } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("Previous day")
            DatePicker("Day", selection: Binding(get: { day }, set: { day = AppTime.calendar.startOfDay(for: $0) }), displayedComponents: .date)
                .labelsHidden()
                .datePickerStyle(.compact)
            Button { shift(1) } label: { Image(systemName: "chevron.right") }
                .accessibilityLabel("Next day")
            Spacer()
            if !AppTime.calendar.isDateInToday(day) {
                Button("Today") { withAnimation(.snappy) { day = AppTime.calendar.startOfDay(for: Date()) } }
                    .font(.subheadline.weight(.semibold))
            }
        }
        .buttonStyle(.borderless)
        .font(.subheadline.weight(.semibold))
    }

    private func shift(_ days: Int) {
        withAnimation(.snappy) { day = AppTime.calendar.date(byAdding: .day, value: days, to: day)! }
    }
}

/// Pick a time for a draft that has none ahead of it.
struct ScheduleSheet: View {
    /// slashloop refuses times before the engine's next run.
    static let lead: TimeInterval = 5 * 60

    let group: PostGroup
    var onSchedule: (Date) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var date: Date

    init(group: PostGroup, onSchedule: @escaping (Date) -> Void) {
        self.group = group
        self.onSchedule = onSchedule
        let soonest = Date().addingTimeInterval(15 * 60)
        _date = State(initialValue: max(group.date ?? soonest, soonest))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Publish at", selection: $date, in: Date().addingTimeInterval(Self.lead)..., displayedComponents: [.date, .hourAndMinute])
                        .datePickerStyle(.graphical)
                } footer: {
                    Text("Times are in \(AppTime.label(AppTime.zone)). Slashloop auto-publishes it then, unless you post it by hand and mark it posted first.")
                }
            }
            .navigationTitle("Schedule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Schedule") {
                        onSchedule(date)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.large])
    }
}

struct PostRow: View {
    let group: PostGroup

    var body: some View {
        HStack(spacing: 14) {
            Thumbnail(source: group.coverSource)
                .frame(width: 54, height: 96)
                .overlay(alignment: .bottomTrailing) {
                    if group.isSlideshow {
                        Label("\(group.slides.count)", systemImage: "square.stack.fill")
                            .labelStyle(SlideCountStyle())
                            .accessibilityLabel("Slideshow, \(group.slides.count) slides")
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
                Text(group.content.isEmpty ? "No caption" : group.content)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                    .foregroundStyle(group.content.isEmpty ? .secondary : .primary)
                ScheduleLabel(group: group)
                HStack(spacing: 6) {
                    ForEach(group.providers, id: \.self) { provider in
                        Image(systemName: Provider.symbol(provider))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(Provider.name(provider))
                    }
                    if !group.lanes.isEmpty {
                        Text(group.lanes.joined(separator: ", "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    StateBadge(group: group)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// The number of slides in the corner of a slideshow's cover.
struct SlideCountStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 2) {
            configuration.icon
            configuration.title
        }
        .font(.system(size: 10, weight: .bold))
        .foregroundStyle(.white)
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(.black.opacity(0.6), in: Capsule())
        .padding(4)
    }
}

struct ScheduleLabel: View {
    let group: PostGroup

    var body: some View {
        if let date = group.date {
            let overdue = group.isPending && date < Date()
            Label {
                Text(date, format: AppTime.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
                + Text(overdue ? " · overdue" : "")
            } icon: {
                Image(systemName: overdue ? "exclamationmark.circle.fill" : "clock")
            }
            .font(.caption)
            .foregroundStyle(overdue ? Color.orange : Color.secondary)
        } else {
            Label("Draft, no time set", systemImage: "square.and.pencil")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct StateBadge: View {
    let group: PostGroup

    /// A reel planned to be posted by hand and not posted yet reads as that,
    /// not as "Posted" (slashloop calls the whole group posted_manually).
    static func label(_ group: PostGroup) -> (String, Color) {
        if group.needsManualPost && [.postedManually, .published].contains(group.state) {
            return ("Post by hand", .orange)
        }
        if group.isInTikTokInbox && group.state == .published { return ("In TikTok inbox", .orange) }
        return switch group.state {
        case .queued: ("Scheduled", .blue)
        case .draft: ("Draft", .gray)
        case .error: ("Failed", .red)
        case .processing: ("Publishing", .purple)
        case .published: ("Published", .green)
        case .postedManually: ("Posted", .green)
        case .scrubbing: ("Preparing", .gray)
        case .unknown: ("", .clear)
        }
    }

    var body: some View {
        let (text, color) = Self.label(group)
        if !text.isEmpty {
            Text(text)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .foregroundStyle(color)
                .background(color.opacity(0.12), in: Capsule())
        }
    }
}

/// A reel's cover: its thumbnail, or a frame of its video when it has none.
struct Thumbnail: View {
    let source: CoverSource
    @State private var cover: UIImage?

    init(source: CoverSource) {
        self.source = source
        _cover = State(initialValue: CoverCache.shared.inMemory(source))
    }

    var body: some View {
        Rectangle().fill(Color(.tertiarySystemFill))
            .overlay {
                if let cover {
                    Image(uiImage: cover).resizable().scaledToFill().transition(.opacity)
                } else {
                    Image(systemName: source.video == nil ? "photo" : "play.rectangle").foregroundStyle(.secondary)
                }
            }
            .clipped()
            .animation(.easeOut(duration: 0.2), value: cover == nil)
            .task(id: source) {
                if let loaded = await CoverCache.shared.load(source) { cover = loaded }
            }
    }
}

struct AccountMenu: View {
    @Environment(SessionStore.self) private var session
    @State private var showSettings = false

    var body: some View {
        Menu {
            if let email = session.email {
                Text(email)
            }
            Button("Settings", systemImage: "gearshape") { showSettings = true }
            Button(session.isDemo ? "Leave the demo" : "Sign out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                Task { await session.signOut() }
            }
        } label: {
            Image(systemName: "person.crop.circle")
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
    }
}

// MARK: - Zoom transition (iOS 18+, plain push before)

extension View {
    @ViewBuilder
    func zoomSource(id: String, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            matchedTransitionSource(id: id, in: namespace)
        } else {
            self
        }
    }

    @ViewBuilder
    func zoomTransition(id: String, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            self
        }
    }
}
