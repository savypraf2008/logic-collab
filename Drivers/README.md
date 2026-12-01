# Drivers (Phase 2)

Placeholder for the **Logic Collab Guest** virtual input device: a Core Audio
`AudioServerPlugIn` (HAL plug-in) installed to `/Library/Audio/Plug-Ins/HAL/`.
The app writes the guest's received audio into it; Logic Pro records from it
like any other input.

Until it exists, use [BlackHole](https://github.com/ExistentialAudio/BlackHole)
(free, GPL-3.0) as the virtual device for testing. If you reuse BlackHole's code
for our own driver, the driver must be GPL-3.0 as well — keep it a separate,
separately-licensed component.

See `docs/ARCHITECTURE.md` → "Phase 2".
