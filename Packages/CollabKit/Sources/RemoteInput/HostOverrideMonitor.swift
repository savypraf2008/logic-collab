import CoreGraphics
import Foundation

/// Listen-only event tap that fires when the Host physically moves/clicks their
/// mouse or presses a key while the Guest has control. Our own injected events
/// carry `InputInjector.marker` and are ignored.
///
/// Requires the same Accessibility permission as injection.
public final class HostOverrideMonitor {
    public var onHostActivity: (() -> Void)?
    /// Ignore tiny jitters (trackpad resting fingers) below this many points.
    public var movementThreshold: Double = 12

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var accumulated: Double = 0
    private var lastMoveTime: CFAbsoluteTime = 0

    public init() {}

    public func start() -> Bool {
        guard tap == nil else { return true }
        let mask: CGEventMask = [
            CGEventType.mouseMoved, .leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel,
        ].reduce(0) { $0 | (1 << $1.rawValue) }

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<HostOverrideMonitor>.fromOpaque(refcon).takeUnretainedValue()
                monitor.handle(type: type, event: event)
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) else { return false }

        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.runLoopSource = src
        return true
    }

    public func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        tap = nil
        runLoopSource = nil
    }

    private func handle(type: CGEventType, event: CGEvent) {
        // The system disables taps that are slow; re-enable.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        }
        guard event.getIntegerValueField(.eventSourceUserData) != InputInjector.marker else { return }

        if type == .mouseMoved {
            // Per-event deltas are tiny, so accumulate distance over a short window.
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastMoveTime > 0.25 { accumulated = 0 }
            lastMoveTime = now
            let dx = Double(event.getIntegerValueField(.mouseEventDeltaX))
            let dy = Double(event.getIntegerValueField(.mouseEventDeltaY))
            accumulated += (dx * dx + dy * dy).squareRoot()
            guard accumulated >= movementThreshold else { return }
            accumulated = 0
        }
        onHostActivity?()
    }

    deinit { stop() }
}
