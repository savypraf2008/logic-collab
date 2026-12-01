import CollabProtocol
import CoreGraphics
import Foundation

/// Injects Guest input into the Host's session with CGEvent.
///
/// Every injected event is stamped with `InputInjector.marker` in
/// `.eventSourceUserData`, so `HostOverrideMonitor` can tell our synthetic
/// events apart from the Host physically touching their mouse.
public final class InputInjector {
    public static let marker: Int64 = 0x4C_43_4F_4C  // "LCOL"

    /// Screen-space rect (global display coordinates, top-left origin) that the
    /// Guest's normalized 0...1 coordinates map onto — the shared display or window.
    public var targetRect: CGRect

    private let source: CGEventSource?
    private var currentModifiers: KeyModifiers = []

    public init(targetRect: CGRect) {
        self.targetRect = targetRect
        // .privateState: our modifier state doesn't leak into / from the Host's physical keyboard.
        self.source = CGEventSource(stateID: .privateState)
    }

    public func handle(_ event: InputEvent) {
        switch event {
        case let .mouseMove(x, y):
            postMouse(.mouseMoved, at: point(x, y), button: .left)

        case let .mouseDown(x, y, button, clicks, mods):
            currentModifiers = mods
            postMouse(downType(button), at: point(x, y), button: button, clickCount: clicks)

        case let .mouseUp(x, y, button, clicks, mods):
            currentModifiers = mods
            postMouse(upType(button), at: point(x, y), button: button, clickCount: clicks)

        case let .mouseDrag(x, y, button, mods):
            currentModifiers = mods
            postMouse(dragType(button), at: point(x, y), button: button)

        case let .scroll(dx, dy, continuous):
            let units: CGScrollEventUnit = continuous ? .pixel : .line
            guard let e = CGEvent(scrollWheelEvent2Source: source, units: units, wheelCount: 2,
                                  wheel1: Int32(dy.rounded()), wheel2: Int32(dx.rounded()), wheel3: 0) else { return }
            post(e)

        case let .key(keyCode, isDown, mods):
            currentModifiers = mods
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: isDown) else { return }
            post(e)

        case let .flagsChanged(mods):
            currentModifiers = mods
            guard let e = CGEvent(source: source) else { return }
            e.type = .flagsChanged
            post(e)
        }
    }

    // MARK: - Helpers

    func point(_ nx: Double, _ ny: Double) -> CGPoint {
        let cx = min(max(nx, 0), 1), cy = min(max(ny, 0), 1)
        return CGPoint(x: targetRect.minX + cx * targetRect.width,
                       y: targetRect.minY + cy * targetRect.height)
    }

    private func postMouse(_ type: CGEventType, at p: CGPoint, button: MouseButton, clickCount: Int = 1) {
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p,
                              mouseButton: CGMouseButton(rawValue: UInt32(button.rawValue)) ?? .left) else { return }
        e.setIntegerValueField(.mouseEventClickState, value: Int64(clickCount))
        post(e)
    }

    private func post(_ e: CGEvent) {
        e.flags = Self.cgFlags(currentModifiers)
        e.setIntegerValueField(.eventSourceUserData, value: Self.marker)
        e.post(tap: .cghidEventTap)
    }

    static func cgFlags(_ m: KeyModifiers) -> CGEventFlags {
        var f: CGEventFlags = []
        if m.contains(.shift) { f.insert(.maskShift) }
        if m.contains(.control) { f.insert(.maskControl) }
        if m.contains(.option) { f.insert(.maskAlternate) }
        if m.contains(.command) { f.insert(.maskCommand) }
        if m.contains(.capsLock) { f.insert(.maskAlphaShift) }
        if m.contains(.function) { f.insert(.maskSecondaryFn) }
        return f
    }

    private func downType(_ b: MouseButton) -> CGEventType {
        switch b { case .left: .leftMouseDown; case .right: .rightMouseDown; case .other: .otherMouseDown }
    }
    private func upType(_ b: MouseButton) -> CGEventType {
        switch b { case .left: .leftMouseUp; case .right: .rightMouseUp; case .other: .otherMouseUp }
    }
    private func dragType(_ b: MouseButton) -> CGEventType {
        switch b { case .left: .leftMouseDragged; case .right: .rightMouseDragged; case .other: .otherMouseDragged }
    }
}
