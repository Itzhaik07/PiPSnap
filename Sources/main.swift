import Cocoa
import Carbon.HIToolbox
import ApplicationServices

// MARK: - Grid slots

/// The nine snap targets, laid out row by row (0 = top left … 8 = bottom right).
enum Slot: Int, CaseIterable {
    case topLeft, topMiddle, topRight
    case middleLeft, center, middleRight
    case bottomLeft, bottomMiddle, bottomRight

    var column: Int { rawValue % 3 }
    var row: Int { rawValue / 3 }

    var title: String {
        ["Top Left", "Top Middle", "Top Right",
         "Middle Left", "Center", "Middle Right",
         "Bottom Left", "Bottom Middle", "Bottom Right"][rawValue]
    }

    var arrow: String { ["↖", "↑", "↗", "←", "•", "→", "↙", "↓", "↘"][rawValue] }

    /// Letter key (Q W E / A S D / Z X C mirrors the grid on the keyboard).
    var letter: String { ["Q", "W", "E", "A", "S", "D", "Z", "X", "C"][rawValue] }
    var letterKeyCode: Int {
        [kVK_ANSI_Q, kVK_ANSI_W, kVK_ANSI_E,
         kVK_ANSI_A, kVK_ANSI_S, kVK_ANSI_D,
         kVK_ANSI_Z, kVK_ANSI_X, kVK_ANSI_C][rawValue]
    }
    /// Numpad key (7 8 9 / 4 5 6 / 1 2 3 mirrors the grid too).
    var keypadKeyCode: Int {
        [kVK_ANSI_Keypad7, kVK_ANSI_Keypad8, kVK_ANSI_Keypad9,
         kVK_ANSI_Keypad4, kVK_ANSI_Keypad5, kVK_ANSI_Keypad6,
         kVK_ANSI_Keypad1, kVK_ANSI_Keypad2, kVK_ANSI_Keypad3][rawValue]
    }
}

// MARK: - Finding and moving PiP windows

enum PiP {
    /// Gap between the PiP window and the screen edge.
    static let margin: CGFloat = 0
    /// How much one Bigger/Smaller step scales the window.
    static let resizeStep: CGFloat = 1.15

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    private static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    private static func isPiPTitle(_ title: String) -> Bool {
        // Chrome/Edge/Brave/Arc: "Picture in picture", Firefox: "Picture-in-Picture"
        let t = title.lowercased().replacingOccurrences(of: "-", with: " ")
        return t.contains("picture in picture")
    }

    /// All PiP windows currently on screen, across the system PiP agent
    /// (Safari, TV, QuickTime, FaceTime…) and browsers that draw their own.
    static func windows() -> [AXUIElement] {
        var found: [AXUIElement] = []
        for app in NSWorkspace.shared.runningApplications {
            let isAgent = app.bundleIdentifier == "com.apple.PIPAgent" || app.localizedName == "PIPAgent"
            guard isAgent || app.activationPolicy == .regular else { continue }
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.3)
            var wins: [AXUIElement] = attribute(element, kAXWindowsAttribute) ?? []
            if isAgent && wins.isEmpty {
                let children: [AXUIElement] = attribute(element, kAXChildrenAttribute) ?? []
                wins = children.filter { (attribute($0, kAXRoleAttribute) as String?) == (kAXWindowRole as String) }
            }
            for win in wins {
                if isAgent {
                    found.append(win)
                } else if let title: String = attribute(win, kAXTitleAttribute), isPiPTitle(title) {
                    found.append(win)
                }
            }
        }
        return found
    }

    /// Window frame in Accessibility coordinates (origin = top left of the primary screen).
    static func frame(of window: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?, sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let p = posRef, let s = sizeRef,
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID()
        else { return nil }
        var point = CGPoint.zero, size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &point)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        return CGRect(origin: point, size: size)
    }

    /// Where a window of `size` should go for `slot`, in Accessibility coordinates.
    static func target(for slot: Slot, size: CGSize, on screen: NSScreen) -> CGPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? screen.frame.height
        let vf = screen.visibleFrame
        // Flip the usable area into top-left-origin coordinates.
        let area = CGRect(x: vf.minX, y: primaryHeight - vf.maxY, width: vf.width, height: vf.height)

        let x: CGFloat
        switch slot.column {
        case 0: x = area.minX + margin
        case 1: x = area.midX - size.width / 2
        default: x = area.maxX - size.width - margin
        }
        let y: CGFloat
        switch slot.row {
        case 0: y = area.minY + margin
        case 1: y = area.midY - size.height / 2
        default: y = area.maxY - size.height - margin
        }
        return CGPoint(x: x.rounded(), y: y.rounded())
    }

    static func screen(containing axFrame: CGRect) -> NSScreen? {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let center = CGPoint(x: axFrame.midX, y: primaryHeight - axFrame.midY)
        return NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main
    }

    /// Snaps every PiP window to `slot` on the screen it is already on.
    /// Returns how many windows were moved.
    @discardableResult
    static func snap(to slot: Slot) -> Int {
        windows().filter { place($0, in: slot) }.count
    }

    // Slots windows were last put in; settles ties when a big window is near several slots.
    private static var remembered: [(window: AXUIElement, slot: Slot)] = []
    // Bumped by every placement so that a delayed correction never overrides a newer action.
    private static var generation = 0

    /// Moves a window to `slot`, then corrects it once more after `settle` seconds
    /// in case the owning app was still animating or resizing it.
    @discardableResult
    static func place(_ window: AXUIElement, in slot: Slot, settle: TimeInterval = 0.25) -> Bool {
        remembered.removeAll { CFEqual($0.window, window) || frame(of: $0.window) == nil }
        remembered.append((window, slot))
        generation += 1
        let current = generation
        let ok = move(window, to: slot)
        DispatchQueue.main.asyncAfter(deadline: .now() + settle) {
            if generation == current { move(window, to: slot) }
        }
        return ok
    }

    /// Call when the user takes hold of a window, so pending corrections don't fight them.
    static func cancelPendingCorrections() { generation += 1 }

    /// The slot a window is sitting in, or nil if it was placed freely.
    static func snappedSlot(of window: AXUIElement, frame axFrame: CGRect) -> Slot? {
        guard let screen = screen(containing: axFrame) else { return nil }
        // Loose enough to allow for Chrome's hover title bar (about 15 pt).
        let tolerance: CGFloat = 24
        func distance(_ slot: Slot) -> CGFloat {
            let p = target(for: slot, size: axFrame.size, on: screen)
            return hypot(p.x - axFrame.minX, p.y - axFrame.minY)
        }
        if let known = remembered.first(where: { CFEqual($0.window, window) })?.slot, distance(known) <= tolerance {
            return known
        }
        return Slot.allCases.filter { distance($0) <= tolerance }.min { distance($0) < distance($1) }
    }

    @discardableResult
    static func setPosition(_ window: AXUIElement, _ origin: CGPoint) -> Bool {
        var point = origin
        guard let value = AXValueCreate(.cgPoint, &point) else { return false }
        return AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value) == .success
    }

    @discardableResult
    static func setSize(_ window: AXUIElement, _ size: CGSize) -> Bool {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return false }
        return AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, value) == .success
    }

    /// Moves one window to `slot` on the screen it is currently on.
    @discardableResult
    static func move(_ window: AXUIElement, to slot: Slot) -> Bool {
        guard let current = frame(of: window), let screen = screen(containing: current) else { return false }
        return setPosition(window, target(for: slot, size: current.size, on: screen))
    }

    /// True if the user dragged an edge or corner, rather than moving the window.
    static func wasResized(from before: CGRect, to now: CGRect) -> Bool {
        if abs(now.width - before.width) > 2 { return true }
        // Chrome's hover title bar changes the height during a plain move, so for height-only
        // changes also require that the top or bottom edge and the sides stayed put.
        return abs(now.height - before.height) > 2 && abs(now.minX - before.minX) < 3
            && (abs(now.minY - before.minY) < 3 || abs(now.maxY - before.maxY) < 3)
    }

    /// How close (in points) a dragged window must be to a slot for it to snap there.
    static let snapDistance: CGFloat = 150

    /// The slot the window is close enough to snap into, with the frame it would get there.
    static func snapTarget(near axFrame: CGRect) -> (slot: Slot, frame: CGRect)? {
        guard let screen = screen(containing: axFrame) else { return nil }
        var best: (slot: Slot, frame: CGRect, distance: CGFloat)?
        for slot in Slot.allCases {
            let p = target(for: slot, size: axFrame.size, on: screen)
            let d = hypot(p.x - axFrame.minX, p.y - axFrame.minY)
            if d <= snapDistance, d < (best?.distance ?? .infinity) {
                best = (slot, CGRect(origin: p, size: axFrame.size), d)
            }
        }
        return best.map { ($0.slot, $0.frame) }
    }

    /// Cheap check (no Accessibility calls) for whether the cursor is over something
    /// that could be a PiP window: a PIPAgent window or an app's floating window.
    static func cursorIsOverFloatingWindow() -> Bool {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let mouse = NSEvent.mouseLocation
        let point = CGPoint(x: mouse.x, y: primaryHeight - mouse.y)
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return true
        }
        for info in list {
            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  // Resize handles reach slightly outside the window.
                  bounds.insetBy(dx: -8, dy: -8).contains(point) else { continue }
            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            if owner == "PIPAgent" || (layer > 0 && layer < 20) { return true }
        }
        return false
    }
}

// MARK: - Snap after dragging

/// Translucent preview of where the PiP window will land, like macOS window tiling.
final class SnapOverlay {
    private var visible = false
    private lazy var window: NSWindow = {
        let w = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.isReleasedWhenClosed = false
        // Above normal windows, below floating ones (browser PiP windows float at level 3).
        w.level = NSWindow.Level(rawValue: 2)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        // Values measured from a screenshot of the macOS window-tiling preview:
        // a ~15% near-black tint with a 2 px light-gray rim.
        let panel = NSView()
        panel.wantsLayer = true
        panel.layer?.cornerRadius = 10
        panel.layer?.borderWidth = 2
        panel.layer?.borderColor = NSColor(white: 0.87, alpha: 0.7).cgColor
        panel.layer?.backgroundColor = NSColor(white: 0.05, alpha: 0.155).cgColor
        w.contentView = panel
        w.alphaValue = 0
        return w
    }()

    /// `axFrame` is in Accessibility coordinates (top-left origin).
    func show(axFrame: CGRect) {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let rect = NSRect(x: axFrame.minX, y: primaryHeight - axFrame.maxY, width: axFrame.width, height: axFrame.height)
        if window.frame != rect {
            if visible {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.12
                    window.animator().setFrame(rect, display: true)
                }
            } else {
                window.setFrame(rect, display: true)
            }
        }
        guard !visible else { return }
        visible = true
        window.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            window.animator().alphaValue = 1
        }
    }

    func hide() {
        guard visible else { return }
        visible = false
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            window.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.visible else { return }
            self.window.orderOut(nil)
        })
    }
}

/// Watches mouse drags. While a PiP window is dragged close to one of the nine slots,
/// the slot is highlighted; releasing there snaps the window in. Anywhere else
/// (or with ⌥ held) the window stays where it was dropped.
final class DragSnapper {
    private var tracked: [(window: AXUIElement, frame: CGRect)] = []
    private var monitors: [Any] = []
    private let overlay = SnapOverlay()
    private let resizer: LiveResizer
    private var lastCheck: TimeInterval = 0

    /// Whether moving a window near a slot snaps it. Keeping a snapped window in place
    /// after it is resized works either way.
    var snapsOnDrag = true

    init(resizer: LiveResizer) {
        self.resizer = resizer
        let handlers: [(NSEvent.EventTypeMask, () -> Void)] = [
            (.leftMouseDown, { [weak self] in self?.mouseDown() }),
            (.leftMouseDragged, { [weak self] in self?.mouseDragged() }),
            (.leftMouseUp, { [weak self] in self?.mouseUp() }),
        ]
        for (mask, handler) in handlers {
            if let m = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { _ in handler() }) {
                monitors.append(m)
            }
        }
    }

    /// The window being dragged and the slot it would snap to, if it is close enough to one.
    private func candidate() -> (window: AXUIElement, target: CGRect, slot: Slot)? {
        guard snapsOnDrag, !NSEvent.modifierFlags.contains(.option) else { return nil }
        for (window, before) in tracked {
            guard let now = PiP.frame(of: window) else { continue }
            let moved = hypot(now.minX - before.minX, now.minY - before.minY) > 8
            guard moved, !PiP.wasResized(from: before, to: now) else { continue }
            guard let hit = PiP.snapTarget(near: now) else { return nil }
            return (window, hit.frame, hit.slot)
        }
        return nil
    }

    private func mouseDown() {
        tracked = []
        guard PiP.isTrusted, PiP.cursorIsOverFloatingWindow() else { return }
        PiP.cancelPendingCorrections()
        tracked = PiP.windows().compactMap { window in
            PiP.frame(of: window).map { (window, $0) }
        }
        let mouse = CGPoint(x: NSEvent.mouseLocation.x,
                            y: (NSScreen.screens.first?.frame.height ?? 0) - NSEvent.mouseLocation.y)
        if let held = tracked.first(where: { $0.frame.insetBy(dx: -8, dy: -8).contains(mouse) }),
           let slot = PiP.snappedSlot(of: held.window, frame: held.frame) {
            resizer.arm(window: held.window, slot: slot, frame: held.frame, mouse: mouse)
        }
    }

    private func mouseDragged() {
        guard !tracked.isEmpty, !resizer.isDrivingMouse else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastCheck > 1.0 / 30 else { return }
        lastCheck = now
        if let hit = candidate() {
            overlay.show(axFrame: hit.target)
        } else {
            overlay.hide()
        }
    }

    private func mouseUp() {
        guard !tracked.isEmpty else { return }
        if resizer.isDrivingMouse {       // the mouse-up that hands the resize over to PiPSnap
            tracked = []
            overlay.hide()
            return
        }
        let started = tracked
        let hit = candidate()
        tracked = []
        overlay.hide()
        if let hit {
            // The system PiP animates to a corner by itself after a drag; correct it once it settles.
            PiP.place(hit.window, in: hit.slot, settle: 0.6)
            return
        }
        // Fallback if live resizing couldn't take over: put the window back at its new size.
        for (window, before) in started {
            guard let now = PiP.frame(of: window), PiP.wasResized(from: before, to: now),
                  let slot = PiP.snappedSlot(of: window, frame: before) else { continue }
            PiP.place(window, in: slot)
        }
    }
}

// MARK: - Global hotkeys (Carbon; needs no extra permission)

final class HotKeys {
    static var handler: ((Int) -> Void)?
    private var refs: [EventHotKeyRef] = []

    init(handler: @escaping (Int) -> Void) {
        HotKeys.handler = handler
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            HotKeys.handler?(Int(id.id))
            return noErr
        }, 1, &spec, nil, nil)
    }

    func register(keyCode: Int, modifiers: Int, id: Int) {
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: OSType(0x50695053) /* 'PiPS' */, id: UInt32(id))
        if RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hotKeyID,
                               GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
            refs.append(ref)
        }
    }
}

// MARK: - Menu bar UI

/// 3×3 button grid shown at the top of the menu.
final class GridView: NSView {
    var onPick: ((Slot) -> Void)?

    init() {
        let cell: CGFloat = 44, gap: CGFloat = 6, pad: CGFloat = 14
        let side = pad * 2 + cell * 3 + gap * 2
        super.init(frame: NSRect(x: 0, y: 0, width: max(side, 220), height: side))
        let left = (frame.width - (cell * 3 + gap * 2)) / 2
        for slot in Slot.allCases {
            let button = NSButton(title: slot.arrow, target: self, action: #selector(pick(_:)))
            button.bezelStyle = .regularSquare
            button.font = .systemFont(ofSize: 18, weight: .medium)
            button.tag = slot.rawValue
            button.toolTip = "\(slot.title)  (⌃⌥\(slot.letter))"
            button.setAccessibilityLabel(slot.title)
            button.frame = NSRect(x: left + CGFloat(slot.column) * (cell + gap),
                                  y: pad + CGFloat(2 - slot.row) * (cell + gap),
                                  width: cell, height: cell)
            addSubview(button)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func pick(_ sender: NSButton) {
        guard let slot = Slot(rawValue: sender.tag) else { return }
        enclosingMenuItem?.menu?.cancelTracking()
        onPick?(slot)
    }
}

/// Menu-bar icon: a screen outline with the 3×3 snap grid and a PiP window in the top-right slot.
/// `badge` adds a dot in the corner when an update is waiting.
func makeBarIcon(badge: Bool = false) -> NSImage {
    let image = NSImage(size: NSSize(width: 22, height: 16), flipped: true) { _ in
        NSColor.black.set()
        let outline = NSBezierPath(roundedRect: NSRect(x: 0.75, y: 0.75, width: 20.5, height: 14.5),
                                   xRadius: 3.5, yRadius: 3.5)
        outline.lineWidth = 1.5
        outline.stroke()

        let cols: [CGFloat] = [5.6, 11, 16.4], rows: [CGFloat] = [4.9, 8, 11.1]
        for (r, y) in rows.enumerated() {
            // The right column belongs to the PiP window and, when shown, the badge.
            for (c, x) in cols.enumerated() where !(c == 2 && (r == 0 || badge)) {
                NSBezierPath(ovalIn: NSRect(x: x - 0.9, y: y - 0.9, width: 1.8, height: 1.8)).fill()
            }
        }
        NSBezierPath(roundedRect: NSRect(x: 13.4, y: 3.2, width: 5.4, height: 3.4),
                     xRadius: 1, yRadius: 1).fill()
        if badge {
            let context = NSGraphicsContext.current
            context?.compositingOperation = .clear
            NSBezierPath(ovalIn: NSRect(x: 12.6, y: 6.9, width: 11, height: 11)).fill()
            context?.compositingOperation = .sourceOver
            NSBezierPath(ovalIn: NSRect(x: 15, y: 9, width: 6.5, height: 6.5)).fill()
        }
        return true
    }
    image.isTemplate = true
    image.accessibilityDescription = badge ? "PiPSnap, update available" : "PiPSnap"
    return image
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var hotKeys: HotKeys!
    private static let biggerID = 100, smallerID = 101
    private let resizer = LiveResizer()
    private lazy var dragSnapper = DragSnapper(resizer: resizer)
    private let dragItem = NSMenuItem(title: "Snap When Dragging", action: #selector(toggleDragSnap), keyEquivalent: "")
    private let accessItem = NSMenuItem(title: "", action: #selector(openAccessibilitySettings), keyEquivalent: "")
    private let updateItem = NSMenuItem(title: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
    private let autoUpdateItem = NSMenuItem(title: "Check Automatically", action: #selector(toggleAutoUpdate), keyEquivalent: "")
    private var updateTimer: Timer?
    private var isUpdating = false
    private let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = makeBarIcon()

        let menu = NSMenu()
        menu.delegate = self

        let grid = GridView()
        grid.onPick = { [weak self] slot in self?.snap(slot) }
        let gridItem = NSMenuItem()
        gridItem.view = grid
        menu.addItem(gridItem)

        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())

        for slot in Slot.allCases {
            let item = NSMenuItem(title: slot.title, action: #selector(menuSnap(_:)), keyEquivalent: slot.letter.lowercased())
            item.keyEquivalentModifierMask = [.control, .option]
            item.tag = slot.rawValue
            item.target = self
            menu.addItem(item)
            if slot.column == 2 && slot.row < 2 { menu.addItem(.separator()) }
        }

        menu.addItem(.separator())
        for (title, key, action) in [("Bigger", "=", #selector(bigger)), ("Smaller", "-", #selector(smaller))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = [.control, .option]
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let hint = NSMenuItem(title: "Also: ⌃⌥ + numpad 1–9, + and −", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)
        UserDefaults.standard.register(defaults: ["dragSnap": true, "autoUpdateCheck": true])
        dragSnapper.snapsOnDrag = UserDefaults.standard.bool(forKey: "dragSnap")
        dragItem.target = self
        dragItem.state = dragSnapper.snapsOnDrag ? .on : .off
        menu.addItem(dragItem)
        accessItem.target = self
        menu.addItem(accessItem)
        menu.addItem(.separator())
        let version = NSMenuItem(title: "PiPSnap \(Updater.currentVersion)", action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)
        updateItem.target = self
        menu.addItem(updateItem)
        autoUpdateItem.target = self
        menu.addItem(autoUpdateItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit PiPSnap", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu

        hotKeys = HotKeys { [weak self] id in
            switch id {
            case AppDelegate.biggerID: self?.bigger()
            case AppDelegate.smallerID: self?.smaller()
            default: if let slot = Slot(rawValue: id) { self?.snap(slot) }
            }
        }
        for key in [kVK_ANSI_Equal, kVK_ANSI_KeypadPlus] {
            hotKeys.register(keyCode: key, modifiers: controlKey | optionKey, id: AppDelegate.biggerID)
        }
        for key in [kVK_ANSI_Minus, kVK_ANSI_KeypadMinus] {
            hotKeys.register(keyCode: key, modifiers: controlKey | optionKey, id: AppDelegate.smallerID)
        }
        for slot in Slot.allCases {
            hotKeys.register(keyCode: slot.letterKeyCode, modifiers: controlKey | optionKey, id: slot.rawValue)
            hotKeys.register(keyCode: slot.keypadKeyCode, modifiers: controlKey | optionKey, id: slot.rawValue)
        }

        if !PiP.isTrusted { PiP.requestTrust() }

        autoUpdateItem.state = UserDefaults.standard.bool(forKey: "autoUpdateCheck") ? .on : .off
        if let known = UserDefaults.standard.string(forKey: "availableVersion"),
           Updater.isNewer(known, than: Updater.currentVersion) {
            displayAvailable(known)
        }
        // Looks hourly whether a day has passed, so sleep or being offline only delays a check.
        let timer = Timer(timeInterval: 3600, repeats: true) { [weak self] _ in self?.checkQuietlyIfDue() }
        timer.tolerance = 600
        RunLoop.main.add(timer, forMode: .common)
        updateTimer = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in self?.checkQuietlyIfDue() }
    }

    func menuWillOpen(_ menu: NSMenu) {
        if PiP.isTrusted {
            accessItem.isHidden = true
            let count = PiP.windows().count
            statusLine.title = count == 0 ? "No PiP window open" :
                (count == 1 ? "1 PiP window found" : "\(count) PiP windows found")
        } else {
            accessItem.isHidden = false
            accessItem.title = "Grant Accessibility Access…"
            statusLine.title = "Needs Accessibility permission"
        }
    }

    @objc private func menuSnap(_ sender: NSMenuItem) {
        if let slot = Slot(rawValue: sender.tag) { snap(slot) }
    }

    private func snap(_ slot: Slot) {
        guard PiP.isTrusted else {
            PiP.requestTrust()
            return
        }
        resizer.stop()
        if PiP.snap(to: slot) == 0 { NSSound.beep() }
    }

    @objc private func bigger() { resize(by: PiP.resizeStep) }
    @objc private func smaller() { resize(by: 1 / PiP.resizeStep) }

    private func resize(by factor: CGFloat) {
        guard PiP.isTrusted else {
            PiP.requestTrust()
            return
        }
        // Windows are resized one at a time; with several open, the first one found is used.
        guard let window = PiP.windows().first, resizer.scale(window, by: factor) else {
            NSSound.beep()
            return
        }
    }

    @objc private func toggleDragSnap() {
        dragSnapper.snapsOnDrag.toggle()
        dragItem.state = dragSnapper.snapsOnDrag ? .on : .off
        UserDefaults.standard.set(dragSnapper.snapsOnDrag, forKey: "dragSnap")
    }

    @objc private func toggleAutoUpdate() {
        let enabled = autoUpdateItem.state == .off
        autoUpdateItem.state = enabled ? .on : .off
        UserDefaults.standard.set(enabled, forKey: "autoUpdateCheck")
        if enabled { checkQuietlyIfDue() }
    }

    /// The daily check. It never opens a window: a new version shows up as a dot on the icon
    /// and in the menu. Errors are ignored and tried again within the hour.
    private func checkQuietlyIfDue() {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "autoUpdateCheck"), !isUpdating else { return }
        // Also check when the last check is in the future, e.g. after the clock was corrected.
        if let last = defaults.object(forKey: "lastUpdateCheck") as? Date,
           (0..<86_400).contains(Date().timeIntervalSince(last)) { return }
        Task { @MainActor in
            do { showAvailable(try await Updater.check()?.version) } catch {}
        }
    }

    /// Remembers the result of a successful check; nil means up to date.
    private func showAvailable(_ version: String?) {
        UserDefaults.standard.set(Date(), forKey: "lastUpdateCheck")
        UserDefaults.standard.set(version, forKey: "availableVersion")
        displayAvailable(version)
    }

    private func displayAvailable(_ version: String?) {
        updateItem.title = version.map { "Update to PiPSnap \($0)…" } ?? "Check for Updates…"
        statusItem.button?.image = makeBarIcon(badge: version != nil)
    }

    @objc private func checkForUpdates() {
        guard !isUpdating else { return }
        isUpdating = true
        Task { @MainActor in
            defer { isUpdating = false }
            do {
                let found = try await Updater.check()
                showAvailable(found?.version)
                guard let release = found else {
                    _ = ask("You're up to date", "PiPSnap \(Updater.currentVersion) is the latest version.", ["OK"])
                    return
                }
                let answer = ask("PiPSnap \(release.version) is available",
                                 "You have \(Updater.currentVersion). PiPSnap will restart after updating.",
                                 ["Update and Restart", "Later", "What's New"])
                if answer == 2 { NSWorkspace.shared.open(release.page) }
                guard answer == 0 else { return }
                try await Updater.install(release)
                Updater.relaunch()
            } catch {
                let choices = Updater.releasesPage == nil ? ["OK"] : ["OK", "Open Download Page"]
                if ask("Couldn't update PiPSnap", error.localizedDescription, choices) == 1,
                   let page = Updater.releasesPage {
                    NSWorkspace.shared.open(page)
                }
            }
        }
    }

    /// Shows an alert and returns the index of the button pressed.
    private func ask(_ title: String, _ text: String, _ buttons: [String]) -> Int {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        buttons.forEach { alert.addButton(withTitle: $0) }
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    @objc private func openAccessibilitySettings() {
        PiP.requestTrust()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - Entry point

// `PiPSnap --dump` prints what the app can see, for troubleshooting.
if CommandLine.arguments.contains("--dump") {
    print("accessibility trusted: \(PiP.isTrusted)")
    let wins = PiP.windows()
    print("pip windows: \(wins.count)")
    for win in wins {
        if let f = PiP.frame(of: win) { print("  frame: \(f)") }
    }
    for slot in Slot.allCases {
        if let screen = NSScreen.main {
            let p = PiP.target(for: slot, size: CGSize(width: 480, height: 270), on: screen)
            print("  \(slot.title): \(p)")
        }
    }
    exit(0)
}

let commandLineResizer = LiveResizer()

// `PiPSnap --snap 0…8`, `--bigger`, `--smaller`: run one action and exit (for scripts).
do {
    let args = CommandLine.arguments
    var ran = true
    if let i = args.firstIndex(of: "--snap"), i + 1 < args.count, let n = Int(args[i + 1]), let slot = Slot(rawValue: n) {
        PiP.snap(to: slot)
    } else if args.contains("--bigger") || args.contains("--smaller"), let window = PiP.windows().first {
        _ = commandLineResizer.scale(window, by: args.contains("--bigger") ? PiP.resizeStep : 1 / PiP.resizeStep)
    } else {
        ran = false
    }
    if ran {
        RunLoop.main.run(until: Date().addingTimeInterval(0.8))   // let the motion finish
        exit(0)
    }
}

// `PiPSnap --update`: install the latest release without any windows, then exit.
if CommandLine.arguments.contains("--update") {
    Task {
        do {
            if let release = try await Updater.check() {
                try await Updater.install(release)
                print("updated \(Updater.currentVersion) to \(release.version)")
            } else {
                print("up to date (\(Updater.currentVersion))")
            }
            exit(0)
        } catch {
            print("update failed: \(error.localizedDescription)")
            exit(1)
        }
    }
    RunLoop.main.run()
}

// `PiPSnap --render-bar-icon out.png` writes an enlarged preview of the menu-bar icon.
if let i = CommandLine.arguments.firstIndex(of: "--render-bar-icon"), i + 1 < CommandLine.arguments.count {
    let scale = 16
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 22 * scale, pixelsHigh: 16 * scale,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: 22, height: 16)
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor.white.setFill()
    NSRect(x: 0, y: 0, width: 22, height: 16).fill()
    makeBarIcon(badge: CommandLine.arguments.contains("--badge")).draw(in: NSRect(x: 0, y: 0, width: 22, height: 16))
    NSGraphicsContext.current = nil
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
