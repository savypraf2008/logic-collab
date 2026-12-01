import SwiftUI

/// Built-in mixer: what *you* hear. Levels, mute and solo per source; nothing
/// here changes what gets recorded in the DAW.
struct MixerView: View {
    @EnvironmentObject var session: SessionViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Mixer").font(.title3.weight(.heavy)).foregroundStyle(Theme.purpleBright)
            Text("Your listening levels only. Recording in Logic is unaffected.")
                .font(.caption).foregroundStyle(.secondary)
            if session.mixer.isEmpty {
                Text("Start or join a session first.").foregroundStyle(.secondary).padding(.vertical, 20)
            }
            ScrollView(.horizontal) {
                HStack(alignment: .bottom, spacing: 14) {
                    ForEach(session.mixer) { Strip(channel: $0) }
                    talkbackStrip
                }
                .padding(.vertical, 6)
            }
        }
        .padding(18)
        .frame(minWidth: 420, minHeight: 360)
        .themedWindow()
    }

    private var talkbackStrip: some View {
        VStack(spacing: 8) {
            Image(systemName: session.micOn ? "mic.fill" : "mic.slash.fill")
                .font(.title2)
                .foregroundStyle(session.micOn ? Theme.purpleBright : .secondary)
            Toggle("Talk", isOn: $session.micOn).toggleStyle(.button)
            Toggle("PTT", isOn: $session.pushToTalk).toggleStyle(.button).help("Push-to-talk: hold the mic button on the control bar")
            Text("My talkback").font(.caption).multilineTextAlignment(.center).frame(width: 80)
        }
        .padding(10)
        .card()
    }
}

private struct Strip: View {
    @EnvironmentObject var session: SessionViewModel
    let channel: MixerChannel

    var body: some View {
        VStack(spacing: 8) {
            HStack(alignment: .bottom, spacing: 6) {
                VerticalMeter(level: channel.peak)
                VerticalFader(value: Binding(get: { channel.volume }, set: { session.setMixer(channel.id, volume: $0) }))
            }
            .frame(height: 180)
            Text("\(Int(channel.volume * 100))%").font(.caption.monospacedDigit())
            HStack(spacing: 4) {
                Toggle("M", isOn: Binding(get: { channel.muted }, set: { session.setMixer(channel.id, muted: $0) }))
                    .toggleStyle(.button).tint(.orange)
                Toggle("S", isOn: Binding(get: { channel.solo }, set: { session.setMixer(channel.id, solo: $0) }))
                    .toggleStyle(.button).tint(.yellow)
            }
            .controlSize(.small)
            Text(channel.label).font(.caption).multilineTextAlignment(.center).frame(width: 90).lineLimit(2)
        }
        .padding(10)
        .card(glow: channel.solo)
    }
}

private struct VerticalFader: View {
    @Binding var value: Double

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .bottom) {
                Capsule().fill(Theme.surfaceRaised).frame(width: 6)
                Capsule().fill(LinearGradient(colors: [Theme.purpleDeep, Theme.purpleBright], startPoint: .bottom, endPoint: .top))
                    .frame(width: 6, height: g.size.height * value)
                    .shadow(color: Theme.purple.opacity(0.6), radius: 4)
                RoundedRectangle(cornerRadius: 4).fill(.white).frame(width: 26, height: 12)
                    .shadow(radius: 1)
                    .offset(y: -g.size.height * value + 6)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                value = min(1, max(0, 1 - v.location.y / g.size.height))
            })
        }
        .frame(width: 30)
    }
}

private struct VerticalMeter: View {
    let level: Float

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .bottom) {
                Capsule().fill(Theme.surfaceRaised)
                Capsule().fill(level > 0.98 ? Color.red : level > 0.7 ? Theme.purpleBright : Theme.purple)
                    .frame(height: g.size.height * CGFloat(min(1, sqrt(level))))
            }
        }
        .frame(width: 5)
    }
}
