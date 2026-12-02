import CollabProtocol
import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings = AppSettings.shared

    var body: some View {
        Form {
            Section("You") {
                TextField("Display name", text: settings.$displayName)
                Toggle("Check for updates automatically", isOn: settings.$autoUpdateCheck)
                Text("Version \(Updater.shared.currentVersion). Updates install over this copy; you never get a second app.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Picker("DAW audio quality", selection: settings.$dawFormatRaw) {
                    Text("Automatic (recommended)").tag(0)
                    Text("Opus 256k, compressed (≈0.25 Mbit/s)").tag(Int(AudioPacket.Format.opus.rawValue))
                    Text("Lossless 24-bit (≈2.3 Mbit/s)").tag(Int(AudioPacket.Format.pcm24.rawValue))
                    Text("Lossless 16-bit (≈1.5 Mbit/s)").tag(Int(AudioPacket.Format.pcm16.rawValue))
                    Text("32-bit float, bit-exact (≈3.1 Mbit/s)").tag(Int(AudioPacket.Format.float32.rawValue))
                }
                Toggle("Record guest takes as 32-bit float WAV", isOn: settings.$takeFloat32)
                HStack {
                    Text("Max screen bitrate")
                    Slider(value: settings.$videoMbps, in: 1...12, step: 1)
                    Text("\(Int(settings.videoMbps)) Mbit/s").monospacedDigit().frame(width: 80, alignment: .trailing)
                }
            } header: {
                Text("Audio quality")
            } footer: {
                Text("Automatic starts from your last Network Check and switches between lossless 24-bit, 16-bit and Opus as your connection allows, lowering the screen bitrate first so audio never drops out. Pick a fixed format to force it. Applies to the next session. The same format is used for guests' live input. With 4 guests the host uploads one stream per guest: budget ~8 Mbit/s each at 24-bit.")
            }

            Section {
                Toggle("Take control back when I touch my mouse or keyboard", isOn: settings.$hostOverride)
                HStack {
                    Text("Take placement offset")
                    Slider(value: settings.$syncOffsetMs, in: -200...200, step: 1)
                    Text("\(Int(settings.syncOffsetMs)) ms").monospacedDigit().frame(width: 60, alignment: .trailing)
                }
            } header: {
                Text("Host")
            } footer: {
                Text("Turn off the takeover option when testing two copies on one Mac (it's the same mouse). Use the offset if takes consistently land a little early or late.")
            }

            Section {
                TextField("TURN URL(s), comma-separated", text: settings.$turnURL, prompt: Text("turn:relay.example.com:3478"))
                TextField("Username", text: settings.$turnUsername)
                SecureField("Credential", text: settings.$turnCredential)
            } header: {
                Text("Network (optional)")
            } footer: {
                Text("Most home connections work without this. If codes are exchanged but it never connects (campus/office Wi-Fi, some mobile carriers), add a TURN relay. Both people need the same settings.")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .themedWindow()
        .frame(width: 520, height: 560)
    }
}
