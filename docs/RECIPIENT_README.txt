LOGIC COLLAB — READ ME FIRST
============================

Logic Collab is a free app for making music together over the internet with
Logic Pro. It isn't from the App Store and isn't signed with a paid Apple
developer certificate, so macOS asks you to approve it once.

INSTALL (one time, ~1 minute)
-----------------------------
1. Drag "Logic Collab.app" into your Applications folder.
2. Double-click it. macOS will say it "cannot be opened" / "could not verify".
   Click Done (not Move to Trash).
3. Open System Settings ▸ Privacy & Security, scroll down to the message about
   "Logic Collab", and click "Open Anyway". Enter your password if asked.
4. Open the app again and click "Open".

   (Terminal alternative: xattr -dr com.apple.quarantine "/Applications/Logic Collab.app")

PERMISSIONS YOU'LL BE ASKED FOR
-------------------------------
- "Accept incoming network connections?"  → Allow   (required, or you can't connect)
- Microphone                              → Allow   (talkback + recording takes)
- Screen & System Audio Recording         → only needed if YOU host (share Logic)
- Accessibility                           → only if you host AND let the other
                                            person control your Mac

USE HEADPHONES. Otherwise your mic picks up the music and the other person hears an echo.

CONNECTING (no accounts, no server)
-----------------------------------
EASIEST: if the host sent you a ROOM LINK, just open it (or paste it under
Join). You connect automatically whenever their room is open.

WITH CODES:
HOST (the person with the Logic project open):
  1. Click Host. Copy the invite code (starts with LCI1-) and send it to your
     collaborator over iMessage / WhatsApp / email.
  2. Paste the response code they send back (starts with LCR1-) and click Connect.

GUEST:
  1. Click Join, paste the invite code, click "Create my response code".
  2. Copy the response code (LCR1-) and send it back to the host. Wait a few seconds.

Codes only work once. If it fails, both people click Leave and start over.

RECORDING A TAKE ON THE HOST'S LOGIC SESSION
--------------------------------------------
The guest's performance is recorded on the guest's own Mac in full quality
(24-bit WAV, nothing compressed), then sent to the host automatically.
  1. Guest picks their audio interface under "Record from".
  2. Either person presses "Record guest take", then the host presses Play in Logic.
  3. Guest performs along with what they hear. Press "Stop take".
  4. The WAV appears on the host's Mac in Music ▸ Logic Collab ▸ Takes.
     The guest keeps a copy in Music ▸ Logic Collab ▸ My Takes.

LIVE INTO THE HOST'S LOGIC: choose your inputs, turn on "Send live into
...'s DAW" (and "Send my MIDI controller" for keyboards/pads). The host records
you directly on Logic tracks while you play.

HEARING YOURSELF: use your interface's direct monitoring (or "Me (input
monitor)" in the Mixer). Never listen to yourself through the host: it's late.

If the host turned on Logic's MTC output (see the user guide), the take lands in
exactly the right place: drag it onto a track, then Edit ▸ Move ▸ To Recorded Position.

TROUBLESHOOTING
---------------
- Codes exchanged but never connects: one of you is likely on campus/office
  Wi-Fi or a phone hotspot. Try home Wi-Fi, or add a TURN server in Settings.
- Choppy audio: host opens Settings and picks 16-bit and a lower screen bitrate.
