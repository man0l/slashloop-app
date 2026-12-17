import SwiftUI

/// The reels to post by hand on one day (today by default), soonest first.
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
    var errorMessage: String?
    /// A swipe that didn't go through.
    var actionError: String?
    /// The day on screen (start of day).
    var day = Calendar.current.startOfDay(for: Date())

    /// Today also lists what's still overdue from the last few days.
    static let lookBack: TimeInterval = 3 * 86_400

    var isToday: Bool { Calendar.current.isDateInToday(day) }

    func load(_ session: SessionStore) async {
        do {
            let now = Date()
            let dayEnd = Calendar.current.date(byAdding: .day, value: 1, to: day)!
            let from = min(day, now - Self.lookBack)
            let response = try await SlashloopAPI(session: session).posts(from: from, to: dayEnd)
            var seen = Set<String>()
            let all = (response.groups + response.drafts).filter { seen.insert($0.groupId).inserted }
            withAnimation(.snappy) {
                groups = all.filter { $0.video != nil }
                loaded = true
                errorMessage = nil
            }
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            withAnimation(.snappy) {
                errorMessage = error.localizedDescription
                loaded = true
            }
        }
    }

    func items(for filter: Filter) -> [PostGroup] {
        let calendar = Calendar.current
        let todayStart = calendar.startOfDay(for: Date())
        func onDay(_ group: PostGroup) -> Bool {
            guard let date = group.date else { return false }
            if calendar.isDate(date, inSameDayAs: day) { return true }
            return isToday && filter == .toPost && group.isPending && date < todayStart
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

    /// Optimistic: a post marked as posted moves tabs right away.
    func markedPosted(_ groupId: String) {
        replace(groupId) { $0.with(state: .postedManually) }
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

    private func change(_ group: PostGroup, to updated: PostGroup, _ write: () async throws -> Void) async {
        replace(group.groupId) { _ in updated }
        do {
            try await write()
        } catch {
            replace(group.groupId) { _ in group }
            actionError = error.localizedDescription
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
    @Namespace private var zoom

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
            .navigationTitle(model.isToday ? "Today" : model.day.formatted(.dateTime.weekday(.wide).day().month(.abbreviated)))
            .navigationDestination(for: PostGroup.self) { group in
                PostDetailView(group: group) { model.markedPosted(group.groupId) }
                    .zoomTransition(id: group.groupId, in: zoom)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { AccountMenu() }
            }
            .task(id: model.day) {
                await model.load(session)
                Screenshots.open(model: model, filter: &filter, path: &path)
            }
            .onAppear { VideoCache.prune() }
            .sheet(item: $scheduling) { group in
                ScheduleSheet(group: group) { date in
                    Task { await model.schedule(group, at: date, session: session) }
                }
            }
            .alert("Couldn't change the post", isPresented: Binding(get: { model.actionError != nil }, set: { if !$0 { model.actionError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(model.actionError ?? "")
            }
        }
    }

    private func row(_ group: PostGroup) -> some View {
        NavigationLink(value: group) {
            PostRow(group: group)
                .zoomSource(id: group.groupId, in: zoom)
        }
        // Swipe either way to switch between Draft and Scheduled.
        .swipeActions(edge: .leading, allowsFullSwipe: true) { draftToggle(group) }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) { draftToggle(group) }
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
                description: Text(filter == .toPost
                    ? "Reels you schedule in slashloop for this day show up here, ready to post."
                    : "Reels posted on this day show up here.")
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
            DatePicker("Day", selection: Binding(get: { day }, set: { day = Calendar.current.startOfDay(for: $0) }), displayedComponents: .date)
                .labelsHidden()
                .datePickerStyle(.compact)
            Button { shift(1) } label: { Image(systemName: "chevron.right") }
                .accessibilityLabel("Next day")
            Spacer()
            if !Calendar.current.isDateInToday(day) {
                Button("Today") { withAnimation(.snappy) { day = Calendar.current.startOfDay(for: Date()) } }
                    .font(.subheadline.weight(.semibold))
            }
        }
        .buttonStyle(.borderless)
        .font(.subheadline.weight(.semibold))
    }

    private func shift(_ days: Int) {
        withAnimation(.snappy) { day = Calendar.current.date(byAdding: .day, value: days, to: day)! }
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
                    Text("Slashloop auto-publishes it then, unless you post it by hand and mark it posted first.")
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
            Thumbnail(url: group.cover)
                .frame(width: 54, height: 96)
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
                    StateBadge(state: group.state)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct ScheduleLabel: View {
    let group: PostGroup

    var body: some View {
        if let date = group.date {
            let overdue = group.isPending && date < Date()
            Label {
                Text(date, format: .dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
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
    let state: PostGroup.State

    var body: some View {
        let (text, color): (String, Color) = switch state {
        case .queued: ("Scheduled", .blue)
        case .draft: ("Draft", .gray)
        case .error: ("Failed", .red)
        case .processing: ("Publishing", .purple)
        case .published: ("Published", .green)
        case .postedManually: ("Posted", .green)
        case .scrubbing: ("Preparing", .gray)
        case .unknown: ("", .clear)
        }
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

struct Thumbnail: View {
    let url: URL?

    var body: some View {
        AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                Rectangle().fill(Color(.tertiarySystemFill))
                    .overlay(Image(systemName: "play.rectangle").foregroundStyle(.secondary))
            }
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
