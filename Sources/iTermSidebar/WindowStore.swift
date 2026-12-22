import Cocoa

@MainActor
final class WindowStore: ObservableObject {
    @Published var windows: [ITerm2Window] = []
    @Published var activeId: Int? = nil
    @Published var pinnedPaths: [String] = []
    @Published var portMap: [String: [Int]] = [:]  // normalizedPath -> [port]
    @Published private(set) var marks: [Int: SessionMark] = [:]
    /// Folder order, or working / review / focused / dormant. The menu toggles this.
    @Published var sortOrder: SidebarSort = Prefs.sort
    /// True once several polls in a row have failed, so a one-off mismatch (a raise mid-poll) doesn't show.
    /// Usually iTerm2's Automation permission is missing; the menu then says so.
    @Published private(set) var pollFailing = false
    var onRefresh: (() -> Void)?
    private var refreshInFlight = false
    private var failedPolls = 0
    private var attention = SessionAttention()

    private struct Snapshot: Sendable {
        let state: ITermState?
        let pinned: [String]
        let ports: [String: [Int]]
    }

    func refresh() {
        guard !refreshInFlight else { return }
        refreshInFlight = true
        let raises = WindowRaiser.shared.mark()
        Task {
            let snapshot = await Task.detached(priority: .background) {
                Snapshot(
                    state: fetchITermState(),
                    pinned: loadPinnedPaths(),
                    ports: fetchPortMap()
                )
            }.value
            apply(snapshot, focusSettled: WindowRaiser.shared.focusIsSettled(since: raises))
            refreshInFlight = false
            onRefresh?()
        }
    }

    /// Only assigns what changed, to avoid spurious SwiftUI redraws.
    /// On a failed iTerm query, keeps the last known windows rather than flashing empty.
    /// Marks are recomputed on every attempt so a window you left can fade from blue to gray.
    /// `focusSettled` is false when a click overlapped the poll. The clicked row then stays focused
    /// until the next poll, so the highlight doesn't jump back.
    private func apply(_ snapshot: Snapshot, focusSettled: Bool) {
        let now = Date()
        notePoll(succeeded: snapshot.state != nil)
        if let state = snapshot.state {
            let windows = state.windows.map(applyDemoMode)  // no-op unless demoMode in Demo.swift
            let focusedId = focusSettled ? state.activeId : activeId
            attention = attentionAfterPoll(
                attention,
                windows: windows.map { SessionSnapshot(id: $0.id, isProcessing: $0.isProcessing) },
                polledFocus: state.activeId,
                focusedId: focusedId,
                now: now
            )
            if windows != self.windows { self.windows = windows }
            if focusedId != activeId { activeId = focusedId }
        }
        if snapshot.pinned != pinnedPaths { pinnedPaths = snapshot.pinned }
        if snapshot.ports != portMap { portMap = snapshot.ports }
        publishMarks(now: now)
    }

    private func notePoll(succeeded: Bool) {
        let limit = 3
        if succeeded {
            if failedPolls >= limit { log("iTerm2 poll recovered") }
            failedPolls = 0
        } else {
            failedPolls += 1
            if failedPolls == limit { log("iTerm2 poll has failed \(limit) times in a row; keeping the last window list") }
        }
        let failing = failedPolls >= limit
        if failing != pollFailing { pollFailing = failing }
    }

    private func publishMarks(now: Date) {
        let focused = activeId
        // Not uniqueKeysWithValues: that traps on a repeated id, and a crash is worse than a stale mark.
        let next = Dictionary(windows.map { window in
            (window.id, sessionMark(
                isProcessing: window.isProcessing,
                isFocused: window.id == focused,
                needsReview: attention.needsReview.contains(window.id),
                leftFocusAt: attention.leftFocusAt[window.id],
                now: now
            ))
        }, uniquingKeysWith: { first, _ in first })
        if next != marks { marks = next }
    }

    var unopenedPinnedPaths: [String] {
        let openPaths = Set(windows.map(\.path).filter { !$0.isEmpty }.map(normalize))
        return pinnedPaths.filter { !openPaths.contains(normalize($0)) }
    }

    func windows(onScreen s: NSScreen) -> [ITerm2Window] {
        windows.filter { screen(for: $0) == s }
    }

    func setSort(_ order: SidebarSort) {
        Prefs.sort = order
        sortOrder = order
    }

    func activate(_ w: ITerm2Window) {
        let now = Date()
        attention = updateAttention(
            attention,
            windows: windows.map { SessionSnapshot(id: $0.id, isProcessing: $0.isProcessing) },
            focusedId: w.id,
            now: now
        )
        activeId = w.id  // optimistic highlight; clears "needs review" for this window
        publishMarks(now: now)
        WindowRaiser.shared.click(w.id)
    }
}
