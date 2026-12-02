import AppKit
import SwiftUI

@main
struct LogicCollabApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var session = SessionViewModel()

    init() {
        NSApplication.shared.appearance = NSAppearance(named: .darkAqua)
        if CommandLine.arguments.contains("--self-test") {
            Task { @MainActor in await SelfTest.run() }
        }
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
                NetworkCheckMenuItem()
                Divider()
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
                GuideMenuItems()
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

        Window("Network Check", id: "network") {
            NetworkCheckWindow()
        }
        .defaultSize(width: 620, height: 720)

        Window("How to Use Logic Collab", id: "guide") {
            GuideWindow()
        }
        .defaultSize(width: 980, height: 680)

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

/// Help menu: "How to Use" with direct entries for hosts and guests.
struct GuideMenuItems: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("How to Use Logic Collab") { show(.hostQuick) }
            .keyboardShortcut("/", modifiers: [.command, .shift])
        Divider()
        Section("Hosting") {
            Button("Host: Quick Setup") { show(.hostQuick) }
            Button("Host: Detailed Setup") { show(.hostDetailed) }
        }
        Section("Joining") {
            Button("Guest: Quick Setup") { show(.guestQuick) }
            Button("Guest: Detailed Setup") { show(.guestDetailed) }
        }
        Divider()
        Button("Who Needs What") { show(.whoNeedsWhat) }
        Button("Troubleshooting") { show(.troubleshooting) }
        Divider()
        Link("Online User Guide", destination: URL(string: "https://github.com/savypraf2008/logic-collab/blob/main/docs/USER_GUIDE.md")!)
    }

    private func show(_ page: GuidePage) {
        GuideState.shared.page = page
        openWindow(id: "guide")
    }
}

struct NetworkCheckMenuItem: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Network Check…") { openWindow(id: "network") }
            .keyboardShortcut("n", modifiers: [.command, .option])
    }
}

/// Warns before quitting while Logic's sound is routed through the app.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard AppSettings.shared.routeLogicThroughApp, !Updater.isInstalling,
              !CommandLine.arguments.contains("--self-test") else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Logic will go silent"
        alert.informativeText = "Logic's sound plays through Logic Collab (Logic ▸ Settings ▸ Audio ▸ Output Device is BlackHole 2ch). After you quit, set Logic's Output Device back to your interface to hear it."
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }
}
