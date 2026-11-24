import AppKit
import ApplicationServices

func fail(_ message: String) -> Never {
    fputs("\(message)\n", stderr)
    exit(1)
}

func attribute(_ element: AXUIElement, _ key: String) -> (AXError, CFTypeRef?) {
    var value: CFTypeRef?
    let result = AXUIElementCopyAttributeValue(element, key as CFString, &value)
    return (result, value)
}

func children(_ element: AXUIElement) -> [AXUIElement]? {
    attribute(element, kAXChildrenAttribute).1 as? [AXUIElement]
}

func title(_ element: AXUIElement) -> String {
    attribute(element, kAXTitleAttribute).1 as? String ?? ""
}

func width(_ window: AXUIElement) -> CGFloat? {
    guard let size = attribute(window, kAXSizeAttribute).1, CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
    var dimensions = CGSize.zero
    return AXValueGetValue(size as! AXValue, .cgSize, &dimensions) ? dimensions.width : nil
}

func waitForWindows(_ app: AXUIElement, matching condition: ([AXUIElement]) -> Bool) -> [AXUIElement]? {
    let deadline = ProcessInfo.processInfo.systemUptime + 5
    repeat {
        if let windows = attribute(app, kAXWindowsAttribute).1 as? [AXUIElement], condition(windows) {
            return windows
        }
        Thread.sleep(forTimeInterval: 0.05)
    } while ProcessInfo.processInfo.systemUptime < deadline
    return nil
}

func activate(_ app: AXUIElement, pid: pid_t) {
    AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    NSRunningApplication(processIdentifier: pid)?.activate()
    Thread.sleep(forTimeInterval: 0.3)
}

func checkDockAndMenuBar(_ app: AXUIElement) {
    let (result, extras) = attribute(app, "AXExtrasMenuBar")
    var statusCount = 0
    if let extras = extras, CFGetTypeID(extras) == AXUIElementGetTypeID(),
       let items = children(extras as! AXUIElement) {
        statusCount = items.count
    } else if result != .noValue && result != .attributeUnsupported {
        fail("Could not read AXExtrasMenuBar (AX error \(result.rawValue))")
    }
    guard statusCount == 0 else { fail("AXExtrasMenuBar exposes \(statusCount) Picky status item(s)") }

    guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first,
          let dockChildren = children(AXUIElementCreateApplication(dock.processIdentifier)),
          let dockList = dockChildren.first(where: { attribute($0, kAXRoleAttribute).1 as? String == kAXListRole }),
          let tiles = children(dockList), !tiles.isEmpty else { fail("Could not read the Dock's AX list") }
    let pickyTiles = tiles.filter { title($0) == "Picky" }
    guard pickyTiles.isEmpty else { fail("Dock AX list contains \(pickyTiles.count) Picky tile(s)") }
    print("AXExtrasMenuBar status items: \(statusCount). Dock AX Picky tiles: \(pickyTiles.count) of \(tiles.count) items.")
}

guard AXIsProcessTrusted() else { fail("Accessibility access is required to inspect Picky and the Dock") }
guard CommandLine.arguments.count == 3, let pid = pid_t(CommandLine.arguments[1]) else {
    fail("Usage: check-lifecycle PID settings|picker|cold-picker|escape|settings-shortcut|quit-shortcut")
}

let app = AXUIElementCreateApplication(pid)
let mode = CommandLine.arguments[2]
switch mode {
case "settings", "settings-shortcut":
    if mode == "settings-shortcut" {
        activate(app, pid: pid)
        postKey(43, command: true)
    }
    guard waitForWindows(app, matching: { $0.count == 1 && title($0[0]) == "Picky Settings" }) != nil else {
        fail("The Settings window did not appear on \(mode)")
    }
    print("AXWindows: Picky Settings")
    checkDockAndMenuBar(app)
case "picker", "cold-picker":
    guard waitForWindows(app, matching: { windows in
        if mode == "cold-picker" && windows.contains(where: { title($0) == "Picky Settings" }) {
            fail("Settings appeared on a cold URL launch")
        }
        return windows.count == 1 && title(windows[0]).isEmpty && width(windows[0]) == 340
    }) != nil else { fail("The 340pt picker did not appear on \(mode)") }
    print("AXWindows: one untitled 340pt picker")
    checkDockAndMenuBar(app)
case "escape":
    activate(app, pid: pid)
    postKey(53)
    guard waitForWindows(app, matching: \.isEmpty) != nil else { fail("Esc did not close the picker") }
    print("AXWindows after Esc: 0")
case "quit-shortcut":
    activate(app, pid: pid)
    postKey(12, command: true)
    let deadline = ProcessInfo.processInfo.systemUptime + 5
    while kill(pid, 0) == 0 && ProcessInfo.processInfo.systemUptime < deadline {
        Thread.sleep(forTimeInterval: 0.05)
    }
    guard kill(pid, 0) != 0 else { fail("⌘Q did not quit Picky") }
    print("Picky exited after ⌘Q")
default:
    fail("Unknown check: \(mode)")
}

func postKey(_ key: CGKeyCode, command: Bool = false) {
    AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    let deadline = ProcessInfo.processInfo.systemUptime + 5
    while attribute(app, kAXFocusedWindowAttribute).0 != .success {
        guard ProcessInfo.processInfo.systemUptime < deadline else { fail("Picky has no focused window for key input") }
        Thread.sleep(forTimeInterval: 0.05)
    }
    for down in [true, false] {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else {
            fail("Could not create a key event")
        }
        if command { event.flags = .maskCommand }
        event.postToPid(pid)
    }
}
