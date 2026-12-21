# Notes: recording video without OBS

Research from 2026-12-20. Nothing here is built or tested yet.

## How the reference projects record

### ACIncidentRecorder (`..\ACincidentrecording`)
- **Capture (Lua):** `ac.makeSimpleScreenshot(ac.ScreenshotFormat.JPG, cb)` once per frame. Frames are appended to one `.frames` file: the magic `ACIRJPG1`, then for each frame a `u32` length and the JPEG bytes. A length of 0 repeats the previous frame (`ACIncidentRecorder.lua:61-85`).
- **Silent mode:** pause the replay, `ac.setReplayPosition(frame, fraction)`, wait for the frame and camera to settle, take the screenshot, go to the next frame (`:1549-1611`). No dropped frames, no audio, slower than real time.
- **Real-time mode:** the replay plays at 1x and screenshots fire as fast as possible; missed slots repeat the last JPEG. Game audio comes from WASAPI process loopback in the helper. Drops frames above about 30 FPS.
- **Encode:** `ACIRCapture.exe` (Go, `mf/`) decodes each JPEG, converts it to NV12 and writes H.264/AAC MP4 through Windows Media Foundation. No FFmpeg or OBS, but it is a native exe the project ships.

### CrashReport (`..\CrashReport`)
- Drives its own portable OBS over obs-websocket from Lua (`app/CrashReport/obs.lua`). See its `docs/DECISIONS.md` D19, D22, D41 and D42.
- The replay plays at x1 by setting `ac.setReplayPosition` every update (its ASSUMPTIONS A16).

## Frame capture vs OBS

| | Frame files + encoder | OBS |
|---|---|---|
| Install | Nothing for the user | User needs OBS |
| Frame accuracy | Perfect in step mode | Real time, can stutter |
| Audio | Only with native WASAPI code | Built in |
| Speed | Step mode is several times slower than real time | Real time |
| Quality | JPEG, then lossy again if re-encoded | One GPU encode |
| Game impact | Each screenshot is a CPU readback plus a JPEG encode | Minimal |
| Disk | Several GB of temporary frames | Writes the MP4 directly |

## Options with no exe

The CSP API (`lua-sdk\ac_apps\lib.lua`) has no video encoder. `ui.MediaPlayer` only plays video. Available: `ac.makeSimpleScreenshot`, binary `io.open`, and `os.runConsoleProcess`.

### Option 1: pure Lua MJPEG AVI (nothing to ship)
- An AVI file can hold plain JPEG frames (MJPEG): RIFF header (`hdrl` with `avih`/`strh`/`strf`, codec `MJPG`), a `movi` list of `00dc` chunks holding each screenshot's JPEG as-is, and an `idx1` index at the end.
- A repeated frame can be a zero-size `00dc` chunk.
- Plays in Windows' built-in player and VLC; YouTube accepts it.
- About 5–9 MB per second at 1080p and 30 fps, so a 3-minute clip is roughly 1–1.6 GB. Over about 1 GB needs the OpenDML (AVI 2.0) extension: `RIFF AVIX` segments and `indx`/`ix00` indexes. Still pure Lua.
- No audio. LFM's own LFM+ upload may not take AVI; YouTube does.

### Option 2: Option 1, then convert with PowerShell (a script, not an exe)
- `os.runConsoleProcess{ filename = 'powershell.exe', ... }` runs a shipped `.ps1`.
- The script uses WinRT `Windows.Media.Transcoding.MediaTranscoder` (built into Windows 10/11, usually hardware-accelerated) to turn the AVI into an H.264 MP4.
- **To test first:** whether the transcoder accepts MJPEG AVI input, and how long PowerShell takes to start.
- Still no audio.

### Limits without an exe
- No game audio. LFM does not require it.
- Capture can't keep real time: screenshots stall the game, so use frame stepping.

## Next step if picked up
Prototype the Option 1 writer: the frame-stepping loop from ACIncidentRecorder plus an AVI 1.0 writer (OpenDML later). Check the result in Windows' player and on a YouTube upload.
