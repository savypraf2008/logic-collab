import CollabProtocol
import SwiftUI

struct LobbyView: View {
    @EnvironmentObject var session: SessionViewModel
    @Environment(\.openWindow) private var openWindow
    @State private var codeInput = ""

    var body: some View {
        VStack(spacing: 20) {
            Text("Logic Collab")
                .font(.system(size: 28, weight: .bold))
            Text("Peer-to-peer DAW sessions")
                .foregroundStyle(.secondary)

            if session.state == .idle {
                Button("Host a session") {
                    session.host()
                    openWindow(id: "control-bar")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                HStack {
                    TextField("Room code (e.g. K7Q-M2X)", text: $codeInput)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 220)
                    Button("Join") {
                        if let code = RoomCode.normalize(codeInput) {
                            session.join(room: code, as: .guest)
                            openWindow(id: "control-bar")
                        }
                    }
                    .disabled(RoomCode.normalize(codeInput) == nil)
                }
            } else {
                VStack(spacing: 8) {
                    Text(session.roomCode)
                        .font(.system(size: 40, weight: .bold, design: .monospaced))
                        .textSelection(.enabled)
                    Text(session.state.rawValue)
                        .foregroundStyle(.secondary)
                    Button("Leave", role: .destructive) { session.leave() }
                }
            }
        }
        .padding(32)
    }
}
