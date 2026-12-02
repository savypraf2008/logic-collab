import Diagnostics
import SwiftUI

/// Session ▸ Network Check… : test your connection before a session.
@MainActor
final class NetworkCheckModel: ObservableObject {
    static let shared = NetworkCheckModel()
    @Published var running = false
    @Published var step = ""
    @Published var report: NetworkCheck.Report?
    @Published var ranAt: Date?

    func run() {
        guard !running else { return }
        running = true
        report = nil
        Task {
            let r = await NetworkCheck.run { s in Task { @MainActor in NetworkCheckModel.shared.step = s } }
            report = r
            ranAt = Date()
            if let up = r.uploadMbps { AppSettings.shared.lastUploadMbps = up }
            running = false
        }
    }
}

struct NetworkCheckWindow: View {
    @ObservedObject var model = NetworkCheckModel.shared
    @ObservedObject var settings = AppSettings.shared
    @State private var applied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Network Check").font(.system(size: 24, weight: .heavy)).foregroundStyle(Theme.purpleBright)
                        Text("Run it before a session, on both Macs. Takes about 10 seconds.")
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Button(model.report == nil ? "Run check" : "Run again") { applied = false; model.run() }
                        .buttonStyle(.borderedProminent).controlSize(.large).disabled(model.running)
                }

                if model.running {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text(model.step).foregroundStyle(Theme.textSecondary) }
                }

                if let r = model.report {
                    overall(r)
                    ForEach(r.items) { ItemRow(item: $0) }
                    recommendations(r)
                }

                Text("Measures UDP to Cloudflare/Google STUN servers (the same path sessions use) and speed with Cloudflare's public speed test. Nothing about you is sent.")
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            .padding(24)
        }
        .frame(minWidth: 560, minHeight: 520)
        .themedWindow()
        .task { if model.report == nil && !model.running { model.run() } }
    }

    private func overall(_ r: NetworkCheck.Report) -> some View {
        let v = r.overall
        let (title, text): (String, String) = switch v {
        case .good: ("Ready", "Your connection is good for sessions.")
        case .ok: ("Good to go", "Fine for sessions. See the notes below for small improvements.")
        case .risky: ("Risky", "Sessions may glitch. Fix the items marked Risky below.")
        case .bad: ("Not ready", "Fix the items marked Bad below before a session.")
        }
        return HStack(spacing: 14) {
            Circle().fill(color(v)).frame(width: 22, height: 22).shadow(color: color(v).opacity(0.8), radius: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.bold())
                Text(text).foregroundStyle(Theme.textSecondary)
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).card(glow: true)
    }

    @ViewBuilder private func recommendations(_ r: NetworkCheck.Report) -> some View {
        if let up = r.uploadMbps {
            let full = r.guestsSupported(perGuestMbps: NetworkCheck.hostPerGuestMbps)
            let low = r.guestsSupported(perGuestMbps: NetworkCheck.hostPerGuestLowMbps)
            GroupBox("If you host") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(LocalizedStringKey(full > 0
                         ? "Your upload (\(String(format: "%.0f", up)) Mbit/s) carries **\(full) guest\(full == 1 ? "" : "s")** at full quality\(low > full ? ", or **\(low)** with lighter settings" : "")."
                         : low > 0 ? "At full quality your upload is too slow to host. With lighter settings it carries **\(low) guest\(low == 1 ? "" : "s")**."
                                   : "Your upload is too slow to host. You can still join as a guest."))
                    if full < 1 && low > 0 {
                        HStack {
                            Text("Lighter settings: automatic audio quality, 2 Mbit/s screen.").font(.caption).foregroundStyle(Theme.textSecondary)
                            Spacer()
                            Button(applied ? "Applied ✓" : "Apply lighter settings") {
                                settings.dawFormatRaw = 0   // Automatic
                                settings.videoMbps = 2
                                applied = true
                            }
                            .disabled(applied)
                        }
                    }
                }
            }
        }
    }
}

private struct ItemRow: View {
    let item: NetworkCheck.Item
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Circle().fill(color(item.verdict)).frame(width: 10, height: 10).padding(.top, 5)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(item.title).font(.headline)
                    Spacer()
                    Text(item.verdict.label).font(.caption.bold()).foregroundStyle(color(item.verdict))
                }
                Text(item.value).foregroundStyle(Theme.textSecondary)
                if let a = item.advice { Text(a).font(.callout).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .padding(12).card()
    }
}

func color(_ v: NetworkCheck.Verdict) -> Color {
    switch v { case .good: .green; case .ok: Theme.purpleBright; case .risky: .yellow; case .bad: .red }
}

func color(_ q: ConnectionQuality?) -> Color {
    switch q?.level { case .good?: .green; case .fair?: .yellow; case .poor?: .red; case nil: .gray }
}

/// Small light + text for a person's live connection.
struct QualityBadge: View {
    let quality: ConnectionQuality?
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color(quality)).frame(width: 9, height: 9).shadow(color: color(quality).opacity(0.8), radius: 4)
            Text(quality.map { label($0.level) + " · " + $0.summary } ?? "Measuring connection…")
                .font(.caption).foregroundStyle(Theme.textSecondary)
        }
        .help(quality?.advice ?? "Connection looks good.")
    }

    private func label(_ l: ConnectionQuality.Level) -> String {
        switch l { case .good: "Good"; case .fair: "Fair"; case .poor: "Poor" }
    }
}
