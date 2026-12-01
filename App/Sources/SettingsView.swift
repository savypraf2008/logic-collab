import CollabProtocol
import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings = AppSettings.shared

    var body: some View {
        Form {
            Section("You") {
                TextField("Display name", text: settings.$displayName)
            }

            Section {
                Picker("DAW audio quality", selection: settings.$dawFormatRaw) {
                    Text("Lossless 24-bit (≈2.3 Mbit/s)").tag(Int(AudioPacket.Format.pcm24.rawValue))
                    Text("Lossless 16-bit (≈1.5 Mbit/s)").tag(Int(AudioPacket.Format.pcm16.rawValue))
                }
                HStack {
                    Text("Max screen bitrate")
                    Slider(value: settings.$videoMbps, in: 1...12, step: 1)
                    Text("\(Int(settings.videoMbps)) Mbit/s").monospacedDigit().frame(width: 80, alignment: .trailing)
                }
            } header: {
                Text("Host stream")
            } footer: {
                Text("If audio crackles or the screen stutters over a long-distance link, try 16-bit and 2–3 Mbit/s. Applies to the next session.")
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
        .frame(width: 520, height: 560)
    }
}
