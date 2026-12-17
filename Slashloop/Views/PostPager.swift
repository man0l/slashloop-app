import SwiftUI

/// An open reel. Swipe left or right for the next or previous one, on any
/// day, not just the one picked in the date bar.
struct PostPager: View {
    let model: QueueModel

    @Environment(\.dismiss) private var dismiss
    /// The reels as they were when this opened, so one marked posted keeps its
    /// page instead of jumping away under your finger.
    @State private var pages: [PostGroup]
    @State private var current: String

    init(model: QueueModel, filter: QueueModel.Filter, start: PostGroup) {
        self.model = model
        _pages = State(initialValue: PostPager.pageList(model.pages(for: filter), opening: start))
        _current = State(initialValue: start.groupId)
    }

    /// `all`, with `start` in it even if the filter no longer lists it.
    static func pageList(_ all: [PostGroup], opening start: PostGroup) -> [PostGroup] {
        all.contains { $0.groupId == start.groupId } ? all : [start] + all
    }

    var body: some View {
        TabView(selection: $current) {
            ForEach(pages) { page in
                PostDetailView(group: model.group(page.groupId) ?? page, isCurrent: current == page.groupId) {
                    posted(page)
                }
                .tag(page.groupId)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        .background(Color(.systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { title }
        }
        .sensoryFeedback(.selection, trigger: current)
    }

    private var index: Int? { pages.firstIndex { $0.groupId == current } }

    private var title: some View {
        let group = index.map { model.group(pages[$0].groupId) ?? pages[$0] }
        return VStack(spacing: 1) {
            Text(group?.date.map { $0.formatted(AppTime.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()) } ?? "Draft")
                .font(.headline)
                .contentTransition(.numericText())
            if let index, pages.count > 1 {
                Text("\(index + 1) of \(pages.count)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
        }
        .animation(.snappy, value: current)
        .accessibilityElement(children: .combine)
    }

    /// Marked posted: on to the next reel, or back to the list after the last one.
    private func posted(_ page: PostGroup) {
        model.markedPosted(page.groupId)
        if let index = pages.firstIndex(where: { $0.groupId == page.groupId }), index + 1 < pages.count {
            withAnimation(.snappy) { current = pages[index + 1].groupId }
        } else {
            dismiss()
        }
    }
}
