// IndicatorSweeper does one thing: when the transparency indicator
// ("System & App Protection Override in use", owned by AXVisualSupportAgent) is on the
// menu bar, it ⌘-drags it off, the same move you make by hand after the Reddit fix.
// It drags once after it starts, once after each wake or unlock, and once when the
// indicator's agent or MenuBarAgent restarts, with the pointer hidden while it does.
//
// No menu bar icon, no menu, no settings. It adds itself to Login Items so it runs after
// a restart. To stop it: remove it in System Settings › General › Login Items and quit it
// in Activity Monitor. Each drag is logged to ~/Library/Logs/IndicatorSweeper.log.
//
// Finding the icon and posting the drag both need System & App Protection Override
// (the former Accessibility permission) for IndicatorSweeper.

import AppKit
import ApplicationServices
import ServiceManagement

@MainActor
final class Sweeper: NSObject, NSApplicationDelegate {
    private let indicatorBundle = "com.apple.accessibility.AXVisualSupportAgent"
    private let menuBarAgentBundle = "com.apple.MenuBarAgent"
    private let logURL = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/IndicatorSweeper.log")
    private var timer: Timer?
    private var busy = false
    /// True from a launch, wake, unlock or agent restart until one drag has been made.
    /// One drag per event, never more.
    private var armed = false
    private var lastDrag: Date?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if SMAppService.mainApp.status != .enabled {
            do { try SMAppService.mainApp.register() }
            catch { log("couldn't add itself to Login Items: \(error.localizedDescription)") }
        }

        let promptKey = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        if !AXIsProcessTrustedWithOptions([promptKey: true] as CFDictionary) {
            log("waiting for System & App Protection Override permission")
        }

        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            center.addObserver(self, selector: #selector(woke(_:)), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(appLaunched(_:)),
                           name: NSWorkspace.didLaunchApplicationNotification, object: nil)
        // After sleep the Mac usually wakes to the lock screen, where the menu bar can't be
        // dragged. Unlocking is when the sweep really has to happen.
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(unlocked(_:)),
                                                            name: Notification.Name("com.apple.screenIsUnlocked"),
                                                            object: nil)

        timer = Timer.scheduledTimer(timeInterval: 30, target: self, selector: #selector(tick),
                                     userInfo: nil, repeats: true)
        arm(reason: "launch", after: [3, 10, 30])
    }

    /// Opening the app again while it runs sweeps right away.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        lastDrag = nil
        arm(reason: "opened again", after: [0.3])
        return false
    }

    @objc private func woke(_ note: Notification) {
        arm(reason: note.name.rawValue.replacingOccurrences(of: "NSWorkspace", with: ""), after: [2, 10, 30])
    }

    @objc private func unlocked(_ note: Notification) {
        arm(reason: "unlocked", after: [1, 4, 12, 30])
    }

    @objc private func appLaunched(_ note: Notification) {
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard let id = app?.bundleIdentifier, id == indicatorBundle || id == menuBarAgentBundle else { return }
        arm(reason: "\(id) started", after: [2, 10])
    }

    /// Only while armed, e.g. when the permission arrives after launch. Never drags twice.
    @objc private func tick() {
        if armed { removeIfShowing(reason: "check") }
    }

    /// The lock screen hides the menu bar, so nothing can be dragged while it's up.
    private var screenLocked: Bool {
        guard let info = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (info["CGSSessionScreenIsLocked"] as? Bool) == true
    }

    /// Wake, screen wake and unlock arrive together, so an event within a minute of the last
    /// drag doesn't arm again.
    private func arm(reason: String, after delays: [Double]) {
        if let last = lastDrag, Date().timeIntervalSince(last) < 60 {
            log("\(reason): already dragged \(Int(Date().timeIntervalSince(last))) s ago, skipping")
            return
        }
        armed = true
        for delay in delays {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                self?.removeIfShowing(reason: reason, verbose: true)
            }
        }
    }

    // MARK: Removing it

    /// verbose: say in the log why nothing was done. Off for the 30-second checks, so the log stays short.
    private func removeIfShowing(reason: String, verbose: Bool = false) {
        guard armed, !busy else { return }
        guard AXIsProcessTrusted() else {
            if verbose { log("\(reason): no System & App Protection Override permission, so I can't see or drag the icon") }
            return
        }
        guard !screenLocked else {
            if verbose { log("\(reason): screen is locked, waiting for unlock") }
            return
        }
        guard NSEvent.pressedMouseButtons == 0 else {   // never while you're using the mouse
            if verbose { log("\(reason): skipped, a mouse button was down") }
            return
        }
        guard let frame = indicatorFrame() else {
            if verbose { log("\(reason): icon not found. Menu bar items I can see:\n\(describeMenuBar())") }
            return
        }
        busy = true
        armed = false
        lastDrag = Date()
        log("\(reason): icon at x \(Int(frame.minX)), \(Int(frame.width)) pt wide; dragging it off")
        Task { @MainActor [weak self] in
            await self?.commandDrag(from: CGPoint(x: frame.midX, y: frame.midY))
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self else { return }
            self.busy = false
            self.log(self.indicatorFrame() == nil ? "removed" : "still listed after the drag; not trying again until the next wake")
        }
    }

    /// ⌘ down, press on the icon, drag it about 80 points down, let go, ⌘ up,
    /// then put the pointer back where it was. The pointer is hidden throughout and the
    /// whole thing takes about a quarter of a second. The alert volume is turned down
    /// to zero for about 2 seconds around the drop, so the poof isn't heard, then put back.
    private func commandDrag(from start: CGPoint) async {
        let source = CGEventSource(stateID: .hidSystemState)
        let original = CGEvent(source: nil)?.location ?? start
        // Drop about 80 points below the icon: well clear of the menu bar, so macOS
        // reliably removes it, without dragging far into the desktop.
        let end = CGPoint(x: start.x, y: start.y + 80)
        let cmd = CGEventFlags.maskCommand

        func mouse(_ type: CGEventType, _ point: CGPoint) {
            guard let e = CGEvent(mouseEventSource: source, mouseType: type,
                                  mouseCursorPosition: point, mouseButton: .left) else { return }
            e.flags = cmd
            e.post(tap: .cghidEventTap)
        }
        func commandKey(down: Bool) {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: down) else { return }
            e.flags = down ? cmd : []
            e.post(tap: .cghidEventTap)
        }
        func pause(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }

        // Turn the alert volume down for the moment of the drop. Music keeps playing.
        let savedAlert = Self.alertVolume()
        if let v = savedAlert, v > 0 { Self.setAlertVolume(0); await pause(150) }
        let hidden = Self.hideCursor(true)
        commandKey(down: true)
        mouse(.mouseMoved, start)
        await pause(30)
        mouse(.leftMouseDown, start)
        await pause(60)
        for i in 1...8 {
            let t = CGFloat(i) / 8
            mouse(.leftMouseDragged, CGPoint(x: start.x, y: start.y + (end.y - start.y) * t))
            await pause(12)
        }
        await pause(120)
        mouse(.leftMouseUp, end)
        await pause(20)
        commandKey(down: false)
        CGWarpMouseCursorPosition(original)
        CGAssociateMouseAndMouseCursorPosition(1)
        if hidden { _ = Self.hideCursor(false) }
        if let v = savedAlert, v > 0 {
            await pause(2000)   // the poof sound plays just after the icon is let go
            Self.setAlertVolume(v)
        }
    }

    /// Height of the menu bar on the main screen, in points from the top. Falls back to
    /// 40 if it can't be measured (for example when the menu bar hides itself).
    private static func menuBarHeight() -> CGFloat {
        guard let screen = NSScreen.screens.first else { return 40 }
        let h = screen.frame.maxY - screen.visibleFrame.maxY
        return h >= 20 && h <= 60 ? h : 40
    }

    /// The alert volume (0 to 100), the slider that the poof and other alert sounds
    /// follow. Changing it takes effect at once and leaves music and other sound alone.
    private static func alertVolume() -> Int? {
        var err: NSDictionary?
        let r = NSAppleScript(source: "alert volume of (get volume settings)")?.executeAndReturnError(&err)
        guard err == nil, let r = r else { return nil }
        return Int(r.int32Value)
    }

    private static func setAlertVolume(_ v: Int) {
        var err: NSDictionary?
        _ = NSAppleScript(source: "set volume alert volume \(max(0, min(100, v)))")?.executeAndReturnError(&err)
    }

    /// Hides or shows the pointer. A background app may only do that after setting the
    /// window server's private "SetsCursorInBackground" property, looked up at run time;
    /// if it isn't there, the pointer just stays visible. Returns true if it was hidden.
    private static func hideCursor(_ hide: Bool) -> Bool {
        typealias ConnFn = @convention(c) () -> Int32
        typealias SetPropFn = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        let handle = UnsafeMutableRawPointer(bitPattern: -2)   // RTLD_DEFAULT
        if hide {
            guard let connSym = dlsym(handle, "CGSMainConnectionID") ?? dlsym(handle, "_CGSDefaultConnection"),
                  let setSym = dlsym(handle, "CGSSetConnectionProperty") else { return false }
            let conn = unsafeBitCast(connSym, to: ConnFn.self)()
            _ = unsafeBitCast(setSym, to: SetPropFn.self)(conn, conn, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
            return CGDisplayHideCursor(CGMainDisplayID()) == .success
        } else {
            return CGDisplayShowCursor(CGMainDisplayID()) == .success
        }
    }

    // MARK: Finding it

    /// The icon's frame in screen coordinates (top-left origin), or nil when it's not on the bar.
    private func indicatorFrame() -> CGRect? {
        frameInMenuBarAgent() ?? frameInOwnExtras()
    }

    /// MenuBarAgent draws every menu bar item on macOS 27, so look in its tree first.
    private func frameInMenuBarAgent() -> CGRect? {
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: menuBarAgentBundle).first
        else { return nil }
        let root = AXUIElementCreateApplication(agent.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.5)
        var found: CGRect?
        func walk(_ element: AXUIElement, _ depth: Int) {
            guard found == nil else { return }
            if isIndicator(element), let f = frame(of: element) { found = f; return }
            guard depth > 0 else { return }
            for child in (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
                walk(child, depth - 1)
            }
        }
        walk(root, 12)
        return found
    }

    /// Every item on the menu bar that MenuBarAgent exposes, one per line, for the log.
    private func describeMenuBar() -> String {
        guard let agent = NSRunningApplication.runningApplications(withBundleIdentifier: menuBarAgentBundle).first
        else { return "  (MenuBarAgent isn't running)" }
        let root = AXUIElementCreateApplication(agent.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.5)
        var lines: [String] = []
        func walk(_ element: AXUIElement, _ depth: Int) {
            guard lines.count < 60 else { return }
            if let f = rawFrame(of: element), f.width > 0, f.height > 0, f.height < 60, f.width < 400 {
                let id = attribute(element, kAXIdentifierAttribute) as? String ?? ""
                let role = attribute(element, kAXRoleAttribute) as? String ?? ""
                let text = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute]
                    .compactMap { attribute(element, $0) as? String }.filter { !$0.isEmpty }.joined(separator: " | ")
                lines.append("  x \(Int(f.minX)) y \(Int(f.minY)) w \(Int(f.width)) \(role) id=\(id) \(text)")
            }
            guard depth > 0 else { return }
            for child in (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { walk(child, depth - 1) }
        }
        walk(root, 12)
        return lines.isEmpty ? "  (none: MenuBarAgent shows no items)" : lines.joined(separator: "\n")
    }

    /// Fallback: AXVisualSupportAgent's own menu bar extras.
    private func frameInOwnExtras() -> CGRect? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: indicatorBundle).first
        else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.5)
        guard let extras = attribute(root, "AXExtrasMenuBar"),
              CFGetTypeID(extras) == AXUIElementGetTypeID() else { return nil }
        let items = (attribute(extras as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement]) ?? []
        return items.lazy.compactMap { self.frame(of: $0) }.first
    }

    private func isIndicator(_ element: AXUIElement) -> Bool {
        if let id = attribute(element, kAXIdentifierAttribute) as? String, id.contains("AXVisualSupportAgent") {
            return true
        }
        for name in [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute] {
            if let text = attribute(element, name) as? String, text.contains("Protection Override") { return true }
        }
        return false
    }

    private func attribute(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    /// Only a frame that sits on the menu bar counts.
    private func frame(of element: AXUIElement) -> CGRect? {
        guard let rect = rawFrame(of: element), rect.width > 0, rect.height > 0, onMenuBar(rect) else { return nil }
        return rect
    }

    private func rawFrame(of element: AXUIElement) -> CGRect? {
        guard let position = attribute(element, kAXPositionAttribute),
              let size = attribute(element, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(),
              CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &origin)
        AXValueGetValue(size as! AXValue, .cgSize, &extent)
        return CGRect(origin: origin, size: extent)
    }

    /// True when the rect is inside the top 50 points of some display.
    private func onMenuBar(_ rect: CGRect) -> Bool {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        return ids.contains { id in
            let bounds = CGDisplayBounds(id)
            return bounds.contains(CGPoint(x: rect.midX, y: rect.midY)) && rect.minY - bounds.minY < 50
        }
    }

    // MARK: Log

    private func log(_ line: String) {
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withInternetDateTime])
        guard let data = "\(stamp) \(line)\n".data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: logURL)
        }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let sweeper = Sweeper()
    app.delegate = sweeper
    app.setActivationPolicy(.accessory)
    app.run()
}
