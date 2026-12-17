import SwiftUI

/// The reels waiting to be posted by hand, soonest first.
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

    /// Overdue posts from the last few days still show; three weeks ahead.
    static let lookBack: TimeInterval = 3 * 86_400
    static let lookAhead: TimeInterval = 21 * 86_400

    func load(_ session: SessionStore) async {
        do {
            let now = Date()
            let response = try await SlashloopAPI(session: session).posts(from: now - Self.lookBack, to: now + Self.lookAhead)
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
        switch filter {
        case .toPost:
            // Dated posts by time, then undated drafts.
            return groups.filter(\.isPending).sorted { lhs, rhs in
                switch (lhs.date, rhs.date) {
                case let (l?, r?): return l < r
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return lhs.groupId < rhs.groupId
                }
            }
        case .posted:
            return groups.filter(\.isDone).sorted { $0.publishDate > $1.publishDate }
        }
    }

    /// Optimistic: a post marked as posted moves tabs right away.
    func markedPosted(_ groupId: String) {
        withAnimation(.snappy) { groups.removeAll { $0.groupId == groupId } }
    }
}

struct QueueView: View {
    @Environment(SessionStore.self) private var session
    @State private var model = QueueModel()
    @State private var filter: QueueModel.Filter = .toPost
    @State private var path: [PostGroup] = []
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
                    Picker("Show", selection: $filter) {
                        ForEach(QueueModel.Filter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                let items = model.items(for: filter)
                ForEach(items) { group in
                    NavigationLink(value: group) {
                        PostRow(group: group)
                            .zoomSource(id: group.groupId, in: zoom)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .animation(.snappy, value: filter)
            .overlay { emptyState }
            .refreshable { await model.load(session) }
            .navigationTitle("Reels")
            .navigationDestination(for: PostGroup.self) { group in
                PostDetailView(group: group) { model.markedPosted(group.groupId) }
                    .zoomTransition(id: group.groupId, in: zoom)
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { AccountMenu() }
            }
            .task {
                await model.load(session)
                Screenshots.open(model: model, filter: &filter, path: &path)
            }
            .onAppear { VideoCache.prune() }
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
        } else if model.items(for: filter).isEmpty {
            ContentUnavailableView(
                filter == .toPost ? "Nothing to post" : "Nothing posted yet",
                systemImage: filter == .toPost ? "checkmark.seal" : "tray",
                description: Text(filter == .toPost
                    ? "Reels you schedule in slashloop show up here, ready to post."
                    : "Reels you post from here show up in this list.")
            )
        }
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
