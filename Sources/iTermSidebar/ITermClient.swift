import Cocoa

/// Serializes every AppleScript call (NSAppleScript must not run concurrently)
/// and logs each distinct error once, since polling repeats them every second.
final class AppleScriptRunner: @unchecked Sendable {
    static let shared = AppleScriptRunner()
    private let queue = DispatchQueue(label: "studio.civic.iterm-sidebar.applescript")
    private var lastError: String?  // only touched on `queue`

    /// Blocks the caller until the script finishes; keep off the main thread.
    @discardableResult
    func run(_ source: String, label: String) -> NSAppleEventDescriptor? {
        // Debug builds catch a caller that would freeze the UI for the whole script.
        assert(!Thread.isMainThread, "\(label): AppleScript must not run on the main thread")
        return queue.sync {
            var error: NSDictionary?
            let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
            guard let error else { return result }
            // Only the error number: the full dictionary can quote the script, and with it
            // paths and commands.
            let number = error[NSAppleScript.errorNumber] as? Int ?? 0
            let message = "\(label) AppleScript error \(number)"
            if message != lastError { log(message) }
            lastError = message
            return nil
        }
    }
}

var isITermRunning: Bool {
    !NSRunningApplication.runningApplications(withBundleIdentifier: iTermBundleID).isEmpty
}

/// For a `try` whose failure only leaves a field empty. A timeout (-1712) still ends the script:
/// swallowed, a hung iTerm2 would cost one full timeout per field per window.
let unlessTimeout = "on error number n\n if n is -1712 then error number n"

/// iTerm2 answers about one Apple event every 8 to 17ms, so the event count is the cost of a poll.
/// A property is asked of every window in one event. Variables can't be, so they take up to four
/// events per window, and go first to leave the rest of the answer fresh.
///
/// Returns parallel lists for `reconcilePoll`: {ids, session ids, {path, jobName, commandLine}} from
/// when the variables were read, then {ids, session ids, names, bounds, is processing,
/// active window id}, then {ids, session ids} again.
/// `with timeout` bounds each Apple event, so a hung iTerm2 fails the poll in seconds, not 2 minutes.
/// `jobName` is the foreground job and does not require shell integration. As of iTerm 3.7 it hides
/// helper subprocesses (an MCP server spawned by claude, caffeinate) so the name is the agent itself.
let fetchStateScript = """
tell application "iTerm2"
with timeout of \(appleEventTimeoutSeconds) seconds
    set varIds to id of windows
    if varIds is {} then return {{}, {}, {}, {}, {}, {}, {}, {}, 0, {}, {}}
    set varSessions to id of current session of current tab of windows
    set vars to {}
    repeat with i from 1 to count of varIds
        set wid to item i of varIds
        set sessionPath to ""
        set jobName to ""
        set commandLine to ""
        tell current session of current tab of window id wid
            try
                set sessionPath to variable named "session.path"
            \(unlessTimeout)
            end try
            if sessionPath is "" then
                try
                    set sessionPath to path
                \(unlessTimeout)
                end try
            end if
            try
                set jobName to variable named "jobName"
            \(unlessTimeout)
            end try
            try
                set commandLine to variable named "commandLine"
            \(unlessTimeout)
            end try
        end tell
        set end of vars to {sessionPath, jobName, commandLine}
    end repeat
    set activeWinId to 0
    set wIds to id of windows
    if wIds is {} then return {{}, {}, {}, {}, {}, {}, {}, {}, 0, {}, {}}
    set wSessions to id of current session of current tab of windows
    set wNames to name of current session of current tab of windows
    set wBounds to bounds of windows
    set wBusy to is processing of current session of current tab of windows
    try
        set activeWinId to id of current window
    \(unlessTimeout)
    end try
    set idsAfter to id of windows
    set sessionsAfter to id of current session of current tab of windows
end timeout
end tell
set n to count of wIds
if (count of wNames) is not n or (count of wBounds) is not n or (count of wBusy) is not n then error "window lists differ in length" number 9001
return {varIds, varSessions, vars, wIds, wSessions, wNames, wBounds, wBusy, activeWinId, idsAfter, sessionsAfter}
"""

/// Joins the lists from `fetchStateScript` into `{info, activeWinId}` for `parseITermState`, where each
/// window record is {id, session name, {x1, y1, x2, y2}, is processing, session path, jobName, commandLine}.
/// Nested lists keep field boundaries intact, whatever characters titles or paths contain.
///
/// The lists are in z-order and matched by position, so a raise, or a tab switch, between two reads
/// would mix windows up. Returns nil if the windows or their sessions differ before and after, and
/// the caller keeps the last known list. A change that has reversed itself by the second read (a
/// glance at another tab, say) is not seen; the next poll corrects the row.
/// A window opened after the variables were read waits for the next poll.
func reconcilePoll(_ raw: NSAppleEventDescriptor) -> NSAppleEventDescriptor? {
    guard raw.numberOfItems == 11 else { return nil }
    func ids(_ i: Int) -> [Int32] { items(raw.atIndex(i)).map(\.int32Value) }
    func strings(_ i: Int) -> [String] { items(raw.atIndex(i)).map { $0.stringValue ?? "" } }
    func items(_ list: NSAppleEventDescriptor?) -> [NSAppleEventDescriptor] {
        guard let list, list.numberOfItems > 0 else { return [] }
        return (1...list.numberOfItems).compactMap(list.atIndex)
    }

    let varIds = ids(1), varSessions = strings(2), vars = items(raw.atIndex(3))
    let windowIds = ids(4), sessions = strings(5)
    let names = items(raw.atIndex(6)), bounds = items(raw.atIndex(7)), busy = items(raw.atIndex(8))
    let n = windowIds.count
    guard windowIds == ids(10), sessions == strings(11), sessions.count == n,
          names.count == n, bounds.count == n, busy.count == n,
          varSessions.count == varIds.count, vars.count == varIds.count else { return nil }

    let info = NSAppleEventDescriptor.list()
    for i in 0..<n {
        guard let v = varIds.firstIndex(of: windowIds[i]) else { continue }
        // The folder and job came from another tab or pane than the name and activity.
        guard varSessions[v] == sessions[i] else { return nil }
        let record = NSAppleEventDescriptor.list()
        let fields = [NSAppleEventDescriptor(int32: windowIds[i]), names[i], bounds[i], busy[i]]
            + (1...3).map { vars[v].atIndex($0) ?? NSAppleEventDescriptor(string: "") }
        for field in fields { record.insert(field, at: 0) }  // 0 appends
        info.insert(record, at: 0)
    }
    let output = NSAppleEventDescriptor.list()
    output.insert(info, at: 0)
    output.insert(raw.atIndex(9) ?? NSAppleEventDescriptor(int32: 0), at: 0)
    return output
}

/// Returns nil when iTerm2 could not be queried (e.g. Automation permission denied).
func fetchITermState() -> ITermState? {
    // `tell application` would relaunch iTerm2 if it has been quit.
    guard isITermRunning else { return ITermState(windows: [], activeId: nil) }
    return AppleScriptRunner.shared.run(fetchStateScript, label: "fetchITermState")
        .flatMap(reconcilePoll).flatMap(parseITermState)
}

/// Parses the `{info, activeWinId}` result of `reconcilePoll`; malformed window records are dropped,
/// and so is a repeat of a window id already seen (ids key dictionaries and SwiftUI lists downstream).
func parseITermState(_ output: NSAppleEventDescriptor) -> ITermState? {
    guard output.numberOfItems == 2, let records = output.atIndex(1) else { return nil }
    var seen = Set<Int32>()
    let windows: [ITerm2Window] = (0..<records.numberOfItems).compactMap { i in
        guard let r = records.atIndex(i + 1), r.numberOfItems >= 5,
              let id = r.atIndex(1)?.int32Value, id > 0,
              let b = r.atIndex(3), b.numberOfItems == 4,
              seen.insert(id).inserted else { return nil }
        let edges = (1...4).map { CGFloat(b.atIndex($0)?.int32Value ?? 0) }
        return makeWindow(
            id: Int(id),
            sessionName: r.atIndex(2)?.stringValue ?? "",
            path: r.atIndex(5)?.stringValue ?? "",
            frame: CGRect(x: edges[0], y: edges[1], width: edges[2] - edges[0], height: edges[3] - edges[1]),
            processing: r.atIndex(4)?.booleanValue ?? false,
            jobName: r.atIndex(6)?.stringValue ?? "",
            commandLine: r.atIndex(7)?.stringValue ?? ""
        )
    }
    let activeId = Int(output.atIndex(2)?.int32Value ?? 0)
    return ITermState(windows: windows, activeId: activeId > 0 ? activeId : nil)
}

/// Sets every window's current session to `columns` wide. iTerm2 resizes the window to fit and
/// keeps its rows. Windows are addressed by id, as in `fetchStateScript`. Each is tried on its own,
/// since a full-screen window refuses the resize. A timeout still ends the script (see `unlessTimeout`).
/// Returns {windows, refused}.
func setColumnsScript(_ columns: Int) -> String {
    """
    tell application "iTerm2"
        with timeout of \(appleEventTimeoutSeconds) seconds
            set wIds to id of windows
            set refused to 0
            repeat with i from 1 to count of wIds
                set wid to item i of wIds
                try
                    set columns of current session of current tab of (first window whose id is wid) to \(columns)
                \(unlessTimeout)
                    set refused to refused + 1
                end try
            end repeat
            return {count of wIds, refused}
        end timeout
    end tell
    """
}

/// What a Set Columns run did, from iTerm2's own answer. `.failed` means the script did not complete
/// (no Automation permission, iTerm2 not running, a timeout), so how many windows changed is unknown.
enum ColumnsResult: Equatable {
    case done(windows: Int, refused: Int)
    case failed

    init(_ answer: NSAppleEventDescriptor?) {
        if let answer, answer.numberOfItems == 2,
           let windows = answer.atIndex(1)?.int32Value, let refused = answer.atIndex(2)?.int32Value {
            self = .done(windows: Int(windows), refused: Int(refused))
        } else {
            self = .failed
        }
    }

    var summary: String {
        switch self {
        case .done(let windows, let refused):
            return "Set Columns: \(windows - refused) of \(windows) windows resized"
        case .failed:
            return "Set Columns: did not complete"
        }
    }
}

/// Blocks until iTerm2 has resized its windows; keep off the main thread.
func setITermWindowColumns(_ columns: Int) -> ColumnsResult {
    // `tell application` would relaunch iTerm2 if it has been quit.
    guard isITermRunning else { return .failed }
    return ColumnsResult(AppleScriptRunner.shared.run(setColumnsScript(columns), label: "setITermWindowColumns"))
}

/// Opens a login shell in `path`, in a new iTerm2 window centered on `screen`.
@MainActor
func openITermWindow(path: String, on screen: NSScreen) {
    let targetPath = normalize(path)
    log("openITermWindow", path: targetPath)
    // The command passes through iTerm2's own command-line parser, not /bin/sh, so refuse
    // anything a parser could treat as a line break or terminal control.
    guard !containsControlCharacters(targetPath) else {
        log("openITermWindow: refusing a path with control characters")
        return
    }

    let mark = WindowRaiser.shared.willOpenWindow()
    let sf = screen.frame
    let size = CGSize(width: min(800, sf.width * 0.7), height: min(600, sf.height * 0.7))
    let b = flipped(
        CGRect(x: sf.midX - size.width / 2, y: sf.midY - size.height / 2, width: size.width, height: size.height),
        primaryHeight: primaryScreenHeight
    )
    let shellPath = loginShell(from: ProcessInfo.processInfo.environment["SHELL"])
    let command = loginShellCommand(in: targetPath, shell: shellPath)
    let escapedCommand = command
        .replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
    // No `with timeout` here: launching iTerm2 can be slow, and a timeout error would run the fallback
    // and open a second window.
    let script = """
    tell application "iTerm2"
        activate
        set w to (create window with default profile command "\(escapedCommand)")
        set bounds of w to {\(Int(b.minX)), \(Int(b.minY)), \(Int(b.maxX)), \(Int(b.maxY))}
        select w
    end tell
    """

    DispatchQueue.global(qos: .userInitiated).async {
        guard AppleScriptRunner.shared.run(script, label: "openITermWindow") == nil else {
            Task { @MainActor in WindowRaiser.shared.restoreClick(since: mark) }
            return
        }
        // Fallback: let iTerm2 open the folder itself.
        DispatchQueue.main.async {
            guard let iTermURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: iTermBundleID) else {
                log("openITermWindow: iTerm2 is not installed")
                return
            }
            NSWorkspace.shared.open(
                [URL(fileURLWithPath: targetPath, isDirectory: true)],
                withApplicationAt: iTermURL,
                configuration: NSWorkspace.OpenConfiguration()
            ) { _, error in
                if let error { log("openITermWindow: fallback error \((error as NSError).code)") }
                Task { @MainActor in WindowRaiser.shared.restoreClick(since: mark) }
            }
        }
    }
}

// MARK: - Screens

/// NSScreen.screens.first is always the primary (menu bar) display.
@MainActor
var primaryScreenHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

@MainActor
func screen(for window: ITerm2Window) -> NSScreen? {
    let screens = NSScreen.screens
    return bestScreenIndex(for: window.frame, screens: screens.map(\.frame), primaryHeight: primaryScreenHeight)
        .map { screens[$0] }
}
