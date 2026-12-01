import SwiftUI

/// Shown at the top of the main window when a newer version exists.
struct UpdateBanner: View {
    @ObservedObject var updater = Updater.shared
    @EnvironmentObject var session: SessionViewModel

    var body: some View {
        switch updater.state {
        case .available(let r):
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill").font(.title2).foregroundStyle(Theme.purpleBright)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Logic Collab \(r.version) is available").font(.headline)
                    Text(session.phase == .lobby
                         ? "Installs over this copy and reopens in a few seconds (you're on \(updater.currentVersion))."
                         : "Finish or leave the session to install.")
                        .font(.caption).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                if let page = r.page { Link("What's new", destination: page).font(.caption) }
                Button("Install & Restart") { Task { await updater.install() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(session.phase != .lobby)
            }
            .padding(12)
            .card(glow: true)
        case .downloading(let p):
            HStack {
                Text("Downloading update…").font(.callout)
                ProgressView(value: p).frame(maxWidth: 240)
            }
            .padding(12).card()
        case .installing:
            HStack {
                ProgressView().controlSize(.small)
                Text("Installing. Logic Collab will reopen by itself.").font(.callout)
            }
            .padding(12).card()
        case .failed(let message):
            HStack {
                Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout)
                Spacer()
                Button("Retry") { Task { await updater.check(userInitiated: true) } }
            }
            .padding(12).card()
        default:
            EmptyView()
        }
    }
}
