import Cocoa

/// Brings iTerm2 windows forward when their rows are clicked, and tells a poll whether the focus
/// it read can be trusted.
///
/// Clicks get their own serial queue, so they run in order and never wait behind a poll on
/// `AppleScriptRunner`. iTerm2 answers their Apple events between the poll's own.
@MainActor
final class WindowRaiser {
    static let shared = WindowRaiser()

    struct Mark: Equatable, Sendable {
        fileprivate let clicks: Int
        fileprivate let raises: Int
        fileprivate let idle: Bool
    }

    private let queue = DispatchQueue(label: "studio.civic.iterm-sidebar.raise", qos: .userInteractive)
    private let send: @Sendable (Int) -> Void
    private var clicks = 0
    private var raises = 0
    private var finished = 0
    private var lastClicked: Int?  // nil when the latest request was to open a window

    init(send: @escaping @Sendable (Int) -> Void = sendRaise) {
        self.send = send
    }

    func click(_ windowId: Int) {
        clicks += 1
        lastClicked = windowId
        raise(windowId)
    }

    /// Call before opening a window. From here on, the new window is the latest request.
    func willOpenWindow() -> Mark {
        lastClicked = nil
        return mark()
    }

    /// Opening a window goes through the AppleScript queue, so it can finish after a later click
    /// and take the focus. Give it back to that row, unless another window is being opened since.
    func restoreClick(since mark: Mark) {
        guard clicks != mark.clicks, let lastClicked else { return }
        raise(lastClicked)
    }

    func mark() -> Mark { Mark(clicks: clicks, raises: raises, idle: finished == raises) }

    /// False when a raise was pending at `mark` or requested since: the focus read in between may
    /// be from before it. A raise counts as finished even if it fails, so the next poll corrects it.
    func focusIsSettled(since mark: Mark) -> Bool {
        mark.idle && raises == mark.raises
    }

    private func raise(_ windowId: Int) {
        raises += 1
        queue.async { [send] in
            send(windowId)
            Task { @MainActor in self.finished += 1 }
        }
    }
}

/// Blocks until iTerm2 has answered; keep off the main thread.
@Sendable
func sendRaise(_ windowId: Int) {
    // Addressing an app that has quit fails; a row can outlive iTerm2 by one poll.
    guard isITermRunning else { return }
    guard let events = raiseWindowEvents(windowId) else {
        log("raise: could not build the Apple events")
        return
    }
    deliverInOrder(events) { event in
        let reply = try event.sendEvent(options: [.waitForReply], timeout: TimeInterval(appleEventTimeoutSeconds))
        // iTerm2's own refusal (the window just closed, say) arrives in the reply, not as a throw.
        return reply.paramDescriptor(forKeyword: fourCharCode("errn"))?.int32Value ?? 0
    }
}

/// Stops at the first failure: if `activate` timed out, `select` would only hold later clicks longer.
func deliverInOrder(_ events: [NSAppleEventDescriptor], send: (NSAppleEventDescriptor) throws -> Int32) {
    for event in events {
        do {
            let code = try send(event)
            guard code == 0 else {
                log("raise: iTerm2 error \(code)")
                return
            }
        } catch {
            log("raise: Apple event error \((error as NSError).code)")
            return
        }
    }
}

/// `activate`, then `select window id <windowId>`, as iTerm2's scripting dictionary codes them.
func raiseWindowEvents(_ windowId: Int) -> [NSAppleEventDescriptor]? {
    func event(_ eventClass: String, _ eventID: String) -> NSAppleEventDescriptor {
        NSAppleEventDescriptor(
            eventClass: fourCharCode(eventClass),
            eventID: fourCharCode(eventID),
            targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: iTermBundleID),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
    }
    let window = NSAppleEventDescriptor.record()
    window.setDescriptor(NSAppleEventDescriptor(typeCode: fourCharCode("cwin")), forKeyword: fourCharCode("want"))
    window.setDescriptor(NSAppleEventDescriptor(enumCode: fourCharCode("ID  ")), forKeyword: fourCharCode("form"))
    window.setDescriptor(NSAppleEventDescriptor(int32: Int32(windowId)), forKeyword: fourCharCode("seld"))
    window.setDescriptor(NSAppleEventDescriptor.null(), forKeyword: fourCharCode("from"))
    guard let specifier = window.coerce(toDescriptorType: fourCharCode("obj ")) else { return nil }

    let select = event("Itrm", "slct")
    select.setParam(specifier, forKeyword: fourCharCode("----"))
    return [event("misc", "actv"), select]
}

func fourCharCode(_ code: String) -> FourCharCode {
    code.utf8.reduce(0) { $0 << 8 | FourCharCode($1) }
}
