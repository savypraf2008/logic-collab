# User guide

## 1. Install (both people)

Send the zip from `scripts/package.sh` (Google Drive, Dropbox, WeTransfer, a GitHub Release…). The recipient follows `READ ME FIRST.txt` inside it:

1. Drag **Logic Collab.app** to Applications and double-click it. macOS blocks it the first time because it isn't signed with a paid Apple certificate.
2. **System Settings ▸ Privacy & Security** → scroll down → **Open Anyway**.
3. When asked **"Accept incoming network connections?"** click **Allow**. If this is denied, connections silently fail. (Fix later in System Settings ▸ Network ▸ Firewall ▸ Options.)

Everyone should wear **headphones**.

## 2. Connect

**Quick (codes):** Host → **Invite someone** → send the `LCI1-…` code; the guest clicks **Join**, pastes it, sends back the `LCR1-…` response; the host pastes it next to that person → **Connect**. Repeat **Invite someone** for up to **4 guests**.

**Permanent room (same link every time):** Host types a room name under *Permanent room* → **Open my room** and shares the link once. Guests open the link (or paste it under **Join**) whenever the room is open and connect automatically, with no codes. Links look like `https://savypraf2008.github.io/logic-collab/room.html#praful-studio?k=…` or `logiccollab://room/praful-studio?k=…`. The `k=` part is the room's secret; only people with the full link can join. Rooms use the free ntfy.sh relay only to swap the encrypted connection codes. All audio, video and files go directly between Macs.

## 3. In a session

- **Floating control bar**: connection dot + round trip, DAW level, mic (click = mute; right-click → push-to-talk), control, record, **mixer**, always-on-top.
- **Mixer** (button on the bar or main window): your own listening levels with **mute** and **solo**, like a console.
  - Guest: host's DAW, host's voice, every other guest's voice, *Me (input monitor)*
  - Host: each guest's voice and each guest's live instrument
- **DAW audio** reaches guests as lossless PCM: 24-bit by default, 16-bit for slow links, or **32-bit float** (bit-exact) in Settings.
- **Remote control (editing the host's Logic)**: host clicks **Give control** next to a person (or leaves *Accept control requests* on and they click **Request control**). Their mouse, scroll and shortcuts (Cmd/Opt/Ctrl/Shift) go to the host's Mac. The host moving their own mouse takes control back. One person at a time.
- **Files**: drop stems, bounces or a whole Logic project (folders are zipped and unzipped automatically) on *Takes & files*. Host → every guest; guest → host. Received files land in `~/Music/Logic Collab/Received/`.

## Monitoring: who hears what, and when

Sound takes time to cross the internet (roughly 80–200 ms one way to India or Australia, plus a small buffer). The app is built around that:

| Who | Hears | Delay |
|---|---|---|
| **Guest** | Host's DAW | ~100–250 ms behind the host. The guest doesn't notice: the music is simply what they play along to. |
| **Guest** | **Themselves** | **~0 ms**, via their interface's *direct monitoring* switch, or *Me (input monitor)* in the Mixer (~5–10 ms, all on their own Mac). **Never through the host.** |
| **Host** | The guest's live playing | One full round trip late (≈2× the above), so it sounds slightly behind the beat. That's physics; the *recording* is corrected (below). |
| Everyone | Talking | Like a phone call: short pauses between turns. |

So the guest plays **in time with what they hear**, and the app knows exactly what they heard (every audio packet carries the host's clock). That's why recordings can be put back exactly on the beat, even though the host hears them late live.

**Guest rule of thumb:** headphones, direct monitoring on, and keep the host's DAW in your mix. Don't ask the host to monitor you through Logic: you'd hear yourself echo ~half a second late. The host should turn *Input Monitoring* off on guest tracks.

## 4. Recording a guest take

1. Guest: choose the audio interface under **Record from** (and **Stereo** if needed).
2. Either person presses **Record guest take**, then the host presses **Play** (or Record) in Logic.
3. The guest performs to what they hear and presses **Stop take** when done. Either side can stop.
4. The guest's Mac records a **24-bit WAV at the interface's native rate**, untouched by voice processing or compression, and sends it to the host. Host: `~/Music/Logic Collab/Takes/`. Guest keeps a backup in `~/Music/Logic Collab/My Takes/`.

Network delay doesn't affect the recording: it's timed against what the guest *heard*, not when it arrived.

## Placing takes in Logic

The app stamps each WAV with a Broadcast-WAV timestamp so Logic can put it exactly where it was performed. That needs Logic's timecode, so do this one-time setup on the **host** Mac:

1. **Audio MIDI Setup** (in Applications ▸ Utilities) → *Window ▸ Show MIDI Studio* → double-click **IAC Driver** → tick **Device is online** → Apply.
2. In Logic: **File ▸ Project Settings ▸ Synchronization ▸ MIDI** → tick **Transmit MTC**, destination **IAC Driver Bus 1**. (Per project; save it in your template.)
3. In Logic Collab, the session panel shows *"Receiving Logic's timecode"* while Logic plays.

Then for each take: drag the WAV from Finder onto an audio track, keep the region selected, and choose **Edit ▸ Move ▸ To Recorded Position**.

**Fine-tuning.** Do one test take where the guest claps on the click. If takes land consistently early or late, adjust *Take placement offset* in Settings (host). One take = one pass: keep Logic playing from when you press Play until the take stops.

Without MTC the take is still saved, just not auto-placed: drag it in and line it up by ear.

## 5. Testing alone on one Mac

You can run two copies of the app on one Mac, one as host and one as guest:

```bash
open -n "/Applications/Logic Collab.app"
```

Run that twice (or `open -n build/DerivedData/Build/Products/Debug/LogicCollab.app` for a dev build). Then:
- Settings ▸ turn **off** "Take control back when I touch my mouse" (both copies share one mouse).
- The host copy hides all Logic Collab windows and audio from the capture, so you won't get a hall-of-mirrors effect or feedback.
- Use headphones. Both copies use the same mic.

## Troubleshooting

| Problem | Fix |
|---|---|
| Codes swapped but never connects | Someone's on campus/office Wi-Fi, a VPN, or a phone hotspot (strict NAT). Try home Wi-Fi, turn off the VPN, or add a TURN server in Settings on **both** Macs, then make new codes. Also check the firewall prompt was allowed. |
| Audio crackles | Host: Settings → 16-bit, screen bitrate 2–3 Mbit/s. The guest's buffer grows automatically after a glitch. |
| Black screen on guest | Host: grant Screen & System Audio Recording, then quit and reopen the app. |
| Guest can't control | Host: allow Accessibility for Logic Collab, and turn on *Allow guest to control my Mac*. |
| Every rebuild re-asks for permissions | Expected with free ad-hoc signing: macOS ties permissions to the exact build. |
