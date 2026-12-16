import Cocoa

/// Resizes a PiP window smoothly while keeping it pinned to its spot.
///
/// An app that is being resized with the mouse recomputes its own frame on every movement, so
/// moving it at the same time makes it jitter. Instead, as soon as a snapped window starts
/// resizing, its app is told the mouse was released, and PiPSnap drives the rest of the drag.
/// The event tap that makes this possible is only switched on while a snapped PiP is held.
final class LiveResizer {
    enum Anchor {
        case spot(Spot)
        case center(CGPoint)
    }

    private struct Session {
        let window: AXUIElement
        let anchor: Anchor
        let screen: NSScreen
        let aspect: CGFloat          // width / height
        var width: CGFloat           // what is on screen now
        var velocity: CGFloat = 0    // points per second
        var target: CGFloat          // where it is heading
        var limits: ClosedRange<CGFloat>
    }

    private struct Grab {
        let window: AXUIElement
        let spot: Spot
        let frame: CGRect
        let mouse: CGPoint
    }

    /// Spring stiffness: how eagerly the window follows. Higher is snappier, lower is softer.
    private static let mouseStiffness = 70.0, shortcutStiffness = 26.0
    private static let smallestWidth: CGFloat = 160

    private var session: Session?
    private var grab: Grab?
    private var isDragging = false
    private var tap: CFMachPort?
    private var timer: Timer?
    private var lastTick: TimeInterval = 0

    /// True while PiPSnap, not the app, is resizing the window under the mouse.
    var isDrivingMouse: Bool { isDragging }

    // MARK: Mouse

    /// Call when the mouse goes down on a snapped window, in case it turns into a resize.
    func arm(window: AXUIElement, spot: Spot, frame: CGRect, mouse: CGPoint) {
        stop()
        guard let tap = tap ?? makeTap() else { return }
        self.tap = tap
        grab = Grab(window: window, spot: spot, frame: frame, mouse: mouse)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func disarm() {
        grab = nil
        isDragging = false
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
    }

    private func makeTap() -> CFMachPort? {
        let types: [CGEventType] = [.leftMouseDragged, .leftMouseUp]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<LiveResizer>.fromOpaque(info).takeUnretainedValue()
            return me.handle(type, event) ? Unmanaged.passUnretained(event) : nil
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return nil }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        return tap
    }

    /// Returns whether the event should continue to the app.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if CGEventSource.buttonState(.hidSystemState, button: .left) {
                if let tap, grab != nil { CGEvent.tapEnable(tap: tap, enable: true) }
            } else {
                disarm()
            }
            return true

        case .leftMouseDragged:
            guard let grab else { return true }
            if isDragging {
                session?.target = width(for: event.location, grab)
                return false
            }
            guard let now = PiP.frame(of: grab.window) else { disarm(); return true }
            if PiP.wasResized(from: grab.frame, to: now) {
                guard start(grab.window, anchor: .spot(grab.spot), from: now) else { disarm(); return true }
                isDragging = true
                session?.target = width(for: event.location, grab)
                event.type = .leftMouseUp      // ends the app's own resize
            } else if hypot(now.minX - grab.frame.minX, now.minY - grab.frame.minY) > 20 {
                disarm()                       // it's being moved, not resized
            }
            return true

        case .leftMouseUp:
            let wasDragging = isDragging
            disarm()
            return !wasDragging                // the app already got its mouse-up

        default:
            return true
        }
    }

    /// The width that keeps the grabbed edge or corner under the mouse.
    private func width(for mouse: CGPoint, _ grab: Grab) -> CGFloat {
        let f = grab.frame
        let toLeft = abs(grab.mouse.x - f.minX), toRight = abs(grab.mouse.x - f.maxX)
        let toTop = abs(grab.mouse.y - f.minY), toBottom = abs(grab.mouse.y - f.maxY)
        let nearestX = min(toLeft, toRight), nearestY = min(toTop, toBottom)
        let reach = max(16, min(nearestX, nearestY))

        // Away from the screen edges a window grows on both sides, so the held edge only gets part
        // of the growth. Scale up to keep it under the mouse, unless that edge is (nearly) fixed.
        func boost(_ part: CGFloat) -> CGFloat { part < 0.25 ? 1 : 1 / part }
        let left = toLeft < toRight, top = toTop < toBottom
        var grewX = (mouse.x - grab.mouse.x) * (left ? -1 : 1) * boost(left ? grab.spot.x : 1 - grab.spot.x)
        var grewY = (mouse.y - grab.mouse.y) * (top ? -1 : 1) * boost(top ? grab.spot.y : 1 - grab.spot.y)
        let usesX = nearestX <= reach, usesY = nearestY <= reach
        if usesX && usesY {
            // Corner: follow the mouse along the window's diagonal.
            let scale = 1 + (grewX * f.width + grewY * f.height) / (f.width * f.width + f.height * f.height)
            return f.width * scale
        }
        if !usesX { grewX = 0 }
        if !usesY { grewY = 0 }
        return f.width + grewX + grewY * f.width / f.height
    }

    // MARK: Shortcuts

    /// Smoothly scales a window in place. Repeated calls add up. Returns false if it can't change.
    func scale(_ window: AXUIElement, by factor: CGFloat) -> Bool {
        if var running = session, CFEqual(running.window, window), !isDragging {
            running.target = clamp(running.target * factor, running.limits)
            let changed = abs(running.target - running.width) > 1
            session = running
            return changed
        }
        guard let frame = PiP.frame(of: window) else { return false }
        let anchor = PiP.snappedSpot(of: window, frame: frame).map(Anchor.spot)
            ?? .center(CGPoint(x: frame.midX, y: frame.midY))
        guard start(window, anchor: anchor, from: frame), let limits = session?.limits else { return false }
        session?.target = clamp(frame.width * factor, limits)
        return abs(clamp(frame.width * factor, limits) - frame.width) > 1
    }

    // MARK: Animation

    private func start(_ window: AXUIElement, anchor: Anchor, from frame: CGRect) -> Bool {
        endMotion()
        guard frame.width > 0, frame.height > 0, let screen = PiP.screen(containing: frame) else { return false }
        PiP.cancelPendingCorrections()
        let aspect = Self.aspect(of: frame.size)
        let largest = min(screen.visibleFrame.width, screen.visibleFrame.height * aspect)
        let smallest = min(Self.smallestWidth, frame.width, largest)
        session = Session(window: window, anchor: anchor, screen: screen, aspect: aspect,
                          width: frame.width, target: frame.width, limits: smallest...largest)
        lastTick = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        return true
    }

    /// Ends any motion right away, e.g. because the window is being snapped somewhere else.
    func stop() {
        endMotion()
        disarm()
    }

    private func endMotion() {
        timer?.invalidate()
        timer = nil
        session = nil
    }

    private func tick() {
        guard var s = session else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = min(now - lastTick, 0.1)
        lastTick = now

        let goal = clamp(s.target, s.limits)
        let distance = goal - s.width
        if abs(distance) < 0.5, abs(s.velocity) < 20 {
            guard !isDragging else { return }
            apply(goal, to: &s)
            let (window, anchor) = (s.window, s.anchor)
            endMotion()
            if case .spot(let spot) = anchor { PiP.place(window, in: spot) }
            return
        }
        // Critically damped spring: starts gently, settles without overshooting.
        let k = isDragging ? Self.mouseStiffness : Self.shortcutStiffness
        let decay = exp(-k * elapsed)
        let offset = -distance, drift = s.velocity + k * offset
        s.velocity = (s.velocity - k * drift * elapsed) * decay
        apply(clamp(goal + (offset + drift * elapsed) * decay, s.limits), to: &s)
        session = s
    }

    private func apply(_ width: CGFloat, to s: inout Session) {
        let wanted = CGSize(width: width.rounded(), height: (width / s.aspect).rounded())
        // Move first either way: a growing window needs the room, because macOS won't let it grow
        // past the screen edge, and a shrinking one then never opens a gap at the edge.
        PiP.setPosition(s.window, origin(of: wanted, s))
        PiP.setSize(s.window, wanted)
        let grew = width > s.width
        s.width = width

        // Some apps have their own smallest or largest size. If a second try doesn't help either,
        // stop there and stay pinned.
        func actual() -> CGSize? {
            guard let size = PiP.frame(of: s.window)?.size, abs(size.width - wanted.width) > 2 else { return nil }
            return size
        }
        guard actual() != nil else { return }
        PiP.setSize(s.window, wanted)
        guard let real = actual() else { return }
        PiP.setPosition(s.window, origin(of: real, s))
        let edge = clamp(real.width, s.limits)
        if grew, real.width < wanted.width { s.limits = s.limits.lowerBound...edge }
        if !grew, real.width > wanted.width { s.limits = edge...s.limits.upperBound }
        s.width = real.width
        s.velocity = 0
    }

    private func origin(of size: CGSize, _ s: Session) -> CGPoint {
        switch s.anchor {
        case .spot(let spot):
            return PiP.target(for: spot, size: size, on: s.screen)
        case .center(let center):
            let first = PiP.target(for: Slot.topLeft.spot, size: size, on: s.screen)
            let last = PiP.target(for: Slot.bottomRight.spot, size: size, on: s.screen)
            return CGPoint(x: clamp(center.x - size.width / 2, first.x...max(first.x, last.x)).rounded(),
                           y: clamp(center.y - size.height / 2, first.y...max(first.y, last.y)).rounded())
        }
    }

    /// The window's proportions, undoing whole-pixel rounding for the usual video shapes.
    private static func aspect(of size: CGSize) -> CGFloat {
        let exact = size.width / size.height
        let usual: [CGFloat] = [16.0 / 9, 4.0 / 3, 21.0 / 9, 1, 9.0 / 16, 3.0 / 4]
        return usual.first { abs(size.width / $0 - size.height) <= 1 } ?? exact
    }

    private func clamp(_ value: CGFloat, _ range: ClosedRange<CGFloat>) -> CGFloat {
        min(max(value, range.lowerBound), range.upperBound)
    }
}
