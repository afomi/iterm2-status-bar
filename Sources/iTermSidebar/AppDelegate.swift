import Cocoa

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var panels: [SidebarPanel] = []
    var statusItem: NSStatusItem!
    let store = WindowStore()
    var timer: Timer?
    var lastRefresh: Date = .distantPast
    private var toggleSidebarItem: NSMenuItem!
    private var tabsItem: NSMenuItem!
    private var sortItem: NSMenuItem!
    private var automationItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        log("applicationDidFinishLaunching screens=\(NSScreen.screens.count)")

        setupStatusItem()
        setupPanels()

        store.onRefresh = { [weak self] in
            self?.updatePanelVisibility()
            self?.updateMenu()
        }

        store.refresh()
        timer = Timer.scheduledTimer(timeInterval: 1, target: self, selector: #selector(tick), userInfo: nil, repeats: true)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    /// Polls every 1s while iTerm2 is frontmost, every 10s otherwise.
    @objc private func tick() {
        let interval: TimeInterval = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == iTermBundleID ? 1 : 10
        let now = Date()
        guard now.timeIntervalSince(lastRefresh) >= interval else { return }
        lastRefresh = now
        store.refresh()
    }

    @objc private func screensChanged() {
        panels.forEach { $0.setVisible(false) }
        setupPanels()
        updatePanelVisibility()
    }

    private func setupPanels() {
        let retired = panels
        panels = NSScreen.screens.map { screen in
            SidebarPanel(screen: screen, store: store)
        }
        retired.forEach { $0.setVisible(false) }
    }

    /// The only place panels are shown or hidden.
    private func updatePanelVisibility() {
        for p in panels {
            let show = showsSidebar(enabled: Prefs.sidebarEnabled, sessionsOnScreen: store.windows(onScreen: p.screen).count)
            guard show != p.panel.isVisible else { continue }
            p.setVisible(show)
        }
    }

    // MARK: Menu bar

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let btn = statusItem.button {
            let img = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
                NSColor.black.setFill()
                NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2)).fill()
                return true
            }
            img.isTemplate = true
            img.accessibilityDescription = "iTerm Sidebar"
            btn.image = img
        }

        let menu = NSMenu()
        automationItem = menuItem("Can't Read iTerm2: Open Automation Settings…", #selector(openAutomationSettings))
        menu.addItem(automationItem)
        toggleSidebarItem = menuItem("", #selector(toggleSidebar))
        tabsItem = menuItem("Tabs", #selector(toggleLayout))
        sortItem = menuItem("Sort by Attention", #selector(toggleSort))
        menu.addItem(toggleSidebarItem)
        menu.addItem(tabsItem)
        menu.addItem(sortItem)
        menu.addItem(.separator())
        menu.addItem(menuItem("Set Windows to \(standardColumns) Columns", #selector(setStandardColumns)))
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)
        statusItem.menu = menu
        updateMenu()
    }

    private func menuItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func updateMenu() {
        toggleSidebarItem.title = Prefs.sidebarEnabled ? "Hide Sidebar" : "Show Sidebar"
        tabsItem.state = Prefs.layout == .tabs ? .on : .off
        sortItem.state = store.sortOrder == .attention ? .on : .off
        automationItem.isHidden = !store.pollFailing
        statusItem.button?.appearsDisabled = store.pollFailing
    }

    /// A one-off action, not a setting: later manual resizes are left alone.
    @objc private func setStandardColumns() {
        Task {
            let result = await Task.detached(priority: .userInitiated) { setITermWindowColumns(standardColumns) }.value
            log(result.summary)
            store.refresh()
        }
    }

    @objc private func toggleSort() {
        store.setSort(store.sortOrder == .attention ? .project : .attention)
        updateMenu()
    }

    @objc private func toggleLayout() {
        Prefs.layout = Prefs.layout == .tabs ? .list : .tabs
        updateMenu()
        setupPanels()
        updatePanelVisibility()
    }

    @objc private func toggleSidebar() {
        Prefs.sidebarEnabled.toggle()
        updateMenu()
        updatePanelVisibility()
    }

    /// Shown when iTerm2 can't be polled. Allow iTermSidebar under iTerm2 there.
    @objc private func openAutomationSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
    }
}
