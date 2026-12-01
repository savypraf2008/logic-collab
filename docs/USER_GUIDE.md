# User guide

## 1. Install (both people)

Send the zip from `scripts/package.sh` (Google Drive, Dropbox, WeTransfer, a GitHub Release…). The recipient follows `READ ME FIRST.txt` inside it:

1. Drag **Logic Collab.app** to Applications and double-click it. macOS blocks it the first time because it isn't signed with a paid Apple certificate.
2. **System Settings ▸ Privacy & Security** → scroll down → **Open Anyway**.
3. When asked **"Accept incoming network connections?"** click **Allow**. If this is denied, connections silently fail. (Fix later in System Settings ▸ Network ▸ Firewall ▸ Options.)

Everyone should wear **headphones**.

## 2. Connect (no server, no accounts)

| Host (has the Logic project) | Guest |
|---|---|
| **Host** → copy the `LCI1-…` invite code → send it in any chat app | |
| | **Join** → paste invite → **Create my response code** → send the `LCR1-…` code back |
| Paste the response → **Connect** | Wait — the host's screen opens automatically |

Each pair of codes works once. To reconnect, both click **Leave** and repeat.

## 3. In a session

- **Floating control bar**: connection dot + round-trip ms, DAW level meter, mic (click = mute; right-click → push-to-talk, then hold), control, record, volume sliders (guest: DAW and Voice separately), pin = always on top.
- **DAW audio** reaches the guest as lossless PCM (24-bit by default) with an adaptive buffer, typically 80–200 ms behind the host on intercontinental links.
- **Remote control (guest edits the host's Logic)**: the host turns on *Let … control my Mac* (needs Accessibility permission once). Control passes to the guest immediately; their mouse, scroll and keyboard shortcuts (Cmd/Opt/Ctrl/Shift) then go to the host's Mac. The host moving their own mouse takes control back; the guest can click **Request control** to get it again.

## 3b. Recording the guest live, straight into Logic

The guest's instrument/mic streams losslessly into the host's Logic as an ordinary input, so the host records it on a normal audio track.

**Host, one time:** install the free BlackHole virtual audio device: `brew install --cask blackhole-2ch` (or the installer from existential.audio).

**Host, in Logic:**
1. *Logic Pro ▸ Settings ▸ Audio ▸ Devices* → **Input Device: BlackHole 2ch**. If you also record your own interface, make an Aggregate Device in Audio MIDI Setup with your interface + BlackHole 2ch and pick that.
2. New audio track → input **1** (mono) or **1–2** (stereo, if the guest ticked Stereo) of BlackHole. Record-enable it.
3. Turn **off** Input Monitoring on that track. Otherwise the guest hears themselves echo back half a second later. Use the app's *Hear them* slider to listen to the guest.

**Guest:** pick the interface under *Record from* and turn on **Send my input live into …'s Logic**. Use your interface's direct monitoring to hear yourself.

**Fixing the delay:** the guest plays in time with what they hear, but their sound has to travel back, so it reaches Logic late. The app locks that lateness to one exact number after 3 seconds and shows it, e.g. *"arrive exactly 430 ms late → set Region ▸ Delay to −430 ms"*. After recording, select the guest's region(s) and enter that value in the Region inspector's **Delay**. It stays the same all session unless you press *Re-measure delay*.

What the host hears live is still late relative to the beat (physics), but the recording lines up after the fix. For perfect, glitch-free quality on long or important takes, use **Record guest take** too: it records on the guest's Mac with no network involved.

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
