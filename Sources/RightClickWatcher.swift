import Cocoa

/// Catches right-clicks on PiP windows so PiPSnap can show its own menu there.
/// Every other right-click passes straight through.
final class RightClickWatcher {
    var onClick: ((AXUIElement) -> Void)?
    private var tap: CFMachPort?
    private var swallowNextUp = false

    /// Needs the Accessibility permission; returns false until it has been granted.
    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        guard PiP.isTrusted else { return false }
        let mask = CGEventMask(1 << CGEventType.rightMouseDown.rawValue) | CGEventMask(1 << CGEventType.rightMouseUp.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let me = Unmanaged<RightClickWatcher>.fromOpaque(info).takeUnretainedValue()
            return me.handle(type, at: event.location) ? Unmanaged.passUnretained(event) : nil
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: callback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        self.tap = tap
        return true
    }

    /// Returns whether the click should continue to the app under the mouse.
    func handle(_ type: CGEventType, at point: CGPoint) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return true
        case .rightMouseDown:
            swallowNextUp = false
            guard PiP.floatingWindowExists(at: point, reach: 0),
                  let window = PiP.windows().first(where: { PiP.frame(of: $0)?.contains(point) == true }) else { return true }
            swallowNextUp = true
            // The menu runs its own event loop, so it has to open after this callback returns.
            DispatchQueue.main.async { [weak self] in self?.onClick?(window) }
            return false
        case .rightMouseUp:
            defer { swallowNextUp = false }
            return !swallowNextUp
        default:
            return true
        }
    }
}
