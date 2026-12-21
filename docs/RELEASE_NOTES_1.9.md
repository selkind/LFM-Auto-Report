# LFM Auto Report 1.9

Changes since the previous release (commit `149404f`, "Add files via upload", shipped as `LFMAutoReportV1_0.zip`; its manifest said version 0.2), up to `7d538ac` (tag `v1.9`).

## Highlights

- **Timeline:** the app reads the saved replay file and lists every incident for the car you're viewing: contact, barrier hits, off-tracks, spins, losses of control and position changes. Click one to jump there with every driver involved already set up.
- **Relative leaderboard:** every car in track order around the viewed car, with gaps. Click a name to view that car, or **+** to add it as a perspective.
- **Per-driver start and end times:** each perspective now has its own time range, and you can preview it on its own.
- **OBS recording:** optionally records the whole capture as one video through OBS. OBS starts and stops automatically, and the file is named after the incident.
- **Playback overlays:** while replaying, a driver list, a compact Relative and a driver inputs panel appear in their own windows, which you can move.
- **Ideal Visibility:** shows the replay with clear weather, a dry track and the sun at noon.

## New features

### Timeline (new left column)
- Event types: car contact (marked when there's damage), barrier hit, off track (with duration), loss of control, spin, gained position and lost position.
- Events within 10 seconds of each other are grouped into one incident row that you can expand. A row is titled after its most serious event. Groups with contact or loss of control that involve three or more cars are flagged in red as a **Multi-car incident**.
- Clicking an event or incident:
  - moves the replay to 3 seconds before it and pauses it
  - adds every other driver involved, each with their own range: 3 s before their first event to 2 s after their last, at least 5 s long
- **Filters** checkboxes hide event types. Both the hidden types and whether the Filters panel is open are saved.

### Relative leaderboard (new middle column)
- Lists every connected car by track position around the viewed car: position, name and the gap on track (ahead = minus). Lapped cars appear where they actually are on track.
- Click a name to view that car (it becomes Driver 1). Click **+** to add it as a perspective. You can add the same car more than once.

### Perspectives
- **Driver 1** is always the car you're viewing. Its start follows the replay time until you lock it with the padlock. Its end keeps the length you set.
- Every driver has **Start** and **End** controls in 1-second steps, plus its length. Pushing Start into End (or End into Start) moves both, keeping the length.
- With only two drivers, Driver 2 uses Driver 1's times. It gets its own times once a third driver is added.
- Added drivers appear as cards, with a preview button, a trash button and up/down arrows to change the recording order.
- **Preview (▶)** on any driver plays just that driver's perspective, exactly as it would be recorded.

### OBS recording (Settings → Record with OBS)
- Off by default. Greyed out if OBS isn't installed.
- Connects to OBS 28 or later through obs-websocket v5, and starts OBS minimized to the tray if it isn't running.
- Reads the WebSocket port and password from OBS's own config, so usually all you need to do is turn on the WebSocket server once: OBS → Tools → WebSocket Server Settings.
- Uses its own OBS profile and scene collection (`LFMAutoReport`): a 1920×1080, 60 fps canvas recording MP4, with a capture of the AC window that records game audio only. Your own OBS profile and scenes are restored afterwards, also when a capture fails or is cancelled.
- The whole capture is one video. The replay waits on its first frame until OBS is recording.
- Files are named in the LFM convention: `<reporter>_vs_<reported>_<race|quali>_lap<N>_<track>_<car>[_<LFM session id>]`. The LFM session ID is read from the replay file. An existing file is never overwritten (`_2`, `_3`, … are added).
- **Save folder** can be changed in the app (default `Videos\LFM Auto Report`).
- Will not start if OBS is already recording or streaming. Times out with a clear error if OBS doesn't respond.

### Playback overlays
- While a capture or preview runs, the main window closes and up to three windows open. They have transparent backgrounds, and their title bars only show on hover, so they stay out of the video:
  - **LFM Playback:** every driver with their time range. The one being recorded has a gold border and shows its camera. Also has the **Cancel** button.
  - **LFM Relative:** the viewed car and up to 4 cars ahead and behind. Read-only.
  - **LFM Inputs:** a tile per driver showing throttle, brake, gear, speed and steering angle. Resize the window to scale the tiles.
- Relative and Inputs can each be turned off in Settings. The first time they open, the windows are placed along the top right of the screen. After that they remember where you put them.

### Ideal Visibility (Settings)
- Overrides the replay's weather (clear, dry) and keeps the time of day at noon. The original conditions come back when you turn it off or close the app.
- On by default.

## Requirements and limitations

- **Timeline:**
  - a replay where two drivers share a name can't be scanned
- **OBS recording:** needs OBS 28 or later with the WebSocket server enabled. Capturing game audio needs Windows 10 version 2004 or later.
- Timeline event detection is not all that great right now. Future versions will include improvements to that system.
