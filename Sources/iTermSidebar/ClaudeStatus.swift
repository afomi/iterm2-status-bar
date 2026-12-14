import Foundation

/// Optional, off by default: Claude Code's own busy / idle report replaces iTerm's
/// "output arrived recently" guess on Claude rows. Toggled from the menu bar.
///
/// Claude Code writes one file per running session to `~/.claude/sessions/<pid>.json`,
/// with `status` of `busy`, `idle` or `shell`. The format is undocumented, so every field is
/// optional here, and a row with no matching file keeps the iTerm heuristic.
/// Grok and Codex publish no live status, so their rows are never touched.

let claudeSessionsURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".claude/sessions")

struct ClaudeSessionRecord: Decodable, Equatable {
    let pid: Int
    let status: String?
}

/// nil for a file that isn't a session record (the `.key` files share the folder).
func parseClaudeSession(_ data: Data) -> ClaudeSessionRecord? {
    try? JSONDecoder().decode(ClaudeSessionRecord.self, from: data)
}

/// `ps -o pid=,tty=` lines to [pid: "/dev/ttysNNN"]. Processes with no terminal (`??`) are dropped.
func parsePsTty(_ output: String) -> [Int: String] {
    var result: [Int: String] = [:]
    for line in output.split(separator: "\n") {
        let fields = line.split(separator: " ", omittingEmptySubsequences: true)
        guard fields.count == 2, let pid = Int(fields[0]), fields[1] != "??" else { continue }
        result[pid] = "/dev/" + fields[1]
    }
    return result
}

/// Each Claude row with a session on its tty takes `isProcessing` from that session's status.
/// Only `busy` counts as working; `idle` and `shell` do not.
func applyClaudeStatus(
    _ windows: [ITerm2Window],
    ttys: [Int: String],
    busyByTty: [String: Bool]
) -> [ITerm2Window] {
    windows.map { window in
        guard window.llm == "Claude",
              let tty = ttys[window.id],
              let busy = busyByTty[tty] else { return window }
        var updated = window
        updated.isProcessing = busy
        return updated
    }
}

/// Only touched from the refresh task, which never overlaps itself (`refreshInFlight`).
nonisolated(unsafe) private var loggedReadFailure = false

/// [tty: busy] for live Claude sessions, or nil when the folder can't be read.
/// Dead pids drop out because `ps -p` only prints live ones.
/// A session record is a few hundred bytes. A FIFO would block the read forever, and a huge
/// file would stall the refresh; either stops the sidebar updating, so both are skipped.
let maxSessionFileBytes = 64 * 1024

func isSmallRegularFile(_ url: URL) -> Bool {
    guard let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
          v.isRegularFile == true, let size = v.fileSize else { return false }
    return size <= maxSessionFileBytes
}

func fetchClaudeBusyByTty() -> [String: Bool]? {
    let files: [URL]
    do {
        files = try FileManager.default.contentsOfDirectory(
            at: claudeSessionsURL, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])
    } catch {
        if !loggedReadFailure { log("Claude status: can't read ~/.claude/sessions (\((error as NSError).code))") }
        loggedReadFailure = true
        return nil
    }
    loggedReadFailure = false
    let records = files
        .filter { $0.pathExtension == "json" && isSmallRegularFile($0) }
        .compactMap { (try? Data(contentsOf: $0)).flatMap(parseClaudeSession) }
    guard !records.isEmpty else { return [:] }
    let pids = records.map { String($0.pid) }.joined(separator: ",")
    let ttyByPid = parsePsTty(runProcess("/bin/ps", ["-o", "pid=,tty=", "-p", pids], timeout: processTimeout))
    var result: [String: Bool] = [:]
    for record in records {
        guard let tty = ttyByPid[record.pid] else { continue }
        result[tty] = record.status == "busy"
    }
    return result
}
