import CollabProtocol
import SwiftUI

@main
struct LogicCollabApp: App {
    @StateObject private var session = SessionViewModel()

    var body: some Scene {
        WindowGroup("Logic Collab") {
            LobbyView()
                .environmentObject(session)
                .frame(minWidth: 420, minHeight: 320)
                .onOpenURL { url in
                    // logiccollab://join/K7Q-M2X
                    if url.host == "join", let code = RoomCode.normalize(url.lastPathComponent) {
                        session.join(room: code, as: .guest)
                    }
                }
        }
        .windowStyle(.hiddenTitleBar)

        // Floating control bar, shown once a session starts.
        Window("Control Bar", id: "control-bar") {
            ControlBarView()
                .environmentObject(session)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.top)
    }
}
