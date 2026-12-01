import AppKit
import SwiftUI

@main
struct LogicCollabApp: App {
    @StateObject private var session = SessionViewModel()

    init() {
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
    }

    var body: some Scene {
        Window("Logic Collab", id: "main") {
            LobbyView()
                .environmentObject(session)
                .onOpenURL { url in
                    // logiccollab://room/<name>?k=<key>
                    if session.phase == .lobby || session.phase == .guestPastingInvite {
                        session.joinRoom(url.absoluteString)
                    }
                }
        }
        .handlesExternalEvents(matching: ["room"])
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    Task { await Updater.shared.check(userInitiated: true) }
                }
            }
            CommandMenu("Session") {
                Button(session.studioSync ? "Turn Studio Sync Off" : "Turn Studio Sync On") { session.toggleStudioSync() }
                    .keyboardShortcut("y", modifiers: [.command, .option, .control])
                    .disabled(session.phase != .hosting)
                Button(session.cameraOn ? "Turn Camera Off" : "Turn Camera On") { session.cameraOn.toggle() }
                Menu("Camera") {
                    ForEach(session.cameraDevices) { cam in
                        Button {
                            session.selectCamera(cam.id)
                        } label: {
                            if cam.id == session.selectedCameraID { Label(cam.name, systemImage: "checkmark") } else { Text(cam.name) }
                        }
                    }
                }
            }
            CommandGroup(replacing: .help) {
                Link("Placing takes in Logic (MTC setup)",
                     destination: URL(string: "https://github.com/savypraf2008/logic-collab/blob/main/docs/USER_GUIDE.md#placing-takes-in-logic")!)
                Link("User guide", destination: URL(string: "https://github.com/savypraf2008/logic-collab/blob/main/docs/USER_GUIDE.md")!)
            }
        }

        // Floating control bar, opened when a session starts.
        Window("Control Bar", id: "control-bar") {
            ControlBarView()
                .environmentObject(session)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultPosition(.top)

        // Guest: the host's screen.
        Window("Host Screen", id: "viewer") {
            ViewerWindow()
                .environmentObject(session)
        }
        .defaultSize(width: 1280, height: 800)

        Window("Cameras", id: "cameras") {
            CamerasWindow()
                .environmentObject(session)
        }
        .defaultSize(width: 720, height: 460)

        Window("Mixer", id: "mixer") {
            MixerView()
                .environmentObject(session)
        }
        .defaultSize(width: 560, height: 380)

        Settings {
            SettingsView()
        }
    }
}
