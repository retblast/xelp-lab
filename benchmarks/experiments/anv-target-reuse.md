# ANV render-target reuse on AC

The [memory-counter capture](anv-imc-ac.md) found that a repeated 1080p draw
produced much more estimated memory traffic than a 720p draw. This test
changes which image each draw writes. If target reuse explains the fast
720p path, rotating images should increase 720p draw time.

## Setup

On 2026-11-30, the verified ANV 26.3.1 control ran on PCI 8086:46a6,
Linux 7.3.5-zen1, AC power and the balanced profile. The
[control package report](../../reports/mesa-intel-control.md) records the build.
The reported package temperature was 65 °C before and 67 °C after the paired
sweep. GPU frequency was not sampled during draws.

All images use the same 1920×1080 RGBA32_UINT dimensions, optimal tiling,
and discard loads. The active rectangle varies across seven sizes. The
fragment shader makes no texture fetches. The rotation case uses three
independent images in round-robin order. Its allocation count and the image
used by each barrier change along with reuse. Each trial warms up with 96
draws and records 20 GPU timestamp intervals. Seven blocks rotate the
resolution order. The order within each pair depended on the size: the
one-target trial ran first in 6, 2, 4, 4, 2, 6 and 0 of the seven blocks
for the sizes in table order (`benchmarks/workloads/offscreen/run.sh` lines
144–152 at commit 5bf7972).
The CPU checks every active pixel in every target after the measured draws.

```sh
out=benchmarks/experiments/local/area-reuse-repro
mkdir -p "$out"
nix develop -j 1 --cores 2 -c benchmarks/workloads/offscreen/run.sh result-mesa-control "$out" --traffic-sweep-reuse
nix develop -j 1 --cores 2 -c python3 benchmarks/workloads/offscreen/summarize.py "$out/frames.csv"
```

## Results

Times are medians of the seven block medians, in milliseconds per draw.

| Active area | Same target | Three targets |
| --- | ---: | ---: |
| 1280×720 | 0.173 | 1.022 |
| 1440×810 | 0.549 | 1.307 |
| 1536×864 | 0.872 | 1.481 |
| 1600×900 | 1.195 | 1.614 |
| 1664×936 | 1.589 | 1.754 |
| 1792×1008 | 1.924 | 2.139 |
| 1920×1080 | 2.305 | 2.405 |

At 720p, all seven block medians were slower with rotation. The ranges
were 0.147–0.272 ms for one target and 0.999–1.054 ms for three. At 1080p,
the ranges overlapped. A separate one-target sweep measured 0.150 ms at
720p and 0.514 ms at 1440×810, confirming the steep rise in that interval.

All 98 paired trials passed the CPU comparison. The separate Khronos
validation run used synchronization validation and checked 172,800 pixels
across three targets at 320×180. It reported no errors.

Inference: short reuse distance contributes to the fast path at the small
active area. The test does not isolate cache capacity from frequency,
attachment transitions or the allocation count. The 1080p result also
does not establish a performance difference for rotation at that size.

Next, keep all three images allocated in both modes, add a two-target
case, and sweep below and between the first two sizes. If one active
target with the other images allocated stays fast, allocation count alone
cannot explain the observed 720p gap.
