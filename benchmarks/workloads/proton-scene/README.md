# Proton scene capture

The capture wrapper starts the passed command with separate Mesa, DXVK, and VKD3D-Proton cache directories. It clears Vulkan ICD overrides and loader driver filters so the runtime can select the installed driver. `environment.txt` in the log directory records the command line and the driver, layer, and Proton variables as the wrapper inherited them. Start with one fixed scene and the system ANV build. Use the same Proton version, Direct3D mode, scene, camera, output size, and graphics settings for all runs.

PAYDAY 3 is a candidate for this machine. Use a fixed camera at the same point in a private or solo tutorial. Reproduce the scene before collecting timing. Starbreeze reports that the game requires a connection and has no full offline mode. The lab has no verified unattended replay for this title. [Starbreeze support](https://support.starbreeze.com/hc/en-us/articles/38118641588241-Why-is-the-game-always-online-Will-there-be-an-offline-mode)

## Identify the game path

From the project root, create a local log directory and cache root. Use an absolute path in the temporary Steam launch option so it works from the game directory.

```sh
repo=$PWD
root=$repo/benchmarks/baselines/local/proton-test
mkdir -p "$root"/{identify,frames,cache}
printf '"%s" "%s" "%s" identify -- %%command%%\n' \
  "$repo/benchmarks/workloads/proton-scene/capture.sh" "$root/identify" "$root/cache"
```

Use the printed launch option for one separate identification run. Record the Proton and runtime builds, Direct3D path, game build, Vulkan adapter, and selected ICD. While the game is at the test scene, inspect the maps of the game process you own. Replace `PID` with the game process ID.

```sh
rg 'libvulkan_intel\.so|/(dxgi|d3d11|d3d12(core)?)\.dll' /proc/PID/maps
```

Save only the relevant lines locally. The game log should identify the selected GPU and translation layer. A mapped driver by itself can appear during device enumeration. Keep verbose diagnostics out of the timed run.

## Time a fixed scene

Use the same launch option with `manual` in place of `identify` and a unique frame log directory for each run. Press Shift+F2 at the selected scene and hold the camera for 30 seconds. The wrapper disables frame log uploads. Analyze the raw CSV with:

```sh
python3 benchmarks/workloads/proton-scene/summarize-game.py PATH_TO_RAW_CSV
```

For the first timed run, use a new empty cache root for the selected driver and translation-layer combination. Use the same root for its warm repeat. Keep the game and Steam-managed pipeline caches in place. Record their state if known and describe the comparison as fresh versus reused **redirected driver caches**. Keep the identification run on a different cache root so it cannot warm the test. Check whether the selected translation layer created cache files in the expected directory.

Repeat the fresh and warm pair at least three times with separate cache roots. Record foreground and background conditions. Restore the original Steam launch option after capture. The `auto` mode is for a short runtime probe. It starts logging after one second and lasts three seconds.

Cache controls are documented by [Mesa](https://docs.mesa3d.org/envvars.html), [DXVK](https://github.com/doitsujin/dxvk), and [VKD3D-Proton](https://github.com/HansKristian-Work/vkd3d-proton).

## PAYDAY 3 DX11 co-op capture

Use `payday3.sh` outside `%command%` and append `-dx11` after it.
Starbreeze documents this flag. Keep the existing Proton version, caches,
graphics settings and frame cap for a normal-play baseline. Restore the
previous launch options after capture. [Starbreeze DX11 flag](https://www.paydaythegame.com/news/payday3/2024/02/update-1-1-1/)

```text
XELP_PYTHON="/absolute/path/to/python3" "/absolute/path/to/xelp-lab/benchmarks/workloads/proton-scene/payday3.sh" %command% -dx11
```

The wrapper creates a private directory under
`benchmarks/baselines/local/payday3/`. The `latest.txt` pointer names the
most recent run. MangoHud starts per-frame logging automatically, displays
FPS, and streams raw frame intervals to disk. The optional Shift+F2
logging toggle can split a session. Raw logs are available on ordinary
exit even if MangoHud does not write its own summary. The wrapper does
not redirect shader caches or modify the FPS cap. [MangoHud 0.8.4 logging](https://github.com/flightlessmango/MangoHud/blob/v0.8.4/src/logging.cpp)

- `frames/` contains per-frame intervals and elapsed nanoseconds. Use
  `summarize-game.py` for average FPS, 1% lows, and p50/p95/p99 frame
  time for a full clip or for `--window START END` intervals. Menus,
  loading, and active heists should be treated as separate intervals
  during analysis.
- `environment.txt` holds the wrapper's command line and the inherited
  Vulkan, Mesa, Intel, DXVK, VKD3D, MangoHud, Proton, and dynamic-linker
  variables, recorded before the wrapper sets its own. The wrapper does
  not clear an inherited driver override such as `VK_DRIVER_FILES` or
  `VK_ICD_FILENAMES`. Check this file before comparing sessions.
- `telemetry.csv` samples every 250 ms while the game process is visible
  and every second before detection. It records iGPU clocks,
  game CPU ticks and resident pages, package temperature, system CPU
  ticks, available RAM, AC state, and available battery power. It also
  records the three threads with the largest CPU tick deltas, major page
  faults, physical storage bytes read, and sampler cost. Game DRM
  render-engine time is cumulative and is reported only if DRM fdinfo
  exposes it. Coverage can change when the game closes DRM clients.
  Package energy also stays blank if the read is denied. CPU tick fields
  use the host's clock ticks per second. Memory pages use the host page
  size. Record temperature as package temperature, not GPU temperature.
  Each row ends with a CLOCK_MONOTONIC_RAW reading. The sampler reports
  a failed sample in `sampler-errors.txt` and continues. It looks for
  the game again when the PID names a new process, and stops when the
  wrapper exits or is killed. The wrapper says so if the sampler stopped
  before the game exited.
- `dxvk/`, `driver-maps.txt`, and the optional `proton-version.txt`
  identify the API, translation layer, selected adapter, and mapped
  libraries when available. Use the game DXVK device log to verify
  selection. A mapped driver alone does not prove it was selected.
  [DXVK logging](https://github.com/doitsujin/dxvk#logs)
- `settings.txt` is a startup snapshot of allowlisted rendering keys
  and the Steam build ID. Voice, chat, and gameplay video are outside
  the capture. Keep raw files local.

The sampler estimates each frame log's start time from a matched file
write timestamp and the `elapsed` column, found by name in the header.
It saves the estimate inputs in `frame-anchors.csv`, with the offsets
of CLOCK_MONOTONIC and CLOCK_MONOTONIC_RAW from the wall clock. At
normal exit the wrapper generates a `*-timeline.csv` beside the raw
files. Each row covers one host sample interval that overlaps the log,
including intervals in which no frame ended, and counts frames whose
logging timestamps end in that interval. The row includes slow-frame
counts, the worst valid frame, render activity, CPU time, thread names
and ticks, I/O deltas when available, and repaired frame times. The
render delta is blank when the DRM client set changes. The timeline
uses MangoHud's CLOCK_MONOTONIC_RAW when the session recorded it and
CLOCK_MONOTONIC for older sessions. File-write alignment is
approximate. The summarizer writes the number of frames outside the
sampled range to `sampler-errors.txt`. If the wrapper discards a
timeline, it prints which one and why. This timeline can show what
coincided with a stall. Attribution to a shader, submit, or asset still
needs a targeted trace. Keep mixed co-op runs separate from
scene-controlled A/B runs.

The wrapper emitted 233 frame records in a Sniper Vulkan cube smoke
test on the active ANV adapter. Three PAYDAY 3 DX11 sessions then
verified the frame logs, the DXVK device log, and the settings
snapshot. The third also verified process and DRM render-engine
readings. See the [DX11 baseline](../../baselines/payday3-dx11.md).
Their DXVK logs show Mesa ANV 26.2.6, not the lab's 26.3.1 reference.
No session file recorded the environment. An inherited Vulkan override
is the likely cause, since [STATUS.md](../../../STATUS.md) records one
that selects 26.2.6 (inferred). The third session's 187 process readings
came at about one per two seconds. The committed sampler at 250 ms,
the raw-clock alignment, and `environment.txt` have not yet run
against a game.

## MangoHud 0.8.4 logs

MangoHud splits `MANGOHUD_CONFIG` values at `,` `:` `;` and `=`
([overlay_params.cpp:668-671](https://github.com/flightlessmango/MangoHud/blob/v0.8.4/src/overlay_params.cpp#L668-L671)).
The capture wrappers and the native-scenes runner refuse a log path
that contains one. `permit_upload=0` blocks uploads
([keybinds.cpp:82](https://github.com/flightlessmango/MangoHud/blob/v0.8.4/src/keybinds.cpp#L82)).
`upload_logs` is a key binding, not a switch
([overlay_params.cpp:193](https://github.com/flightlessmango/MangoHud/blob/v0.8.4/src/overlay_params.cpp#L193)).

Each record holds 16 columns and ends with `elapsed`
([logging.cpp:200-203](https://github.com/flightlessmango/MangoHud/blob/v0.8.4/src/logging.cpp#L200-L203)).
The frame time is in milliseconds
([overlay.cpp:236](https://github.com/flightlessmango/MangoHud/blob/v0.8.4/src/overlay.cpp#L236)).
`elapsed` counts nanoseconds since logging started. Both come from
CLOCK_MONOTONIC_RAW
([os_time.c:57-72](https://github.com/flightlessmango/MangoHud/blob/v0.8.4/src/mesa/util/os_time.c#L57-L72)).
MangoHud flushes each record
([logging.cpp:231](https://github.com/flightlessmango/MangoHud/blob/v0.8.4/src/logging.cpp#L231)).
With `log_duration=0` it logs until the game exits
([logging.cpp:328](https://github.com/flightlessmango/MangoHud/blob/v0.8.4/src/logging.cpp#L328)).
With `log_interval=0` it logs every present.

- MangoHud starts a new log file each time the game creates a Vulkan
  instance ([vulkan.cpp:2056](https://github.com/flightlessmango/MangoHud/blob/v0.8.4/src/vulkan.cpp#L2056),
  [overlay_params.cpp:1172-1175](https://github.com/flightlessmango/MangoHud/blob/v0.8.4/src/overlay_params.cpp#L1172-L1175)).
  Expect short startup logs beside the main log. File names have
  one-second resolution. A log that starts in the same second as the
  previous one appends a second header block to the same file. The game
  summarizer skips the header rows and joins the segments, leaving out
  the time between them.
- MangoHud does not write the first record of each file
  ([logging.cpp:208](https://github.com/flightlessmango/MangoHud/blob/v0.8.4/src/logging.cpp#L208)).
- The record after each swapchain creation carries the time since boot
  as its frame time. The frame time is measured from the last present
  ([overlay.cpp:314](https://github.com/flightlessmango/MangoHud/blob/v0.8.4/src/overlay.cpp#L314)).
  Each `vkCreateSwapchainKHR` resets that present time to zero
  ([vulkan.cpp:420](https://github.com/flightlessmango/MangoHud/blob/v0.8.4/src/vulkan.cpp#L420),
  [vulkan.cpp:1623](https://github.com/flightlessmango/MangoHud/blob/v0.8.4/src/vulkan.cpp#L1623)),
  and CLOCK_MONOTONIC_RAW counts from boot. `summarize-game.py` replaces a frame
  time longer than the log with the step in `elapsed` from the previous
  record. It counts the record in `repaired_intervals` and reports the
  total on stderr. A first record with no predecessor stays in
  `invalid_intervals`. This likely explains the roughly 35-hour
  durations excluded in the DX11 baseline. That is not yet checked
  against its raw logs, and its tail metrics predate the repair.
  `native-scenes/summarize.py` rejects a log with such a record.
- `summarize-game.py` skips and counts rows that are cut off or are not
  frame records. Windowed FPS counts the frames that end in the window
  and divides by the window length clipped to the log.
