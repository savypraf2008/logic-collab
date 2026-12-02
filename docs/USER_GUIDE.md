# User guide

## 1. Install (both people)

Send the zip from `scripts/package.sh` (Google Drive, Dropbox, WeTransfer, a GitHub Release…). The recipient follows `READ ME FIRST.txt` inside it:

1. Drag **Logic Collab.app** to Applications and double-click it. macOS blocks it the first time because it isn't signed with a paid Apple certificate.
2. **System Settings ▸ Privacy & Security** → scroll down → **Open Anyway**.
3. When asked **"Accept incoming network connections?"** click **Allow**. If this is denied, connections silently fail. (Fix later in System Settings ▸ Network ▸ Firewall ▸ Options.)

Everyone should wear **headphones**.

**Updates:** Logic Collab checks GitHub for new versions when it opens (and every 6 hours). When one is out, a banner appears: click **Install & Restart** and it replaces itself in place, so you keep one app at the same location. You can also use *Logic Collab ▸ Check for Updates…*. From 0.3.2 on, updates keep your Screen Recording / Microphone / Camera / Accessibility permissions (every release is signed with the same Logic Collab certificate). Coming from 0.3.1 or older, you grant them one last time.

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

## Who needs what

| | Host (has the Logic project) | Guest |
|---|---|---|
| Logic Collab app | ✅ | ✅ |
| Headphones | ✅ | ✅ |
| Logic Pro / any DAW | ✅ | **Not needed** |
| BlackHole 16ch | Only to record guests live into Logic | **Not needed** |
| BlackHole 2ch | Only for studio sync | **Not needed** |

A guest's app reads their audio interface/mic and MIDI controller directly and streams them to the host. On the host's Mac they appear as BlackHole inputs and a MIDI port named *Logic Collab – <guest>*, so the guest plays and records into the host's Logic without owning Logic. Lossless takes are recorded by the app itself on the guest's Mac.

## Audio quality on slow connections

Settings ▸ Audio quality defaults to **Automatic**. It starts from your last Network Check (24-bit lossless on fast uploads, 16-bit on medium, Opus on slow), and while you play it listens to how much audio the other side is missing:
- dropouts → it lowers that person's **screen-share bitrate first** (audio matters more), then steps audio down 24-bit → 16-bit → **Opus 256k** (about 10× smaller, near-transparent);
- 45 s clean → it steps back up.

The control-bar tooltip and each person's card show what's being sent (e.g. *Logic audio: Opus 256k (auto)*). Opus keeps the exact same timing as lossless audio, so studio sync, the Region Delay number and take placement all still line up. For studio-perfect files, use **Record lossless take**, which never goes over the network as Opus.

## Cameras

Choose which camera to use in the **Cameras** window (works before you join, to preview), from **Session ▸ Camera**, or by right-clicking the camera button on the control bar. It lists built-in, USB, iPhone (Continuity Camera and Desk View) and virtual cameras (Iriun, Camo, OBS), remembers your choice, and switches instantly mid-session without anyone reconnecting.

Click the camera button on the control bar (or the switch in **Cameras**). Everyone's webcam shows in the Cameras window; guests also see the host's camera in the corner of the screen view. Cameras are capped at ~0.9 Mbit/s so audio and the screen share keep priority.

## Monitoring: hearing everything in time

Sound takes ~80–200 ms each way to India/Australia. The app hides that from the people who matter at each moment:

**Guest (the one performing):** keep **Hear myself instantly, in time with the music** on (default). The music arrives from the host; your own voice/instrument plays back on your Mac in a few ms, so music + you are in time with each other, and the host is told exactly which moment of the music you heard. If your interface has a direct-monitor knob, use that instead and switch this off. Never monitor yourself through the host: you'd hear yourself ~0.5 s late.

**Host: Studio sync.** Normally you'd hear Logic live and the guest ~0.5 s late. With studio sync on, the app delays *your* playback of Logic by exactly the slowest guest's lag and plays every guest at that same delay, so you hear the beat and their performance **together, like they're in the room**. (Measured on a Mac: guest note vs. DAW beat came out 0.00 ms apart.)

**One-time setup (about a minute):** click **Set up** in the Studio sync panel (or press the SYNC button the first time) and follow the sheet:
1. Logic ▸ Settings ▸ Audio ▸ Devices ▸ **Output Device: BlackHole 2ch**. Logic goes silent; Logic Collab plays it in your headphones from now on.
2. **Input Device: BlackHole 16ch** (guests' live inputs), or an Aggregate Device with your interface + BlackHole 16ch.
3. Click **Done** and press Play in Logic: the sheet's meter shows Logic arriving.

While routing is on, Logic Collab plays Logic for you **whenever it's open**, in a session or not, on the device you choose (*Hear it on* on the main screen). If you quit Logic Collab, set Logic's Output Device back to your interface. The app reminds you.

**After that, switching is instant**, with no Logic settings to touch:
- the **SYNC ON / SYNC OFF** pill on the floating control bar,
- **Session ▸ Turn Studio Sync On/Off**, or
- **⌃⌥⌘Y** from anywhere, including while you're working in Logic (you'll hear a soft click: *tink* = on, *pop* = off).

Sync **off** plays Logic to you near-live (~30 ms through the app); sync **on** lines everything up (~0.3–0.6 s behind Logic's playhead). Measured switching on a Mac: 32 ms → 400 ms → 30 ms, with no restart.

Trade-off while it's on: Logic's transport and knobs are heard late, so use it for tracking and listening with guests and switch it off for detailed editing. Recordings aren't affected either way. To undo the setup, open the sheet and click **Stop routing Logic through the app**, then set Logic's output back to your interface.

| Who | Hears | Delay |
|---|---|---|
| Guest | Music + themselves | In time with each other (music ~100–250 ms behind the host's Logic, unnoticeable) |
| Host, studio sync **on** | Music + guests | In time with each other, ~0.3–0.6 s behind Logic's playhead |
| Host, studio sync off | Music near-live, guests late | Guests ~0.4–0.6 s behind the beat |
| Everyone | Talking | Like a phone call |

## 3b. Recording guests live, straight into Logic (audio + MIDI)

Each guest's instrument/mic streams losslessly into the host's Logic as an ordinary input, and their MIDI controller shows up as a MIDI input, so you record them on normal tracks.

**Host, one time:** install the free BlackHole virtual audio devices: `brew install --cask blackhole-16ch` (every guest gets their own inputs: guest 1 → 1–4, guest 2 → 5–8, guest 3 → 9–12, guest 4 → 13–16) and `brew install --cask blackhole-2ch` (for studio sync).

**Host, in Logic:**
1. *Settings ▸ Audio ▸ Devices* → **Input Device: BlackHole 16ch** (or an Aggregate Device with your interface + BlackHole 16ch; Logic's input numbers then shift by your interface's input count).
2. One audio track per guest, input as shown next to their name in the app (e.g. *BlackHole 16ch inputs 5–6*). Record-enable it.
3. **MIDI**: when a guest turns on *Send my MIDI controller*, a port named **Logic Collab – <name>** appears. Use it on a software-instrument track (or leave the track on *All*).
4. Turn **off** Input Monitoring on guest tracks (use studio sync or the mixer to hear them).

**Guest:** pick the interface and the inputs to send (up to 4 live; use an Aggregate Device in Audio MIDI Setup to combine interfaces), then turn on **Send live into …'s DAW** and/or **Send my MIDI controller**.

**Fixing the delay in the recording:** a guest's audio and MIDI reach Logic late by one exact amount, locked after 3 seconds and shown next to their name, e.g. *"arrives exactly 430 ms late → set Region ▸ Delay to −430 ms"*. After recording, select that guest's region(s) and type it into the Region inspector's **Delay** (audio and MIDI regions). It stays constant all session unless you press *Re-measure*. For the cleanest result, also press **Record lossless take**: it records on the guest's Mac (no network glitches) and is placed automatically.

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
| Keeps asking for Screen Recording even though it's on | The switch belongs to an older build. From 0.3.2 on, every release is signed with the same certificate, so grants stick across updates. Once: in System Settings ▸ Privacy & Security ▸ Screen & System Audio Recording, turn Logic Collab off and on (or remove it and click Host again), then use the app's **Quit & Reopen** button. |
| Dock shows a blank grid icon for Logic Collab | macOS cached the icon while the app was being replaced. Quit Logic Collab, then in Terminal: `rm -f "$(getconf DARWIN_USER_CACHE_DIR)/com.apple.dock.iconcache"; killall Dock`, and reopen it. |
| Icon is grey instead of purple | That's your Mac's icon style (System Settings ▸ Appearance ▸ Icon & widget style: Clear). Choose Default to see colors. |
