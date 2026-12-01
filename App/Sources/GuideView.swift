import SwiftUI

/// Which guide page to show (menu items deep-link into it).
final class GuideState: ObservableObject {
    static let shared = GuideState()
    @Published var page: GuidePage = .hostQuick
}

enum GuidePage: String, CaseIterable, Identifiable {
    case hostQuick, hostDetailed, guestQuick, guestDetailed, whoNeedsWhat, troubleshooting
    var id: String { rawValue }

    var title: String {
        switch self {
        case .hostQuick: "Quick setup"
        case .hostDetailed: "Detailed setup"
        case .guestQuick: "Quick setup"
        case .guestDetailed: "Detailed setup"
        case .whoNeedsWhat: "Who needs what"
        case .troubleshooting: "Troubleshooting"
        }
    }

    var icon: String {
        switch self {
        case .hostQuick, .guestQuick: "bolt.fill"
        case .hostDetailed, .guestDetailed: "list.bullet.rectangle"
        case .whoNeedsWhat: "checklist"
        case .troubleshooting: "wrench.and.screwdriver.fill"
        }
    }
}

/// Help ▸ How to Use Logic Collab.
struct GuideWindow: View {
    @ObservedObject var state = GuideState.shared

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { state.page }, set: { if let p = $0 { state.page = p } })) {
                Section("Hosting (you have Logic)") {
                    row(.hostQuick); row(.hostDetailed)
                }
                Section("Joining (guest)") {
                    row(.guestQuick); row(.guestDetailed)
                }
                Section("Everyone") {
                    row(.whoNeedsWhat); row(.troubleshooting)
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 220)
            .scrollContentBackground(.hidden)
            .background(Theme.surface)
        } detail: {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    page
                }
                .padding(28)
                .frame(maxWidth: 760, alignment: .leading)
            }
            .background(Theme.background)
        }
        .frame(minWidth: 820, minHeight: 560)
        .themedWindow()
    }

    private func row(_ p: GuidePage) -> some View {
        Label(p.title, systemImage: p.icon).tag(p)
    }

    @ViewBuilder private var page: some View {
        switch state.page {
        case .hostQuick: HostQuick()
        case .hostDetailed: HostDetailed()
        case .guestQuick: GuestQuick()
        case .guestDetailed: GuestDetailed()
        case .whoNeedsWhat: WhoNeedsWhat()
        case .troubleshooting: Troubleshooting()
        }
    }
}

// MARK: - Building blocks

private struct PageTitle: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 26, weight: .heavy))
                .foregroundStyle(LinearGradient(colors: [.white, Theme.purpleBright], startPoint: .leading, endPoint: .trailing))
            Text(subtitle).foregroundStyle(Theme.textSecondary)
        }
    }
}

private struct Step: View {
    let n: Int
    let title: String
    let detail: LocalizedStringKey
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)").font(.headline).frame(width: 28, height: 28)
                .background(Circle().fill(Theme.purple))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(Theme.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct Topic: View {
    let title: String
    let icon: String
    let lines: [LocalizedStringKey]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.headline).foregroundStyle(Theme.purpleBright)
            ForEach(lines.indices, id: \.self) { i in
                HStack(alignment: .top, spacing: 8) {
                    Text("•").foregroundStyle(Theme.purple)
                    Text(lines[i]).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

private struct Tip: View {
    let text: LocalizedStringKey
    var body: some View {
        Label(text, systemImage: "lightbulb.fill")
            .font(.callout)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.purple.opacity(0.15)))
    }
}

// MARK: - Host

private struct HostQuick: View {
    var body: some View {
        PageTitle(title: "Host: quick setup", subtitle: "You have the Logic project open. About 2 minutes the first time.")
        Step(n: 1, title: "Check your connection", detail: "**Session ▸ Network Check…** tells you in 10 seconds if your internet is ready and how many guests you can host. Ask your guest to run it too.")
        Step(n: 2, title: "Put on headphones", detail: "Otherwise your mic picks up your speakers and everyone hears an echo.")
        Step(n: 3, title: "Click Host", detail: "Allow **Screen & System Audio Recording** when asked (use **Open Settings**, turn Logic Collab on, then **Quit & Reopen**). Allow the **Microphone** too.")
        Step(n: 4, title: "Invite someone", detail: "Click **Invite someone** and send the code that starts with **LCI1-** over iMessage, WhatsApp or email. Or open a **Permanent room** from the main screen and send its link once; then nobody swaps codes again.")
        Step(n: 5, title: "Paste their response", detail: "They send back a code starting with **LCR1-**. Paste it next to their name and click **Connect**. Allow **incoming network connections** if macOS asks.")
        Step(n: 6, title: "Make music", detail: "They now see your screen and hear Logic. Talk through your mics. Press **Record lossless take** to record them in full quality on their Mac; the WAV comes to you.")
        Tip(text: "Want to record them live onto a Logic track, hear them in time with the music, or let them play your instruments over MIDI? See **Detailed setup**.")
    }
}

private struct HostDetailed: View {
    var body: some View {
        PageTitle(title: "Host: detailed setup", subtitle: "Everything a host can do, and the one-time settings each needs.")
        Topic(title: "Permissions (once)", icon: "lock.shield", lines: [
            "**Screen & System Audio Recording**: share your screen and Logic's sound. Needs **Quit & Reopen** after turning on.",
            "**Microphone**: talkback. **Camera**: optional webcam.",
            "**Accessibility**: only if guests may control your Mac.",
            "Permissions stay granted through updates.",
        ])
        Topic(title: "Free audio drivers (once)", icon: "cable.connector", lines: [
            "Install BlackHole in Terminal: `brew install --cask blackhole-16ch blackhole-2ch`",
            "**BlackHole 16ch** carries guests' live audio into Logic (each guest gets their own inputs).",
            "**BlackHole 2ch** is used by **Studio sync**.",
            "Only the host needs these. Guests never do.",
        ])
        Topic(title: "Record guests live onto Logic tracks", icon: "waveform.badge.plus", lines: [
            "Logic ▸ Settings ▸ Audio ▸ Devices ▸ **Input Device: BlackHole 16ch** (or an Aggregate Device with your interface + BlackHole 16ch).",
            "The guest turns on **Send live into …'s DAW**. Next to their name you'll see e.g. **BlackHole 16ch inputs 1–2**: make a track with that input and record-enable it.",
            "Turn **off** Input Monitoring on guest tracks (they'd hear themselves echo).",
            "Their audio arrives a fixed amount late, shown next to their name (e.g. 430 ms). After recording, select their region and set **Region ▸ Delay** to the number shown (e.g. −430 ms).",
        ])
        Topic(title: "Guests' MIDI keyboards", icon: "pianokeys", lines: [
            "When a guest turns on **Send my MIDI controller**, a MIDI input named **Logic Collab – <name>** appears in Logic.",
            "Select it on a software-instrument track (or leave the track on All inputs). Same Region Delay fix as audio.",
        ])
        Topic(title: "Studio sync: hear guests and the music together", icon: "metronome.fill", lines: [
            "One time: Logic ▸ Settings ▸ Audio ▸ Devices ▸ **Output Device: BlackHole 2ch**. Logic Collab then plays Logic in your headphones.",
            "Switch it with the **SYNC** pill on the control bar, **Session ▸ Studio Sync**, or **⌃⌥⌘Y** from inside Logic (you'll hear a click).",
            "On: beat and guests line up, about half a second behind Logic's playhead. Off: Logic near-live, guests late. Turn it off for detailed editing.",
        ])
        Topic(title: "Lossless takes placed automatically", icon: "record.circle", lines: [
            "**Record lossless take** records every guest on their own Mac (24-bit, or 32-bit float in Settings), so there are no network glitches.",
            "To auto-place: Audio MIDI Setup ▸ MIDI Studio ▸ **IAC Driver ▸ Device is online**; Logic ▸ Project Settings ▸ Synchronization ▸ MIDI ▸ **Transmit MTC** to IAC Driver Bus 1.",
            "Takes land in Music ▸ Logic Collab ▸ Takes. Drag one onto a track, then **Edit ▸ Move ▸ To Recorded Position**.",
        ])
        Topic(title: "People, rooms and control", icon: "person.3.fill", lines: [
            "Up to **4 guests**: click **Invite someone** for each. Guests hear each other's talkback.",
            "**Permanent room**: type a name on the main screen ▸ **Open my room**, share the link once. Guests join automatically whenever the room is open.",
            "**Give control** next to a guest lets them edit your Logic (mouse, keys, shortcuts). Move your own mouse to take it back.",
        ])
        Topic(title: "Cameras, mixer, files", icon: "rectangle.3.group", lines: [
            "**Cameras**: pick a camera in the Cameras window, Session ▸ Camera, or right-click the camera button. It switches instantly.",
            "**Mixer**: your listening levels with mute and solo per person. Recording isn't affected.",
            "**Files**: drop stems, bounces or a whole Logic project on **Takes & files**. Folders are zipped and unzipped automatically.",
        ])
        Topic(title: "Quality and network", icon: "gauge.with.dots.needle.33percent", lines: [
            "Settings ▸ Audio quality: 24-bit (default), 16-bit for slow links, or 32-bit float. Lower the screen bitrate if video stutters.",
            "With 4 guests, budget about 8 Mbit/s of upload per guest.",
            "Can't connect from campus or office Wi-Fi, a VPN or a phone hotspot? Add a TURN server in Settings (on both Macs).",
        ])
    }
}

// MARK: - Guest

private struct GuestQuick: View {
    var body: some View {
        PageTitle(title: "Guest: quick setup", subtitle: "You don't need Logic or any other software. About 1 minute.")
        Step(n: 1, title: "Headphones on, instrument plugged in", detail: "Connect your audio interface, mic or MIDI keyboard before you join. Run **Session ▸ Network Check…** once to make sure your internet is ready.")
        Step(n: 2, title: "Click Join", detail: "Paste the **LCI1-** code the host sent you and click **Create my response code**. Got a **room link** instead? Just open it, or paste it here.")
        Step(n: 3, title: "Send your response", detail: "Copy the **LCR1-** code and send it back to the host. When they paste it, you're connected and their screen opens. Allow the **Microphone** and **incoming connections** if asked.")
        Step(n: 4, title: "Pick your interface", detail: "Under **My instrument / mic**, choose your interface and the input buttons (1, 2, …) you're plugged into.")
        Step(n: 5, title: "Play", detail: "You'll hear the host's music and yourself in time. To be recorded: press **Record lossless take**, or turn on **Send live into …'s DAW** if the host is recording you live.")
        Tip(text: "Hearing yourself twice? Your interface's direct-monitor knob already plays you back. Turn off **Hear myself instantly**.")
    }
}

private struct GuestDetailed: View {
    var body: some View {
        PageTitle(title: "Guest: detailed setup", subtitle: "How your sound gets into the host's Logic, and everything you can do.")
        Topic(title: "What you need", icon: "checklist", lines: [
            "This app, headphones, and whatever you play: an interface, a USB mic, or a MIDI keyboard.",
            "No Logic, no DAW, no BlackHole. Your app sends your audio and MIDI straight into the host's Logic.",
        ])
        Topic(title: "Your inputs", icon: "slider.horizontal.3", lines: [
            "Choose your interface, then click the input numbers you use (e.g. 1 for a mic, 1+2 for stereo keys).",
            "Up to 4 inputs go live to the host; lossless takes record every input you select.",
            "Several interfaces? Combine them into an **Aggregate Device** in Audio MIDI Setup and pick that.",
        ])
        Topic(title: "Hearing yourself in time", icon: "headphones", lines: [
            "**Hear myself instantly** (on by default) plays your input back on your own Mac in a few ms, in time with the music you're receiving.",
            "Or use your interface's direct-monitor knob and switch that off.",
            "Never monitor yourself through the host: you'd hear yourself about half a second late.",
            "Play to what **you** hear. The app tells the host exactly which moment you heard, so your recording lines up on their side.",
        ])
        Topic(title: "Two ways to be recorded", icon: "record.circle", lines: [
            "**Record lossless take**: recorded on your Mac in full quality (no internet involved), then sent to the host and placed on their timeline.",
            "**Send live into …'s DAW**: your audio streams into the host's Logic as you play, so they can record you on a track straight away. The app shows which inputs you arrive on.",
        ])
        Topic(title: "MIDI keyboards and pads", icon: "pianokeys", lines: [
            "Turn on **Send my MIDI controller**. Every connected MIDI device is sent; the host plays their software instruments from your keys.",
        ])
        Topic(title: "Seeing and controlling the host's Logic", icon: "cursorarrow.click.2", lines: [
            "The host's screen opens in its own window. Click **Request control** to edit their Logic with your mouse and keyboard, including shortcuts like ⌘S.",
            "The host can take control back at any time.",
        ])
        Topic(title: "Cameras, mixer, files", icon: "rectangle.3.group", lines: [
            "Turn your camera on with the camera button; choose which one in the Cameras window or by right-clicking the button.",
            "**Mixer**: balance the host's music, their voice, other guests, and yourself.",
            "Drop audio files or folders on **Takes & files** to send them to the host. Received files land in Music ▸ Logic Collab ▸ Received.",
        ])
    }
}

// MARK: - Everyone

private struct WhoNeedsWhat: View {
    var body: some View {
        PageTitle(title: "Who needs what", subtitle: "Only the host needs Logic and the free audio drivers.")
        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 10) {
            GridRow { Text("").bold(); Text("Host").bold(); Text("Guest").bold() }
            Divider().gridCellColumns(3)
            GridRow { Text("Logic Collab + headphones"); Text("Yes"); Text("Yes") }
            GridRow { Text("Logic Pro"); Text("Yes"); Text("No").foregroundStyle(Theme.purpleBright) }
            GridRow { Text("BlackHole 16ch"); Text("To record guests live"); Text("No").foregroundStyle(Theme.purpleBright) }
            GridRow { Text("BlackHole 2ch"); Text("For studio sync"); Text("No").foregroundStyle(Theme.purpleBright) }
            GridRow { Text("Audio interface / MIDI keyboard"); Text("Optional"); Text("Whatever they play") }
        }
        .padding(16)
        .card()
        Tip(text: "Updates install themselves: when a new version is out, click **Install & Restart** in the banner. You always keep one copy of the app.")
    }
}

private struct Troubleshooting: View {
    var body: some View {
        PageTitle(title: "Troubleshooting", subtitle: "The usual fixes.")
        Topic(title: "Check your network first", icon: "network", lines: [
            "**Session ▸ Network Check…** tests Wi-Fi vs cable, VPNs, whether direct connections work, latency, jitter, packet loss and speed, and tells you what to fix.",
            "During a session, each person has a **connection light**: green = good, yellow = some delay or loss, red = unstable. Hover it for details. The control-bar dot shows the worst one.",
        ])
        Topic(title: "Can't connect", icon: "wifi.exclamationmark", lines: [
            "Both people click **Leave** and swap fresh codes (each code works once).",
            "Campus or office Wi-Fi, a VPN, or a phone hotspot often blocks direct connections: try home Wi-Fi, or add a TURN server in Settings on both Macs.",
            "Make sure **incoming connections** were allowed (System Settings ▸ Network ▸ Firewall ▸ Options).",
        ])
        Topic(title: "Keeps asking for Screen Recording", icon: "rectangle.dashed.badge.record", lines: [
            "Turn Logic Collab **off and on** in Privacy & Security ▸ Screen & System Audio Recording, then use **Quit & Reopen**.",
        ])
        Topic(title: "Sound problems", icon: "speaker.wave.2", lines: [
            "Echo: everyone wears headphones; host turns off Input Monitoring on guest tracks.",
            "Crackles: host picks 16-bit and a lower screen bitrate in Settings.",
            "Guest sounds late on the host's side: expected. Use **Studio sync** to hear them in time, and the **Region ▸ Delay** number to line up recordings.",
        ])
        Topic(title: "Other", icon: "questionmark.circle", lines: [
            "Blank Dock icon after updating: quit the app, run `rm -f \"$(getconf DARWIN_USER_CACHE_DIR)/com.apple.dock.iconcache\"; killall Dock` in Terminal, and reopen.",
            "Grey icon: that's your Mac's icon style (System Settings ▸ Appearance ▸ Icon & widget style).",
        ])
    }
}
