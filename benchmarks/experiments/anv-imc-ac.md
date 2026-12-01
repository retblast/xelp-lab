# ANV wide-target memory traffic on AC

M8 follow-up to the [battery synchronization probe](anv-render-sync-battery.md).
The probe reduced emitted flush commands without a clear change in draw time.
The next hypothesis is that 1080p drives the system closer to a memory bandwidth
limit than 720p. Similar traffic rates far below a measured sustained bandwidth
limit, or a draw slowdown with no repeatable increase in bytes per draw, would
weaken that explanation. This capture does not establish the bandwidth limit.

## Setup and method

Use the [Intel-only ANV 26.3.1 control package](../../reports/mesa-intel-control.md)
from Nixpkgs revision `2786a2a72088ecf32aea5b3ec52099e6a7cff78f`. The preflight
observed PCI ID `8086:46a6`, Linux `7.3.5-zen1`, AC online and the balanced
platform profile. It verified the actual loaded ANV library. The program and
SPIR-V build with the pinned development shell at `-O2` for C and Vulkan 1.3
for SPIR-V.

Use the same 1920×1080 RGBA32_UINT allocation at both resolutions. Vary only
the active draw area between 1280×720 and 1920×1080. Each load window follows
a CPU comparison of every active pixel. It repeats the same command buffer of
16 draws with a fence per submit, and excludes setup and readback. The order
is idle, 720p, 1080p, idle, 1080p, 720p, idle. Each window lasts about two
seconds. The script records monotonic timestamps and draw counts.

Record system-wide `data_read` and `data_write` on both
`uncore_imc_free_running_{0,1}` PMUs at 200 ms intervals. Sysfs reports
MiB for these events. The collector aligns perf's first output to the
monotonic clock and discards samples within 125 ms of window boundaries.
This assumes perf output arrives promptly. The idle windows show background
traffic. The counters include traffic from all clients of the memory
controllers, so use idle-subtracted values only as estimates.

## Reproduction

Use a fresh ignored directory under `benchmarks/experiments/local/`.
Start the unprivileged wrapper and wait for its `ready` marker.

```sh
out=benchmarks/experiments/local/imc-repro
mkdir -p "$out"
nix develop -j 1 --cores 2 -c benchmarks/workloads/offscreen/imc.sh result-mesa-control "$out"
```

Use perf from the same Nixpkgs pin (7.3.5 on this setup). Run the separate
counter reader with explicit approval and direct stderr to the same
directory. Keep the graphics process unprivileged.

```sh
out=benchmarks/experiments/local/imc-repro
perf=/absolute/path/to/bin/perf
sudo env LC_ALL=C "$perf" stat -a -I 200 --interval-count 120 -x ';' \
  -e 'uncore_imc_free_running_0/data_read/,uncore_imc_free_running_0/data_write/,uncore_imc_free_running_1/data_read/,uncore_imc_free_running_1/data_write/' \
  2> "$out/imc.csv"
nix develop -j 1 --cores 2 -c python3 benchmarks/workloads/offscreen/imc.py summarize "$out"
```

## Verification and results

The 640×360 preflight passed all 230,400 pixel checks and emitted a
two-second timestamp window with a draw count. A synthetic counter fixture
recovered the expected 20 MiB/s read and 40 MiB/s write rates. The kernel
denied unprivileged counter access. The separate manual perf run captured
120 complete intervals with all events running 100% of the time.

Measured on AC on 2026-11-30. All four load phases passed their pixel
checks. Each row uses eight complete perf intervals. Draw rates cover the
full instrumented window, including submission and fence waits.

| Phase | Draws/s | Read MiB/s | Write MiB/s | Estimated added write MiB/draw |
| --- | ---: | ---: | ---: | ---: |
| Idle 1 | | 2,042 | 405 | |
| 720p 1 | 4,909 | 1,790 | 14,601 | 2.89–2.91 |
| 1080p 1 | 434 | 1,844 | 13,779 | 30.79–30.98 |
| Idle 2 | | 1,330 | 319 | |
| 1080p 2 | 418 | 1,935 | 13,594 | 27.88–31.77 |
| 720p 2 | 2,657 | 2,112 | 13,148 | 4.22–4.83 |
| Idle 3 | | 2,832 | 1,944 | |

The estimate subtracts the write rate of each idle window around the
phase's pair of load phases from the load write rate and divides by draws
per second. The first pair uses Idle 1 and Idle 2, and the second pair uses
Idle 2 and Idle 3. This range shows sensitivity to the chosen idle
sample. It is not a confidence interval. Increasing the timestamp margin to
350 ms kept five or six intervals per phase and changed load write rates by
less than 0.3%.

Measured: the active area grew 2.25×. The 1080p load completed 6.4–11.3× fewer
draws per second while aggregate write rates stayed in the same range.
Estimated added writes per draw grew about 5.8–10.7× across the two pairs.
A full uncompressed 1080p color payload is 31.64 MiB, close to the 1080p
estimate. The 720p estimate is well below its 14.06 MiB payload.

Inference: much less of each 720p draw reached system memory in this
repeated-target workload. The capture cannot identify the cache level,
attachment writeback mechanism, or peak sustained bandwidth. Idle traffic
and 720p throughput varied. These measurements cannot predict game FPS.

Next, sweep the active target area at fixed allocation and compare repeated
draws to the same target with draws that rotate between targets. Record GPU
timestamps, frequency, and repeatability. If the timing knee stays at the
same active area when reuse changes, that weakens the cache-reuse hypothesis.
