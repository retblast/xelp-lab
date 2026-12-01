# PAYDAY 3 DX11 mixed-session baseline

Two local captures on 2026-11-30 used Steam build 26937791, dwproton
11.0-17, Steam Runtime 4, and DXVK
`v3.1.1-198-g829e377d2d5cf4b-pcos`. The game's DXVK D3D11 log records
device creation on Intel Iris Xe ADL GT2 with Mesa ANV 26.2.6. Both
captures were on AC with Linux 7.3.5-zen1.

## Frame timing

The table uses the main frame log from each session. Smaller startup
logs of 18 and 9 frames are omitted. No heist or gameplay phase was
marked. A window label denotes elapsed time in the log.

| Session and window | Frames | Logged FPS | 1% low FPS | p99 frame time | Over 50 ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| A, all 326.1 s | 9,344 | 28.65 | 7.68 | 70.05 ms | 390 |
| A, 60–150 s | 2,817 | 31.30 | 18.38 | 47.14 ms | 13 |
| A, 180–210 s | 796 | 26.51 | 23.10 | 42.20 ms | 0 |
| B, all 65.4 s | 2,386 | 36.51 | 10.15 | 47.54 ms | 19 |
| B, 30 s to end | 991 | 28.01 | 24.05 | 40.00 ms | 0 |

Logged FPS is inter-frame count divided by elapsed time. For percentile
and slow-tail metrics, exclude 11 impossible durations in A and four in
B. Each was about 35 hours, longer than the entire clip. Other long
intervals stay in the distribution. Documented in MangoHud v0.8.4
source but not yet checked against the raw logs: the frame time is the
current time minus the last present time
([frame time](https://github.com/flightlessmango/MangoHud/blob/v0.8.4/src/overlay.cpp#L314)),
that time starts at zero for every swapchain created by
`vkCreateSwapchainKHR`
([new state](https://github.com/flightlessmango/MangoHud/blob/v0.8.4/src/vulkan.cpp#L420),
[creation](https://github.com/flightlessmango/MangoHud/blob/v0.8.4/src/vulkan.cpp#L1623)),
and its clock, `CLOCK_MONOTONIC_RAW`, counts from boot
([clock](https://github.com/flightlessmango/MangoHud/blob/v0.8.4/src/mesa/util/os_time.c#L57-L72)).
The check is that within one log, frame time minus elapsed time is the
same, to the logged precision, for every excluded row.
The [game summarizer](../workloads/proton-scene/summarize-game.py)
reports how many it excludes. Full-run 1% lows mix all captured phases.

A started with saved settings of 1280×800 and a 30 FPS cap. B started
with 2560×1540 and a 60 FPS cap. Both startup snapshots show Unreal
UltraPerformance upscaling. The DXVK swapchain sizes changed during
both sessions, and those events have no timestamps in the standalone
DXVK logs. The captures do not establish a resolution or cap effect.
The stated sizes are output sizes, not internal render resolutions.

## GPU and host observations

- In B's final 35.4 s, MangoHud reported a median 88% GPU load and the
  host sampled 1,300 MHz in 16 of 17 samples. That frequency matched
  the observed i915 configured maximum and RP0. This window looks
  more GPU-constrained than A's 60–150 s window, where reported load
  was 53% at a similar clock. The observations do not separate
  shader, bandwidth, application and CPU-side causes.
- Peak CPU package temperatures were 93 °C and 88 °C. These are package
  readings. They do not prove GPU thermal throttling.
- The host process matcher missed the game's PID in both runs. Per-game
  CPU, RSS, fdinfo render-engine time and process maps are absent.
  The capture now checks the owned process's first command-line argument
  and executable name as well as its thread name. A local fixture
  verified the fallback. The next game run must confirm it on Proton.
  OS-side package power was not readable. No capture exposed DRAM
  bandwidth or shader-compilation timing.

This is a real-session baseline on the Mesa build the game loaded
(ANV 26.2.6). It is not the lab's 26.3.1 reference build
([independent review](../../reports/independent-review.md)). The
roughly 28 FPS steady window in B is useful despite the misleading
36.5 FPS mixed average. A repeatable scene with a fixed swapchain
size and cap is required to measure driver changes. Use one explicit
scene interval and retain a normal gameplay pass separately.

## Reproduce the analysis

The raw files are local and ignored. Select the main MangoHud frame CSV
for each session, excluding the short startup and summary files, and
use it as `$run_a` for session A and `$run_b` for session B.

```sh
python3 benchmarks/workloads/proton-scene/summarize-game.py "$run_a" --window 60 150 --window 180 210
python3 benchmarks/workloads/proton-scene/summarize-game.py "$run_b" --window 30 65.36
```

## Third session with process telemetry

Session C recorded 12,883 frame events over 371.5 s on the same
Proton, DXVK, Mesa and game build. The D3D11 device log and process
maps confirm ANV 26.2.6 on Iris Xe. The startup settings matched B.
The swapchain again changed size, and no heist phases were marked.

| Log window | Logged FPS | 1% low FPS | p99 frame time | Over 50 ms | Game render-engine busy |
| --- | ---: | ---: | ---: | ---: | ---: |
| Whole clip | 34.68 | 11.12 | 49.67 ms | 119 | 51.6% |
| 90–270 s | 30.00 | 12.66 | 50.93 ms | 64 | 53.3% |
| 270–360 s | 38.06 | 21.06 | 44.94 ms | 4 | 45.1% |
| 120–150 s | 29.00 | 21.12 | 46.42 ms | 0 | 58.1% |
| 180–210 s | 29.72 | 12.82 | 67.68 ms | 36 | 51.0% |

Six impossible frame durations in C were excluded from tail metrics.
The two 30-second windows near 29 FPS show why average FPS alone is
insufficient. The second had worse pacing despite a similar average.

The revised matcher found one game PID. It captured 187 process and
DRM render-counter readings. Use consecutive same-PID samples and
divide the render-counter delta by the monotonic-time delta.
The table reports the median of intervals fully within each window,
aligned to the MangoHud filename timestamp at one-second precision.
This is the game's render-engine activity. It does not cover all GPU
engines, other clients, or within-interval stalls.

Across the main clip, the median sample used CPU time equivalent to
2.79 logical cores. Peak RSS was about 2.0 GiB. The iGPU
was at 1,300 MHz in 172 of 183 usable intervals, and CPU package
temperature peaked at 96 °C. The faster 270–360 s window had lower
median render activity than 90–270 s at the same median clock.
These measurements do not support continuous render-engine saturation
as the explanation for the whole run. They cannot identify a busy
game thread or attribute a spike to a pipeline, queue wait, or streaming.

Prioritize frame-local attribution over a longer mixed-session FPS average.
Use one repeatable scene with fixed output size. Compare warmed repeats
and collect thread and submit or pipeline timing in a separate diagnostic
pass. Preserve the uninstrumented capture as the frame-time baseline.
