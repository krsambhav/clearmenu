#if !CLEARMENU_TEST
import Sparkle
#endif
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

    static let nativelyHideable: [SystemItem] = [.battery, .wifi]

    var controlCenterKey: String? {
        switch self {
        case .battery: "Battery"
        case .wifi: "WiFi"
        default: nil
        }
    }

    static let entries = Dictionary(uniqueKeysWithValues: allCases.compactMap(\.entry).map { ($0.id, $0) })
}

struct Preferences: Codable {
    var hidden: [String: String] = [:]

    static func migrate(_ data: Data) -> Preferences? {
        struct Legacy: Decodable {
            struct Profile: Decodable {
                let id: String
                let hidden: [String: String]
            }
            let profiles: [Profile]
            let selected: String
            let hideNewItems: Bool?
            let hideLiveActivities: Bool?
            let knownMenuBarApps: Set<String>?
        }
        guard let old = try? JSONDecoder().decode(Legacy.self, from: data),
              let active = old.profiles.first(where: { $0.id == old.selected }) ?? old.profiles.first else { return nil }
        return Preferences(hidden: active.hidden, hideNewItems: old.hideNewItems,
                           hideLiveActivities: old.hideLiveActivities, knownMenuBarApps: old.knownMenuBarApps)
    }

    var hideNewItems: Bool?
    var hideLiveActivities: Bool?
    var knownMenuBarApps: Set<String>?

    var automaticallyHidesNewItems: Bool { hideNewItems ?? true }

    static let testBundleIDs: Set<String> = ["local.clearmenu.fixture", "local.clearmenu.integration"]

    mutating func removeTestApps() {
        knownMenuBarApps?.subtract(Self.testBundleIDs)
        for id in Self.testBundleIDs { hidden.removeValue(forKey: id) }
    }

    func recordingDiscovery(_ entries: [Entry]) -> Preferences? {
        let known = knownMenuBarApps ?? Set(hidden.keys)
        let newApps = entries.filter { !known.contains($0.id) }
        guard knownMenuBarApps == nil || !newApps.isEmpty else { return nil }
        var updated = self
        updated.knownMenuBarApps = known.union(newApps.map(\.id))
        // Establish a baseline on first discovery, including after an upgrade.
        if knownMenuBarApps != nil && automaticallyHidesNewItems {
            for app in newApps { updated.hidden[app.id] = app.name }
        }
        return updated
    }
}

struct RunningApp: Sendable {
    let id: String
    let name: String
    let pid: pid_t

    func menuBarEntry() -> Entry? {
        guard let items = menuItems(), !items.isEmpty else { return nil }
        return Entry(id: id, name: name)
    }

    private func menuItems() -> [AXUIElement]? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.22)
        var extras: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, "AXExtrasMenuBar" as CFString, &extras) == .success,
              let extras, CFGetTypeID(extras) == AXUIElementGetTypeID() else { return nil }
        let bar = unsafeDowncast(extras, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(bar, 0.22)
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(bar, kAXChildrenAttribute as CFString, &children) == .success,
              let items = children as? [AXUIElement] else { return nil }
        return items
    }

    // Hidden extras can keep reporting their last frame. Check which process
    // actually owns the item at its center, without capturing the screen.
    func iconIsVisible() -> Bool? {
        guard let items = menuItems() else { return nil }
        let desktop = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(desktop, 0.2)
        var measured = items.isEmpty
        for item in items {
            AXUIElementSetMessagingTimeout(item, 0.2)
            var position: CFTypeRef?
            var size: CFTypeRef?
            var origin = CGPoint.zero
            var extent = CGSize.zero
            guard AXUIElementCopyAttributeValue(item, kAXPositionAttribute as CFString, &position) == .success,
                  AXUIElementCopyAttributeValue(item, kAXSizeAttribute as CFString, &size) == .success,
                  let position, let size, CFGetTypeID(position) == AXValueGetTypeID(),
                  CFGetTypeID(size) == AXValueGetTypeID(),
                  AXValueGetValue(position as! AXValue, .cgPoint, &origin),
                  AXValueGetValue(size as! AXValue, .cgSize, &extent) else { continue }
            let frame = CGRect(origin: origin, size: extent)
            var hit: AXUIElement?
            var owner: pid_t = 0
            guard AXUIElementCopyElementAtPosition(desktop, Float(frame.midX), Float(frame.midY), &hit) == .success,
                  let hit, AXUIElementGetPid(hit, &owner) == .success else { continue }
            if owner == pid { return true }
            measured = true
        }
        return measured ? false : nil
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
    private var popoverStatus: NSTextField?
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
    // Apps last handed to the per-app macOS switches, and the task that releases
    // the short-lived assertion used to hide newly switched-off apps instantly.
    private var lastNativeTargets: Set<String> = []
    private var bridgeTask: Task<Void, Never>?
    private var error: String?
    private var retryRequest: (Preferences, Date?, String?)?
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
        guard !applying, retryRequest == nil, activityPaused != shouldPause(for: saved) else { return }
        apply(saved, reveal: revealUntil)
    }
    // A replacement process needs a fresh assertion even when its bundle ID is unchanged.
    private var lastRunning: Set<pid_t> = []
    private var lastTrusted = AXIsProcessTrusted()
    private var timer: Timer?
    private var scanTicker = 0
    private var showWarning = false
    private var checks: [String: Task<Void, Never>] = [:]
    private var unconfirmed = Set<String>()

    private func verifyIcon(_ id: String, usingNativeSwitch: Bool) {
        checks.removeValue(forKey: id)?.cancel()
        unconfirmed.remove(id)
        guard revealUntil == nil, AXIsProcessTrusted(), !id.hasPrefix("system:"),
              let app = apps.first(where: { $0.bundleIdentifier == id }), entries[id] != nil else { return }
        let owner = RunningApp(id: id, name: app.localizedName ?? id, pid: app.processIdentifier)
        let expected = saved.hidden[id] == nil
        checks[id] = Task { [weak self] in
            var consecutive = 0
            let start = Date()
            let deadline = start.addingTimeInterval(25)
            var retries: [TimeInterval] = [1.2, 4, 10, 17]
            while Date() < deadline {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                let visible = await Task.detached(priority: .utility) { owner.iconIsVisible() }.value
                guard !Task.isCancelled, let self else { return }
                if app.isTerminated || self.revealUntil != nil || (self.saved.hidden[id] == nil) != expected {
                    self.checks[id] = nil
                    self.publish()
                    return
                }
                // A preference write can succeed before MenuBarAgent reloads it.
                // Republish only while this request is still current and observable.
                if usingNativeSwitch, visible == !expected, !self.applying, self.retryRequest == nil,
                   let next = retries.first, Date().timeIntervalSince(start) >= next,
                   self.saved.hideLiveActivities != true, !self.nativeHidingUnavailable,
                   self.lastNativeTargets.contains(id) == !expected {
                    retries.removeFirst()
                    try? await self.nativeMenuBar.apply(hiding: self.lastNativeTargets,
                                                        showing: expected ? id : nil, refresh: true)
                    guard !Task.isCancelled else { return }
                }
                consecutive = visible == expected ? consecutive + 1 : 0
                if consecutive >= 2 {
                    self.checks[id] = nil
                    self.publish()
                    return
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.checks[id] = nil
            self.unconfirmed.insert(id)
            self.publish()
        }
    }
    #if !CLEARMENU_TEST
    private let updater = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
    #endif

    private var apps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { !$0.isTerminated && $0.bundleIdentifier != nil }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: "visibility-v2"),
           let existing = try? JSONDecoder().decode(Preferences.self, from: data) {
            saved = existing
        } else if let data = defaults.data(forKey: "profiles-v1"), let migrated = Preferences.migrate(data) {
            saved = migrated
        }
        #if !CLEARMENU_TEST
        saved.removeTestApps()
        #endif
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
        applyNativeSystemItems(hiding: [])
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
        let status = NSTextField(labelWithString: "")
        status.font = NSFont(name: "PlusJakartaSans-Regular", size: 12) ?? .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        popoverStatus = status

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
        let check = NSButton(title: "Check for Updates…", target: self, action: #selector(checkForUpdates))
        check.bezelStyle = .rounded
        check.font = open.font
        check.controlSize = .large
        let content = NSStackView(views: [title, status, separator, open, check, actions])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        content.setCustomSpacing(12, after: status)
        content.translatesAutoresizingMaskIntoConstraints = false

        let controller = NSViewController()
        controller.view = NSView(frame: NSRect(x: 0, y: 0, width: 268, height: 204))
        controller.view.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor, constant: -16),
            content.centerYAnchor.constraint(equalTo: controller.view.centerYAnchor),
            separator.widthAnchor.constraint(equalTo: content.widthAnchor),
            open.widthAnchor.constraint(equalTo: content.widthAnchor),
            check.widthAnchor.constraint(equalTo: content.widthAnchor),
        ])
        statusPopover.contentViewController = controller
        statusPopover.contentSize = controller.view.frame.size
        statusPopover.behavior = .transient
    }

    private func updateStatusPopover() {
        let count = saved.hidden.count
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        let summary = revealUntil == nil ? "\(count) hidden" : "Revealed"
        popoverStatus?.stringValue = "\(version) (Build \(build))  ·  \(summary)"
        popoverReveal?.title = revealUntil == nil ? "Reveal for 15 seconds" : "Hide again"
        popoverReveal?.isEnabled = !applying && (count > 0 || revealUntil != nil)
    }

    @objc private func togglePopoverReveal() {
        if revealUntil == nil { reveal() }
        else { apply(saved, reveal: nil) }
    }

    @objc private func checkForUpdates() {
        statusPopover.close()
        #if !CLEARMENU_TEST
        NSApp.activate()
        updater.checkForUpdates(nil)
        #endif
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
    private func installMenu() {
        let main = NSMenu()
        let appMenu = NSMenu(title: "ClearMenu")
        appMenu.addItem(withTitle: "Keep Running in Menu Bar", action: #selector(keepRunningInMenuBar), keyEquivalent: "q").target = self
        let quitItem = appMenu.addItem(withTitle: "Quit ClearMenu", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        quitItem.keyEquivalentModifierMask = [.command, .option]
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        main.addItem(appItem)
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Close Window", action: #selector(closeWindow), keyEquivalent: "w").target = self
        let fileItem = NSMenuItem()
        fileItem.submenu = fileMenu
        main.addItem(fileItem)
        NSApp.mainMenu = main
    }

    @objc private func closeWindow() {
        if statusPopover.isShown { statusPopover.close() }
        else { NSApp.keyWindow?.performClose(nil) }
    }

    @objc private func keepRunningInMenuBar() {
        statusPopover.close()
        window?.performClose(nil)
    }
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
            } else if retryRequest == nil && rosterChanged && revealUntil == nil && !saved.hidden.isEmpty {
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
            // MenuBarAgent may take several scans to republish an enabled icon.
            let runningIDs = Set(running.compactMap(\.bundleIdentifier))
            for entry in entries.values where runningIDs.contains(entry.id) {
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
                if proposed.hidden == saved.hidden {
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
            UserDefaults.standard.set(data, forKey: "visibility-v2")
        }
    }

    private func scheduleBridgeRelease() {
        bridgeTask?.cancel()
        bridgeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(4))
            while let self, !Task.isCancelled {
                if self.retryRequest != nil { return }
                if !self.applying {
                    // Native switches are already applied, so this pass drops the assertion.
                    self.apply(self.saved, reveal: self.revealUntil)
                    return
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    private static let nativeSystemJournalKey = "native-system-items-managed-v1"

    /// Flips the per-host Control Center switches for Battery and Wi-Fi (8 = hidden,
    /// 18 = shown). Items ClearMenu did not hide are left as the user set them.
    private func applyNativeSystemItems(hiding desired: Set<SystemItem>) {
        let managed = Set(UserDefaults.standard.stringArray(forKey: Self.nativeSystemJournalKey) ?? [])
        var owned = Set<String>()
        for item in SystemItem.nativelyHideable {
            guard let key = item.controlCenterKey else { continue }
            if desired.contains(item) {
                Self.writeControlCenter(key, 8)
                owned.insert(key)
            } else if managed.contains(key) {
                Self.writeControlCenter(key, 18)
            }
        }
        UserDefaults.standard.set(owned.sorted(), forKey: Self.nativeSystemJournalKey)
    }

    private static func writeControlCenter(_ key: String, _ value: Int) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        process.arguments = ["-currentHost", "write", "com.apple.controlcenter", key, "-int", String(value)]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }

    private func apply(_ proposed: Preferences, reveal date: Date?, toggling id: String? = nil) {
        guard !applying else { return }
        let hidden = proposed.hidden
        let running = Set(apps.compactMap(\.bundleIdentifier)).union([ownID])
        let targets = Set(hidden.keys).intersection(running).subtracting([ownID])
        // Battery and Wi-Fi have their own macOS menu bar switches, so they are hidden
        // natively. Only items macOS cannot hide (Clock, Control Center) still need the
        // assessment-mode assertion, which also locks out Notification Center.
        #if !CLEARMENU_TEST
        let nativeSystemHidden = Set(SystemItem.nativelyHideable.filter { item in
            item.entry.map { hidden[$0.id] != nil } ?? false
        })
        applyNativeSystemItems(hiding: date == nil ? nativeSystemHidden : [])
        #endif
        let systemItems = SystemItem.allCases.filter { item in
            SystemItem.nativelyHideable.contains(item) || (item.entry.map { hidden[$0.id] == nil } ?? true)
        }
        let pause = shouldPause(for: proposed)
        applying = true
        pendingToggle = id.map { ($0, hidden[$0] != nil) }
        retryRequest = nil
        error = nil
        nativeHidingUnavailable = false
        activityUsesNativeHiding = false
        publish()
        Task { [self] in
            // Apps are hidden with the per-app macOS menu bar switches whenever possible.
            // The assessment-mode assertion also locks out Notification Center (clicking
            // the clock stops working), so it is only used for system items, for the
            // opt-in "Hide Live Activities", or as a fallback without Full Disk Access.
            // Apps the assessment-mode assertion still has to hide.
            #if CLEARMENU_TEST
            let assertionTargets = targets
            #else
            let assertionTargets: Set<String>
            let nativeTargets = date == nil && proposed.hideLiveActivities != true ? targets : []
            let showing = id.flatMap { hidden[$0] == nil && !$0.hasPrefix("system:") ? $0 : nil }
            if id != nil { showWarning = false }
            do {
                try await nativeMenuBar.apply(hiding: nativeTargets, showing: showing,
                                              refresh: id.map { unconfirmed.contains($0) } ?? false)
                // MenuBarAgent picks up switch changes only after a delay. Hide newly
                // switched-off apps with the assertion right away, then release it.
                let fresh = nativeTargets.subtracting(lastNativeTargets)
                lastNativeTargets = nativeTargets
                assertionTargets = nativeTargets.isEmpty ? targets : fresh
                if !fresh.isEmpty { scheduleBridgeRelease() }
                activityUsesNativeHiding = pause && !nativeTargets.isEmpty
            } catch NativeMenuBarError.settingsUnavailable where !nativeTargets.isEmpty || showing != nil {
                lastNativeTargets = []
                assertionTargets = targets
                nativeHidingUnavailable = true
                showWarning = showing != nil || showWarning
            } catch {
                lastNativeTargets = []
                applying = false
                pendingToggle = nil
                self.error = error.localizedDescription
                retryRequest = (proposed, date, id)
                publish()
                return
            }
            #endif
            let shouldRestrict = !assertionTargets.isEmpty || systemItems.count < SystemItem.allCases.count
            let allowed = date == nil && shouldRestrict && !pause ? running.subtracting(assertionTargets) : nil
            visibility.apply(allowed: allowed, systemItems: systemItems) { [weak self] failure in
                guard let self else { return }
                self.applying = false
                self.pendingToggle = nil
                self.error = failure
                if failure != nil {
                    self.retryRequest = (proposed, date, id)
                } else {
                    self.revealUntil = date
                    self.activityPaused = pause
                    self.save(proposed)
                    if let id {
                        self.verifyIcon(id, usingNativeSwitch: !self.nativeHidingUnavailable && proposed.hideLiveActivities != true)
                    }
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
            fflush(nil)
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
            (try await evaluate("document.querySelector('h1').textContent") as? String) == "Menu bar"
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
        require(popoverStatus?.stringValue.contains("Build " + (Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "")) == true, "popover includes build number")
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
        let oldData = Data(#"{"profiles":[{"id":"a","hidden":{}},{"id":"b","hidden":{"app":"Example"}}],"selected":"b"}"#.utf8)
        let previous = Preferences.migrate(oldData)
        require(previous?.hidden == ["app": "Example"], "migration keeps the selected visibility choices")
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
        let (shown, journal) = try! NativeMenuBar.update(appliedData, previous: owned, desired: owned, showing: "local.test.denied")
        let shownRows = try! PropertyListSerialization.propertyList(from: shown, format: nil) as! [Any]
        require(journal == owned && (shownRows[3] as? [String: Any])?["isAllowed"] as? Bool == true
            && (shownRows[1] as? [String: Any])?["isAllowed"] as? Bool == false, "explicit Show repairs only the requested switch")
        let reordered: [Any] = [denied, ["isAllowed": true], permitted, ["isAllowed": false, "custom": 93]]
        let reorderedData = try! PropertyListSerialization.data(fromPropertyList: reordered, format: .binary, options: 0)
        require(try! NativeMenuBar.matches(reorderedData, previous: [], desired: ["local.test.permitted"], showing: "local.test.denied"), "verify switch values despite reordered metadata")
        require(try! !NativeMenuBar.matches(initialData, previous: [], desired: [], showing: "local.test.denied"), "detect stale disabled switch")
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
        require(baseline?.hidden.isEmpty == true, "first discovery preserves existing icons")
        let updated = baseline?.recordingDiscovery([existing, newcomer])
        require(updated?.hidden[newcomer.id] != nil && updated?.hidden[existing.id] == nil, "new apps hide when requested")
        require(updated?.recordingDiscovery([newcomer]) == nil, "returning apps keep their prior visibility")
        var disabled = baseline ?? Preferences()
        disabled.hideNewItems = false
        let visibleNewcomer = disabled.recordingDiscovery([newcomer])
        require(visibleNewcomer?.hidden.isEmpty == true && visibleNewcomer?.knownMenuBarApps?.contains(newcomer.id) == true, "disabled auto-hide remembers new apps without hiding them")
        await waitFor("Wi-Fi system control appears in the bundled UI") {
            (try await evaluate("!!document.querySelector('[aria-label=\"Show Wi-Fi in menu bar\"]')") as? Bool) == true
        }
        await waitFor("interface has acknowledged the previous change") {
            (try await evaluate("!!document.querySelector('[role=switch]:not(:disabled)')") as? Bool) == true
        }
        _ = try? await evaluate("document.querySelector('[aria-label=\"Show Wi-Fi in menu bar\"]').click()")
        await waitFor("macOS accepts system-item-only hide") {
            let off = try await evaluate("document.querySelector('[aria-label=\"Show Wi-Fi in menu bar\"]').getAttribute('aria-checked')") as? String
            return off == "false" && self.saved.hidden["system:wifi"] != nil && !self.applying && self.error == nil
        }
        await waitFor("interface has acknowledged the previous change") {
            (try await evaluate("!!document.querySelector('[role=switch]:not(:disabled)')") as? Bool) == true
        }
        _ = try? await evaluate("document.querySelector('[aria-label=\"Show Wi-Fi in menu bar\"]').click()")
        await waitFor("system control restores the original visibility") {
            self.saved.hidden["system:wifi"] == nil && !self.applying && self.error == nil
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
        await waitFor("interface has acknowledged the previous change") {
            (try await evaluate("!!document.querySelector('[role=switch]:not(:disabled)')") as? Bool) == true
        }
        _ = try? await evaluate("document.querySelector('[aria-label=\"Show ClearMenu Test Fixture in menu bar\"]').click()")
        await waitFor("native macOS assertion accepted and hidden choice committed") {
            self.saved.hidden[fixtureID] != nil && !self.applying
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
        await waitFor("ending the activity restores the saved choices") { !self.activityPaused && !self.applying && self.error == nil }
        await waitFor("interface has acknowledged the previous change") {
            (try await evaluate("!!document.querySelector('[role=switch]:not(:disabled)')") as? Bool) == true
        }
        _ = try? await evaluate("Array.from(document.querySelectorAll('button')).find(el => el.textContent === 'Reveal all').click()")
        await waitFor("temporary reveal releases the assertion") { self.revealUntil != nil && !self.applying }
        revealUntil = Date().addingTimeInterval(-1)
        tick()
        await waitFor("expired reveal reapplies the saved choices") { self.revealUntil == nil && !self.applying && self.error == nil }
        await waitFor("interface has acknowledged the previous change") {
            (try await evaluate("!!document.querySelector('[role=switch]:not(:disabled)')") as? Bool) == true
        }
        _ = try? await evaluate("document.querySelector('[aria-label=\"Show ClearMenu Test Fixture in menu bar\"]').click()")
        await waitFor("enabling releases the hidden-app assertion") { self.saved.hidden.isEmpty && !self.applying && self.error == nil }
        require(UserDefaults.standard.synchronize(), "persist preferences to disk")
        let stored = UserDefaults.standard.data(forKey: "visibility-v2")
        let decoded = stored.flatMap { try? JSONDecoder().decode(Preferences.self, from: $0) }
        require(decoded?.hidden.isEmpty == true, "enabled choice persists")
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
        for (id, name) in saved.hidden where roster[id] == nil { roster[id] = Entry(id: id, name: name) }
        let snapshot: [String: Any] = [
            "items": roster.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map {
                ["id": $0.id, "name": $0.name, "icon": $0.icon ?? "", "hidden": saved.hidden[$0.id] != nil,
                 "checking": checks[$0.id] != nil, "unconfirmed": unconfirmed.contains($0.id)]
            },
            "showWarning": showWarning, "trusted": AXIsProcessTrusted(), "available": CMAssessmentAvailable(),
            "busy": applying, "scanning": scanning, "error": error ?? "",
            "pendingToggle": pendingToggle.map { ["id": $0.id, "hidden": $0.hidden] as [String: Any] } ?? [:],
            "revealUntil": revealUntil.map { $0.timeIntervalSince1970 * 1000 } ?? 0,
            "shortcut": hotkey != nil,
            "hideNewItems": saved.automaticallyHidesNewItems,
            "hideLiveActivities": saved.hideLiveActivities ?? false,
            "activityPaused": activityPaused && !saved.hidden.isEmpty,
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
            if let (proposed, date, id) = retryRequest {
                apply(proposed, reveal: date.flatMap { $0 > Date() ? $0 : nil }, toggling: id)
            }
        case "toggle":
            guard !applying, let enabled = body["enabled"] as? Bool, let id = body["id"] as? String, id != ownID,
                  let name = (entries[id] ?? SystemItem.entries[id] ?? supplementalEntry(for: id))?.name ?? saved.hidden[id] else { return }
            var proposed = saved
            proposed.knownMenuBarApps?.insert(id)
            if enabled {
                proposed.hidden.removeValue(forKey: id)
            } else {
                proposed.hidden[id] = name
            }
            // A direct switch choice ends temporary reveal.
            apply(proposed, reveal: nil, toggling: id)
        default: break
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = App()
app.delegate = delegate
app.run()
