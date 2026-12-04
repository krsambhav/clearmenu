import AppKit
import ApplicationServices
import Carbon
import CoreText
import WebKit

struct Entry: Codable, Sendable {
    let id: String
    let name: String
    var icon: String? = nil
}

enum SystemItem: Int, CaseIterable {
    case battery = 0, bluetooth, clock, displays, keyboard, sound, wifi, mirroring, controlCenter

    var entry: Entry? {
        switch self {
        case .battery: Entry(id: "system:battery", name: "Battery")
        case .clock: Entry(id: "system:clock", name: "Clock")
        case .wifi: Entry(id: "system:wifi", name: "Wi-Fi")
        case .controlCenter: Entry(id: "system:control-center", name: "Control Center")
        default: nil
        }
    }

    static let entries = Dictionary(uniqueKeysWithValues: allCases.compactMap(\.entry).map { ($0.id, $0) })
}

struct Profile: Codable {
    var id: String
    var name: String
    var hidden: [String: String] = [:]
}

struct Preferences: Codable {
    var profiles = [Profile(id: "everyday", name: "Everyday"), Profile(id: "focus", name: "Focus")]
    var selected = "everyday"
    var hideNewItems: Bool?
    var hideLiveActivities: Bool?
    var knownMenuBarApps: Set<String>?

    var automaticallyHidesNewItems: Bool { hideNewItems ?? true }

    static let testBundleIDs: Set<String> = ["local.clearmenu.fixture", "local.clearmenu.integration"]

    mutating func removeTestApps() {
        knownMenuBarApps?.subtract(Self.testBundleIDs)
        for index in profiles.indices {
            for id in Self.testBundleIDs { profiles[index].hidden.removeValue(forKey: id) }
        }
    }

    func recordingDiscovery(_ entries: [Entry]) -> Preferences? {
        let known = knownMenuBarApps ?? Set(profiles.flatMap { $0.hidden.keys })
        let newApps = entries.filter { !known.contains($0.id) }
        guard knownMenuBarApps == nil || !newApps.isEmpty else { return nil }
        var updated = self
        updated.knownMenuBarApps = known.union(newApps.map(\.id))
        // Establish a baseline on first discovery, including after an upgrade.
        if knownMenuBarApps != nil && automaticallyHidesNewItems {
            for index in updated.profiles.indices {
                for app in newApps { updated.profiles[index].hidden[app.id] = app.name }
            }
        }
        return updated
    }
}

struct RunningApp: Sendable {
    let id: String
    let name: String
    let pid: pid_t

    func menuBarEntry() -> Entry? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.22)
        var extras: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, "AXExtrasMenuBar" as CFString, &extras) == .success,
              let extras, CFGetTypeID(extras) == AXUIElementGetTypeID() else { return nil }
        let bar = unsafeDowncast(extras, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(bar, 0.22)
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(bar, kAXChildrenAttribute as CFString, &children) == .success,
              let items = children as? [AXUIElement], !items.isEmpty else { return nil }
        return Entry(id: id, name: name)
    }
}

extension NSImage {
    func smallPNG() -> String? {
        let preview = NSImage(size: NSSize(width: 40, height: 40), flipped: false) { rect in
            self.draw(in: rect)
            return true
        }
        guard let tiff = preview.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return nil }
        return "data:image/png;base64," + png.base64EncodedString()
    }
}

@MainActor final class Visibility {
    private var current: Any?
    private var pending: Any?
    private var generation = 0

    func apply(allowed: Set<String>?, systemItems: [SystemItem] = SystemItem.allCases, completion: @escaping @MainActor (String?) -> Void) {
        generation += 1
        let token = generation
        CMClearVisibility(pending)
        pending = nil
        guard let allowed else {
            CMClearVisibility(current)
            current = nil
            completion(nil)
            return
        }
        pending = CMApplyVisibility(allowed.sorted(), systemItems.map { NSNumber(value: $0.rawValue) }) { @Sendable [weak self] error in
            let failure = error?.localizedDescription
            Task { @MainActor in self?.finish(token, failure, completion) }
        }
        if pending == nil {
            finish(token, "The macOS menu bar control is unavailable.", completion)
        } else {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard let self, self.pending != nil else { return }
                self.finish(token, "macOS did not respond. Try again.", completion)
            }
        }
    }

    private func finish(_ token: Int, _ failure: String?, _ completion: (String?) -> Void) {
        guard token == generation else { return }
        generation += 1
        if failure == nil {
            CMClearVisibility(current)
            current = pending
        } else {
            CMClearVisibility(pending)
        }
        pending = nil
        completion(failure)
    }
}

@MainActor final class App: NSObject, NSApplicationDelegate, WKScriptMessageHandler, WKNavigationDelegate {
    private let ownID = Bundle.main.bundleIdentifier ?? "local.clearmenu"
    private let visibility = Visibility()
    private var saved = Preferences()
    private var entries: [String: Entry] = [:]
    private var statusItem: NSStatusItem!
    private let statusPopover = NSPopover()
    private var popoverLayout: NSTextField?
    private var popoverReveal: NSButton?
    private var hotkey: EventHotKeyRef?
    private var eventHandler: EventHandlerRef?
    private var window: NSWindow?
    private var webView: WKWebView?
    private var resourceRoot: URL?
    private var ready = false
    private var scanning = false
    private var applying = false
    private var pendingToggle: (id: String, hidden: Bool)?
    private var error: String?
    private var retryRequest: (Preferences, Date?)?
    private var revealUntil: Date?
    private let liveActivities = LiveActivityMonitor()
    private var activityPaused = false
    private var activityUsesNativeHiding = false
    private var nativeHidingUnavailable = false
    private let nativeMenuBar = NativeMenuBar()
    #if CLEARMENU_TEST
    private var testLiveActivity = false
    #endif

    private func shouldPause(for preferences: Preferences) -> Bool {
        guard preferences.hideLiveActivities != true else { return false }
        #if CLEARMENU_TEST
        return testLiveActivity
        #else
        return liveActivities.loading || liveActivities.active
        #endif
    }

    private func synchronizeLiveActivities() {
        guard !applying, activityPaused != shouldPause(for: saved) else { return }
        apply(saved, reveal: revealUntil)
    }
    // A replacement process needs a fresh assertion even when its bundle ID is unchanged.
    private var lastRunning: Set<pid_t> = []
    private var lastTrusted = AXIsProcessTrusted()
    private var timer: Timer?
    private var scanTicker = 0
    private var active: Profile { saved.profiles.first { $0.id == saved.selected } ?? saved.profiles[0] }

    private var apps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { !$0.isTerminated && $0.bundleIdentifier != nil }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let data = UserDefaults.standard.data(forKey: "profiles-v1"),
           let existing = try? JSONDecoder().decode(Preferences.self, from: data),
           !existing.profiles.isEmpty,
           existing.profiles.contains(where: { $0.id == existing.selected }) {
            saved = existing
            #if !CLEARMENU_TEST
            saved.removeTestApps()
            #endif
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: "ClearMenu")
        statusItem.button?.setAccessibilityLabel("ClearMenu")
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusClick(_:))
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        configureStatusPopover()
        registerShortcut()
        lastRunning = Set(apps.map(\.processIdentifier))
        #if !CLEARMENU_TEST
        liveActivities.onChange = { [weak self] in self?.synchronizeLiveActivities() }
        liveActivities.start {
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.MenuBarAgent").first?.processIdentifier
        }
        #endif
        apply(saved, reveal: nil)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        showWindow()
        #if CLEARMENU_TEST
        Task { await integrationTest() }
        #endif
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        liveActivities.stop()
        #if !CLEARMENU_TEST
        do { try nativeMenuBar.restoreOnQuit() }
        catch { NSLog("ClearMenu will retry restoring menu bar switches on next launch: %@", error.localizedDescription) }
        #endif
        if let hotkey { UnregisterEventHotKey(hotkey) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
        visibility.apply(allowed: nil) { _ in }
    }

    private func registerShortcut() {
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            let app = Unmanaged<App>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in app.showWindow(search: true) }
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        guard installed == noErr else { return }
        RegisterEventHotKey(UInt32(kVK_ANSI_M), UInt32(cmdKey | optionKey), EventHotKeyID(signature: 0x434c4d4e, id: 1), GetApplicationEventTarget(), 0, &hotkey)
    }

    @objc private func statusClick(_ sender: NSStatusBarButton) {
        if statusPopover.isShown {
            statusPopover.performClose(nil)
            return
        }
        statusPopover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        updateStatusPopover()
        NSApp.activate()
        statusPopover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        statusPopover.contentViewController?.view.window?.makeKey()
    }

    private func configureStatusPopover() {
        if let fontURL = Bundle.main.resourceURL?.appendingPathComponent("Web/fonts/PlusJakartaSans.ttf") {
            CTFontManagerRegisterFontsForURL(fontURL as CFURL, .process, nil)
        }
        let title = NSTextField(labelWithString: "ClearMenu")
        title.font = NSFont(name: "PlusJakartaSans-Bold", size: 16) ?? .boldSystemFont(ofSize: 16)
        let layout = NSTextField(wrappingLabelWithString: "")
        layout.font = NSFont(name: "PlusJakartaSans-Regular", size: 12) ?? .systemFont(ofSize: 12)
        layout.textColor = .secondaryLabelColor
        layout.maximumNumberOfLines = 2
        popoverLayout = layout

        let open = NSButton(title: "Open ClearMenu", target: self, action: #selector(openWindow))
        open.bezelStyle = .rounded
        open.keyEquivalent = "\r"
        let revealButton = NSButton(title: "Reveal for 15 seconds", target: self, action: #selector(togglePopoverReveal))
        revealButton.bezelStyle = .rounded
        popoverReveal = revealButton
        let quitButton = NSButton(title: "Quit", target: self, action: #selector(quit))
        quitButton.bezelStyle = .rounded
        for button in [open, revealButton, quitButton] {
            button.font = NSFont(name: "PlusJakartaSans-Regular", size: 13) ?? .systemFont(ofSize: 13)
            button.controlSize = .large
        }

        let actions = NSStackView(views: [revealButton, quitButton])
        actions.spacing = 8
        let separator = NSBox()
        separator.boxType = .separator
        let content = NSStackView(views: [title, layout, separator, open, actions])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        content.setCustomSpacing(12, after: layout)
        content.translatesAutoresizingMaskIntoConstraints = false

        let controller = NSViewController()
        controller.view = NSView(frame: NSRect(x: 0, y: 0, width: 254, height: 158))
        controller.view.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor, constant: -16),
            content.centerYAnchor.constraint(equalTo: controller.view.centerYAnchor),
            separator.widthAnchor.constraint(equalTo: content.widthAnchor),
            open.widthAnchor.constraint(equalTo: content.widthAnchor),
            layout.widthAnchor.constraint(equalTo: content.widthAnchor),
        ])
        statusPopover.contentViewController = controller
        statusPopover.contentSize = controller.view.frame.size
        statusPopover.behavior = .transient
    }

    private func updateStatusPopover() {
        let count = active.hidden.count
        popoverLayout?.stringValue = "\(active.name) · \(count) hidden"
        popoverReveal?.title = revealUntil == nil ? "Reveal for 15 seconds" : "Restore layout"
        popoverReveal?.isEnabled = !applying && (count > 0 || revealUntil != nil)
    }

    @objc private func togglePopoverReveal() {
        if revealUntil == nil { reveal() }
        else { apply(saved, reveal: nil) }
    }

    @objc private func openWindow() {
        // Let menu bar event tracking finish before asking macOS to activate the app.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.showWindow()
            guard !NSApp.isActive else { return }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.createsNewApplicationInstance = false
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func reveal() { apply(saved, reveal: Date().addingTimeInterval(15)) }

    private func showWindow(search: Bool = false) {
        statusPopover.close()
        if window == nil {
            let config = WKWebViewConfiguration()
            config.userContentController.add(self, name: "clearMenu")
            let web = WKWebView(frame: .zero, configuration: config)
            web.navigationDelegate = self
            let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 660),
                                 styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                                 backing: .buffered, defer: false)
            panel.title = "ClearMenu"
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.isMovableByWindowBackground = true
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior.insert(.moveToActiveSpace)
            panel.minSize = NSSize(width: 420, height: 510)
            panel.contentView = web
            panel.center()
            webView = web
            window = panel
            if let root = Bundle.main.resourceURL?.appendingPathComponent("Web") {
                resourceRoot = root
                web.loadFileURL(root.appendingPathComponent("index.html"), allowingReadAccessTo: root)
            }
        }
        if NSApp.isHidden { NSApp.unhide(nil) }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
        if search { webView?.evaluateJavaScript("window.dispatchEvent(new Event('clearmenu-search'))") }
        scan()
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        let requested = action.request.url
        let index = resourceRoot?.appendingPathComponent("index.html")
        let isBundledPage = requested?.isFileURL == true && requested?.standardizedFileURL.path == index?.standardizedFileURL.path
        decisionHandler(isBundledPage ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        NSLog("ClearMenu could not load its interface: %@", error.localizedDescription)
    }

    private func tick() {
        synchronizeLiveActivities()
        let running = Set(apps.map(\.processIdentifier))
        let trusted = AXIsProcessTrusted()
        let rosterChanged = running != lastRunning
        if !applying {
            if let date = revealUntil, date <= Date() {
                // If restoration fails, remain in the fully visible state and surface the error.
                revealUntil = nil
                apply(saved, reveal: nil)
            } else if rosterChanged && revealUntil == nil && !active.hidden.isEmpty {
                apply(saved, reveal: nil)
            }
            lastRunning = running
        }
        scanTicker = (scanTicker + 1) % 5
        if trusted != lastTrusted || (trusted && (rosterChanged || scanTicker == 0)) {
            lastTrusted = trusted
            scan(announce: false)
            publish()
        }
    }

    private func scan(announce: Bool = true) {
        guard AXIsProcessTrusted(), !scanning else { publish(); return }
        scanning = true
        if announce { publish() }
        let candidates = apps.compactMap { app -> RunningApp? in
            guard let id = app.bundleIdentifier, id != ownID, !Preferences.testBundleIDs.contains(id),
                  !["com.apple.MenuBarAgent", "com.apple.controlcenter", "com.apple.TextInputMenuAgent", "com.apple.systemuiserver"].contains(id) else { return nil }
            return RunningApp(id: id, name: app.localizedName ?? id, pid: app.processIdentifier)
        }
        Task {
            let discovered = await withTaskGroup(of: Entry?.self, returning: [Entry].self) { group in
                for candidate in candidates {
                    group.addTask { candidate.menuBarEntry() }
                }
                var results: [Entry] = []
                for await entry in group { if let entry { results.append(entry) } }
                return results
            }
            let running = apps
            var next: [String: Entry] = [:]
            // Preserve known owners while an assertion has removed their AX extras.
            let hidden = Set(active.hidden.keys)
            for entry in entries.values where hidden.contains(entry.id) && running.contains(where: { $0.bundleIdentifier == entry.id }) {
                next[entry.id] = entry
            }
            for var entry in discovered {
                if let existing = entries[entry.id]?.icon {
                    entry.icon = existing
                } else if let icon = running.first(where: { $0.bundleIdentifier == entry.id })?.icon {
                    entry.icon = icon.smallPNG()
                }
                next[entry.id] = entry
            }
            entries = next
            scanning = false
            if !applying, retryRequest == nil, let proposed = saved.recordingDiscovery(discovered) {
                if proposed.profiles.first(where: { $0.id == proposed.selected })?.hidden == active.hidden {
                    save(proposed)
                    publish()
                } else {
                    apply(proposed, reveal: revealUntil)
                }
            } else {
                publish()
            }
        }
    }

    private func save(_ preferences: Preferences) {
        saved = preferences
        if let data = try? JSONEncoder().encode(preferences) {
            UserDefaults.standard.set(data, forKey: "profiles-v1")
        }
    }

    private func apply(_ proposed: Preferences, reveal date: Date?, toggling id: String? = nil) {
        guard !applying else { return }
        let hidden = proposed.profiles.first { $0.id == proposed.selected }?.hidden ?? [:]
        let running = Set(apps.compactMap(\.bundleIdentifier)).union([ownID])
        let targets = Set(hidden.keys).intersection(running).subtracting([ownID])
        let systemItems = SystemItem.allCases.filter { item in
            item.entry.map { hidden[$0.id] == nil } ?? true
        }
        let shouldRestrict = !targets.isEmpty || systemItems.count < SystemItem.allCases.count
        let pause = shouldPause(for: proposed)
        let allowed = date == nil && shouldRestrict && !pause ? running.subtracting(targets) : nil
        applying = true
        pendingToggle = id.map { ($0, hidden[$0] != nil) }
        retryRequest = nil
        error = nil
        nativeHidingUnavailable = false
        activityUsesNativeHiding = false
        publish()
        Task { [self] in
            #if !CLEARMENU_TEST
            do {
                let nativeTargets = pause && date == nil ? targets : []
                try await nativeMenuBar.apply(hiding: nativeTargets)
                activityUsesNativeHiding = !nativeTargets.isEmpty
            } catch {
                if pause && date == nil {
                    nativeHidingUnavailable = !targets.isEmpty
                } else {
                    applying = false
                    pendingToggle = nil
                    self.error = "Couldn’t restore macOS menu bar switches. Check Full Disk Access and retry."
                    retryRequest = (proposed, date)
                    publish()
                    return
                }
            }
            #endif
            visibility.apply(allowed: allowed, systemItems: systemItems) { [weak self] failure in
                guard let self else { return }
                self.applying = false
                self.pendingToggle = nil
                self.error = failure
                if failure != nil {
                    self.retryRequest = (proposed, date)
                } else {
                    self.revealUntil = date
                    self.activityPaused = pause
                    self.save(proposed)
                }
                self.publish()
            }
        }
    }

    #if CLEARMENU_TEST
    private func integrationTest() async {
        func require(_ check: Bool, _ message: String) {
            if !check {
                print("FAIL: \(message)")
                exit(1)
            }
            print("PASS: \(message)")
        }

        func waitFor(_ message: String, condition: @MainActor () async throws -> Bool) async {
            for _ in 0..<150 {
                if (try? await condition()) == true {
                    require(true, message)
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            require(false, message)
        }

        func evaluate(_ script: String) async throws -> Any? {
            try await webView?.evaluateJavaScript(script)
        }

        await waitFor("bundled WKWebView sends ready") { ready }
        await waitFor("native state renders in bundled UI") {
            (try await evaluate("document.querySelector('.summary-text h2').textContent") as? String) == self.active.name
        }
        let existingWindow = window
        let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
        require(finder?.activate(options: [.activateAllWindows]) == true, "Finder can take foreground")
        await waitFor("Finder is in the foreground while ClearMenu remains open") {
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
                && self.window?.isVisible == true
        }
        window?.close()
        statusItem.button?.performClick(nil)
        await waitFor("status click shows the native popover") { self.statusPopover.isShown }
        require(window?.isVisible == false, "status click leaves the main window closed")
        statusItem.button?.performClick(nil)
        await waitFor("clicking the icon again dismisses the popover") { !self.statusPopover.isShown }
        statusItem.button?.performClick(nil)
        guard let open = (statusPopover.contentViewController?.view.subviews.first as? NSStackView)?.views.compactMap({ $0 as? NSButton }).first else {
            require(false, "popover provides an Open button")
            return
        }
        open.performClick(nil)
        await waitFor("Open dismisses the popover and focuses the existing ClearMenu window") {
            !self.statusPopover.isShown &&
            self.window === existingWindow && self.window?.isKeyWindow == true
                && NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid()
        }
        require(CMAssessmentAvailable(), "macOS visibility API available")
        let oldData = Data(#"{"profiles":[{"id":"everyday","name":"Everyday","hidden":{}}],"selected":"everyday"}"#.utf8)
        let previous = try? JSONDecoder().decode(Preferences.self, from: oldData)
        require(previous?.automaticallyHidesNewItems == true, "existing preferences default to hiding new items")
        let permitted = ["bundle": ["_0": "local.test.permitted"]]
        let denied = ["bundle": ["_0": "local.test.denied"]]
        let unknown = ["unknown": true]
        let initialRows: [Any] = [permitted, ["isAllowed": true, "custom": 72], denied, ["isAllowed": false], unknown, "untouched"]
        let initialData = try! PropertyListSerialization.data(fromPropertyList: initialRows, format: .binary, options: 0)
        let (appliedData, owned) = try! NativeMenuBar.update(initialData, previous: [], desired: ["local.test.permitted", "local.test.denied", "local.test.new"])
        require(owned == ["local.test.permitted", "local.test.new"], "native hiding leaves previously disabled apps outside its journal")
        let (restored, remaining) = try! NativeMenuBar.update(appliedData, previous: owned, desired: [])
        let restoredRows = try! PropertyListSerialization.propertyList(from: restored, format: nil) as! [Any]
        require(remaining.isEmpty && (restoredRows[1] as? [String: Any])?["isAllowed"] as? Bool == true
            && (restoredRows[3] as? [String: Any])?["isAllowed"] as? Bool == false
            && restoredRows[5] as? String == "untouched", "native restoration preserves other apps and metadata")
        var activityLog = LiveActivities()
        let started = LiveActivityEvent(eventMessage: LiveActivities.start + "AABBCCDD", timestamp: "2026-12-03 12:00:00.000000+0000", processID: 1)
        let ended = LiveActivityEvent(eventMessage: LiveActivities.stop[1] + "AABBCCDD", timestamp: "2026-12-03 12:01:00.000000+0000", processID: 1)
        let checkDate = ISO8601DateFormatter().date(from: "2026-12-03T12:02:00Z") ?? Date.distantFuture
        activityLog.read(started)
        require(activityLog.hasActive(now: checkDate), "Live Activity log start is recognized")
        activityLog.read(ended)
        activityLog.read(started)
        require(!activityLog.hasActive(now: checkDate), "Live Activity end wins over older replayed events")
        let existing = Entry(id: "local.example.existing", name: "Existing")
        let newcomer = Entry(id: "local.example.new", name: "New")
        let baseline = Preferences().recordingDiscovery([existing])
        require(baseline?.profiles.allSatisfy { $0.hidden.isEmpty } == true, "first discovery preserves existing icons")
        let updated = baseline?.recordingDiscovery([existing, newcomer])
        require(updated?.profiles.allSatisfy { $0.hidden[newcomer.id] != nil && $0.hidden[existing.id] == nil } == true, "new apps hide in every layout")
        require(updated?.recordingDiscovery([newcomer]) == nil, "returning apps keep their prior visibility")
        var disabled = baseline ?? Preferences()
        disabled.hideNewItems = false
        let visibleNewcomer = disabled.recordingDiscovery([newcomer])
        require(visibleNewcomer?.profiles.allSatisfy { $0.hidden.isEmpty } == true && visibleNewcomer?.knownMenuBarApps?.contains(newcomer.id) == true, "disabled auto-hide remembers new apps without hiding them")
        await waitFor("Wi-Fi system control appears in the bundled UI") {
            (try await evaluate("!!document.querySelector('[aria-label=\"Show Wi-Fi in menu bar\"]')") as? Bool) == true
        }
        _ = try? await evaluate("document.querySelector('[aria-label=\"Show Wi-Fi in menu bar\"]').click()")
        await waitFor("macOS accepts system-item-only hide") {
            self.active.hidden["system:wifi"] != nil && !self.applying && self.error == nil
        }
        _ = try? await evaluate("document.querySelector('[aria-label=\"Show Wi-Fi in menu bar\"]').click()")
        await waitFor("system control restores the original layout") {
            self.active.hidden["system:wifi"] == nil && !self.applying && self.error == nil
        }
        let fixtureID = "local.clearmenu.fixture"
        await waitFor("native status-item fixture running") {
            self.apps.contains { $0.bundleIdentifier == fixtureID }
        }
        entries[fixtureID] = Entry(id: fixtureID, name: "ClearMenu Test Fixture")
        publish()
        await waitFor("fixture appears in production UI") {
            (try await evaluate("!!document.querySelector('[aria-label=\"Show ClearMenu Test Fixture in menu bar\"]')") as? Bool) == true
        }
        _ = try? await evaluate("document.querySelector('[aria-label=\"Show ClearMenu Test Fixture in menu bar\"]').click()")
        await waitFor("native macOS assertion accepted and hidden choice committed") {
            self.active.hidden[fixtureID] != nil && !self.applying
        }
        await waitFor("UI reflects acknowledged hide") {
            (try await evaluate("document.querySelector('[aria-label=\"Show ClearMenu Test Fixture in menu bar\"]').getAttribute('aria-checked')") as? String) == "false"
        }
        testLiveActivity = true
        synchronizeLiveActivities()
        await waitFor("an active Live Activity pauses hiding by default") { self.activityPaused && !self.applying }
        await waitFor("Live Activity switch is ready in the UI") {
            (try await evaluate("document.getElementById('hide-live-activities').disabled") as? Bool) == false
        }
        _ = try? await evaluate("document.getElementById('hide-live-activities').click()")
        await waitFor("opting in restores hiding during a Live Activity") {
            self.saved.hideLiveActivities == true && !self.activityPaused && !self.applying
        }
        await waitFor("Live Activity switch is ready in the UI") {
            (try await evaluate("document.getElementById('hide-live-activities').disabled") as? Bool) == false
        }
        _ = try? await evaluate("document.getElementById('hide-live-activities').click()")
        await waitFor("turning the toggle off protects the Live Activity again") {
            self.saved.hideLiveActivities == false && self.activityPaused && !self.applying
        }
        testLiveActivity = false
        synchronizeLiveActivities()
        await waitFor("ending the activity restores the saved layout") { !self.activityPaused && !self.applying && self.error == nil }
        _ = try? await evaluate("Array.from(document.querySelectorAll('button')).find(el => el.textContent === 'Reveal all').click()")
        await waitFor("temporary reveal releases the assertion") { self.revealUntil != nil && !self.applying }
        revealUntil = Date().addingTimeInterval(-1)
        tick()
        await waitFor("expired reveal reapplies the saved layout") { self.revealUntil == nil && !self.applying && self.error == nil }
        _ = try? await evaluate("Array.from(document.querySelectorAll('button')).find(el => el.textContent === 'Focus').click()")
        await waitFor("switching layout releases the hidden-app assertion") { self.active.id == "focus" && self.active.hidden.isEmpty && !self.applying }
        require(UserDefaults.standard.synchronize(), "persist preferences to disk")
        let stored = UserDefaults.standard.data(forKey: "profiles-v1")
        let decoded = stored.flatMap { try? JSONDecoder().decode(Preferences.self, from: $0) }
        require(decoded?.selected == "focus" && decoded?.profiles.first?.hidden[fixtureID] != nil, "both layouts persisted with separate visibility")
        print("PASS: native integration complete")
        NSApp.terminate(nil)
    }
    #endif

    private func supplementalEntry(for id: String) -> Entry? {
        // System Settings tracks this helper even though it does not expose
        // AXExtrasMenuBar under its own process.
        guard id == "com.openai.sky.CUAService",
              apps.contains(where: { $0.bundleIdentifier == id }) else { return nil }
        return Entry(id: id, name: "Codex Computer Use")
    }

    private func publish() {
        if statusPopover.isShown { updateStatusPopover() }
        guard ready else { return }
        var roster = entries.merging(SystemItem.entries) { app, _ in app }
        if let helper = supplementalEntry(for: "com.openai.sky.CUAService"), roster[helper.id] == nil {
            roster[helper.id] = helper
        }
        for (id, name) in active.hidden where roster[id] == nil { roster[id] = Entry(id: id, name: name) }
        let snapshot: [String: Any] = [
            "items": roster.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map {
                ["id": $0.id, "name": $0.name, "icon": $0.icon ?? "", "hidden": active.hidden[$0.id] != nil]
            },
            "profiles": saved.profiles.map { ["id": $0.id, "name": $0.name, "count": $0.hidden.count] },
            "selected": saved.selected, "trusted": AXIsProcessTrusted(), "available": CMAssessmentAvailable(),
            "busy": applying, "scanning": scanning, "error": error ?? "",
            "pendingToggle": pendingToggle.map { ["id": $0.id, "hidden": $0.hidden] as [String: Any] } ?? [:],
            "revealUntil": revealUntil.map { $0.timeIntervalSince1970 * 1000 } ?? 0,
            "shortcut": hotkey != nil,
            "hideNewItems": saved.automaticallyHidesNewItems,
            "hideLiveActivities": saved.hideLiveActivities ?? false,
            "activityPaused": activityPaused && !active.hidden.isEmpty,
            "activityUsesNativeHiding": activityUsesNativeHiding,
            "nativeHidingUnavailable": nativeHidingUnavailable,
        ]
        webView?.callAsyncJavaScript("window.clearMenuUpdate(state)", arguments: ["state": snapshot], in: nil, in: .page) { result in
            if case let .failure(error) = result {
                NSLog("ClearMenu state delivery failed: %@", error.localizedDescription)
            }
        }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let page = message.frameInfo.request.url?.standardizedFileURL.path
        let expected = resourceRoot?.appendingPathComponent("index.html").standardizedFileURL.path
        guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.isFileURL == true, page == expected,
              let body = message.body as? [String: Any], let action = body["action"] as? String else { return }
        switch action {
        case "ready":
            ready = true
            publish()
        case "scan": scan()
        case "hideLiveActivities":
            guard let enabled = body["enabled"] as? Bool else { return }
            var proposed = saved
            proposed.hideLiveActivities = enabled
            apply(proposed, reveal: revealUntil)
        case "hideNewItems":
            guard !applying, let enabled = body["enabled"] as? Bool else { return }
            var proposed = saved
            proposed.hideNewItems = enabled
            save(proposed)
            // Keep any retry for a prior visibility change in sync with this preference.
            if var request = retryRequest {
                if !enabled && request.0.knownMenuBarApps != saved.knownMenuBarApps {
                    retryRequest = nil
                    error = nil
                } else {
                    request.0.hideNewItems = enabled
                    retryRequest = request
                }
            }
            publish()
        case "permission":
            if !AXIsProcessTrusted(),
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        case "reveal": reveal()
        case "endReveal": apply(saved, reveal: nil)
        case "retryNativeHiding": apply(saved, reveal: revealUntil)
        case "fullDiskAccess":
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                NSWorkspace.shared.open(url)
            }
        case "retry":
            if let (proposed, date) = retryRequest {
                apply(proposed, reveal: date.flatMap { $0 > Date() ? $0 : nil })
            }
        case "select":
            guard let id = body["id"] as? String, saved.profiles.contains(where: { $0.id == id }) else { return }
            var proposed = saved
            proposed.selected = id
            apply(proposed, reveal: nil)
        case "create":
            guard let name = (body["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty, name.count <= 32, saved.profiles.count < 20,
                  !saved.profiles.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return }
            var proposed = saved
            var profile = active
            profile.id = UUID().uuidString
            profile.name = name
            proposed.profiles.append(profile)
            proposed.selected = profile.id
            apply(proposed, reveal: nil)
        case "delete":
            guard let id = body["id"] as? String, id != "everyday", saved.profiles.contains(where: { $0.id == id }) else { return }
            var proposed = saved
            proposed.profiles.removeAll { $0.id == id }
            if proposed.selected == id { proposed.selected = "everyday" }
            apply(proposed, reveal: nil)
        case "toggle":
            guard let id = body["id"] as? String, id != ownID,
                  let name = (entries[id] ?? SystemItem.entries[id] ?? supplementalEntry(for: id))?.name ?? active.hidden[id],
                  let index = saved.profiles.firstIndex(where: { $0.id == saved.selected }) else { return }
            var proposed = saved
            if proposed.profiles[index].hidden.removeValue(forKey: id) == nil {
                proposed.profiles[index].hidden[id] = name
            }
            apply(proposed, reveal: revealUntil, toggling: id)
        default: break
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = App()
app.delegate = delegate
app.run()
