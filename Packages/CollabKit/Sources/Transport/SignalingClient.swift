import CollabProtocol
import Foundation

/// WebSocket client for the tiny relay in /signaling. Only SDP/ICE goes through
/// it; once ICE connects, all media and control flow peer-to-peer.
public final class SignalingClient: NSObject, @unchecked Sendable {
    public var onMessage: ((SignalMessage) -> Void)?
    public var onDisconnect: ((Error?) -> Void)?

    private let url: URL
    private var task: URLSessionWebSocketTask?
    private lazy var session = URLSession(configuration: .default, delegate: nil, delegateQueue: .main)

    public init(serverURL: URL) {
        self.url = serverURL
    }

    public func connect(room: String, role: PeerRole) {
        let task = session.webSocketTask(with: url)
        self.task = task
        task.resume()
        receiveLoop()
        send(.join(room: room, role: role))
    }

    public func send(_ message: SignalMessage) {
        guard let task, let data = try? WireCoder.encode(message),
              let text = String(data: data, encoding: .utf8) else { return }
        task.send(.string(text)) { [weak self] error in
            if let error { self?.onDisconnect?(error) }
        }
    }

    public func disconnect() {
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
    }

    private func receiveLoop() {
        task?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let frame):
                let data: Data?
                switch frame {
                case .string(let s): data = s.data(using: .utf8)
                case .data(let d): data = d
                @unknown default: data = nil
                }
                if let data, let msg = try? WireCoder.decode(SignalMessage.self, from: data) {
                    self.onMessage?(msg)
                }
                self.receiveLoop()
            case .failure(let error):
                self.onDisconnect?(error)
            }
        }
    }
}
