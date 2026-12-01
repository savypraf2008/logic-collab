import AppKit
import CollabProtocol
import SwiftUI
import WebRTC

/// Guest: the host's screen, plus mouse/keyboard capture when in control.
struct ViewerWindow: View {
    @EnvironmentObject var session: SessionViewModel

    var body: some View {
        ZStack(alignment: .top) {
            Color.black
            if let track = session.remoteVideoTrack {
                RemoteScreenView(track: track,
                                 aspect: session.remoteScreenSize,
                                 controlling: session.guestHasControl,
                                 onInput: { session.sendInput($0) })
            } else {
                Text("Waiting for the host's screen…").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let cam = session.remoteCameras["host"], session.remoteCameraOn["host"] == true {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        VideoTile(track: cam, name: session.peerName.nilIfEmpty ?? "Host")
                            .frame(width: 240, height: 135)
                            .shadow(color: Theme.purple.opacity(0.5), radius: 10)
                            .padding(14)
                    }
                }
                .allowsHitTesting(false)
            }
            HStack {
                Text(session.guestHasControl
                     ? "You're controlling \(session.peerName)'s Mac — every key and click goes there"
                     : "View only")
                    .font(.caption.bold())
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(session.guestHasControl ? Theme.purple : Theme.surfaceRaised, in: Capsule())
                Button(session.guestHasControl ? "Release control" : "Request control") { session.toggleControl() }
                    .controlSize(.small)
            }
            .padding(8)
        }
        .frame(minWidth: 640, minHeight: 400)
        .themedWindow()
    }
}

struct RemoteScreenView: NSViewRepresentable {
    let track: RTCVideoTrack
    let aspect: CGSize
    let controlling: Bool
    let onInput: (InputEvent) -> Void

    func makeNSView(context: Context) -> InputCaptureView {
        let v = InputCaptureView()
        v.attach(track)
        return v
    }

    func updateNSView(_ v: InputCaptureView, context: Context) {
        v.attach(track)
        v.aspect = aspect
        v.controlling = controlling
        v.onInput = onInput
    }

    static func dismantleNSView(_ v: InputCaptureView, coordinator: ()) {
        v.detach()
    }
}

/// Renders the remote screen aspect-fit and translates local mouse/keyboard
/// events into normalized `InputEvent`s.
final class InputCaptureView: NSView {
    var aspect = CGSize(width: 16, height: 10) { didSet { needsLayout = true } }
    var controlling = false {
        didSet {
            guard controlling != oldValue else { return }
            controlling ? installKeyMonitor() : removeKeyMonitor()
            if controlling { window?.makeFirstResponder(self) }
        }
    }
    var onInput: ((InputEvent) -> Void)?

    private let videoView = RTCMTLNSVideoView(frame: .zero)
    private weak var track: RTCVideoTrack?
    private var keyMonitor: Any?
    private var lastMove: CFTimeInterval = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        addSubview(videoView)
    }

    required init?(coder: NSCoder) { fatalError() }

    func attach(_ t: RTCVideoTrack) {
        guard t !== track else { return }
        track?.remove(videoView)
        t.add(videoView)
        track = t
    }

    func detach() {
        track?.remove(videoView)
        removeKeyMonitor()
    }

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    var contentRect: CGRect {
        guard aspect.width > 0, aspect.height > 0 else { return bounds }
        let scale = min(bounds.width / aspect.width, bounds.height / aspect.height)
        let size = CGSize(width: aspect.width * scale, height: aspect.height * scale)
        return CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                      width: size.width, height: size.height)
    }

    override func layout() {
        super.layout()
        videoView.frame = contentRect
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    // MARK: Mouse

    private func normalized(_ event: NSEvent) -> (Double, Double) {
        let p = convert(event.locationInWindow, from: nil)  // flipped: top-left origin, like CGEvent
        let r = contentRect
        return (Double((p.x - r.minX) / r.width), Double((p.y - r.minY) / r.height))
    }

    private func button(_ e: NSEvent) -> MouseButton {
        switch e.type {
        case .rightMouseDown, .rightMouseUp, .rightMouseDragged: .right
        case .otherMouseDown, .otherMouseUp, .otherMouseDragged: .other
        default: .left
        }
    }

    private func send(_ e: InputEvent) { if controlling { onInput?(e) } }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let (x, y) = normalized(e)
        send(.mouseDown(x: x, y: y, button: button(e), clickCount: e.clickCount, modifiers: Self.mods(e.modifierFlags)))
    }
    override func mouseUp(with e: NSEvent) {
        let (x, y) = normalized(e)
        send(.mouseUp(x: x, y: y, button: button(e), clickCount: e.clickCount, modifiers: Self.mods(e.modifierFlags)))
    }
    override func mouseDragged(with e: NSEvent) {
        let (x, y) = normalized(e)
        send(.mouseDrag(x: x, y: y, button: button(e), modifiers: Self.mods(e.modifierFlags)))
    }
    override func mouseMoved(with e: NSEvent) {
        let now = CACurrentMediaTime()
        guard now - lastMove > 1.0 / 120 else { return }
        lastMove = now
        let (x, y) = normalized(e)
        send(.mouseMove(x: x, y: y))
    }
    override func rightMouseDown(with e: NSEvent) { mouseDown(with: e) }
    override func rightMouseUp(with e: NSEvent) { mouseUp(with: e) }
    override func rightMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    override func otherMouseDown(with e: NSEvent) { mouseDown(with: e) }
    override func otherMouseUp(with e: NSEvent) { mouseUp(with: e) }
    override func otherMouseDragged(with e: NSEvent) { mouseDragged(with: e) }

    override func scrollWheel(with e: NSEvent) {
        send(.scroll(deltaX: Double(e.scrollingDeltaX), deltaY: Double(e.scrollingDeltaY),
                     isContinuous: e.hasPreciseScrollingDeltas))
    }

    // MARK: Keyboard
    // A local monitor sees every key (including Cmd-shortcuts and their key-ups,
    // which AppKit otherwise swallows) while this window is key. Returning nil
    // stops our own menus from reacting, so Cmd+S saves in the HOST's Logic.

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] e in
            guard let self, self.controlling, e.window === self.window else { return e }
            switch e.type {
            case .keyDown, .keyUp:
                self.onInput?(.key(keyCode: e.keyCode, isDown: e.type == .keyDown, modifiers: Self.mods(e.modifierFlags)))
            case .flagsChanged:
                self.onInput?(.flagsChanged(modifiers: Self.mods(e.modifierFlags)))
            default: return e
            }
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    static func mods(_ f: NSEvent.ModifierFlags) -> KeyModifiers {
        var m: KeyModifiers = []
        if f.contains(.shift) { m.insert(.shift) }
        if f.contains(.control) { m.insert(.control) }
        if f.contains(.option) { m.insert(.option) }
        if f.contains(.command) { m.insert(.command) }
        if f.contains(.capsLock) { m.insert(.capsLock) }
        if f.contains(.function) { m.insert(.function) }
        return m
    }
}
