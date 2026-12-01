# ANV render-target footprint without image switching

The [fixed-allocation sweep](anv-target-reuse-controlled.md) found a large
720p penalty when alternating two images. To test whether switching images
was required, this experiment alternates two disjoint regions of one image.
It compares that case with placing the same regions in separate images.
It also varies the attachment format and tests whether disabling color
compression changes the result.

## Method

The [isolated ANV 26.3.1 control](../../reports/mesa-intel-control.md) ran on
PCI 8086:46a6 with Linux 7.3.5-zen1, AC power and the balanced profile.
Two 1920×2176 images and equal readback capacity are allocated in every run.
The draw covers one rectangle. The two-region cases alternate rows 0 and
1088 as the starting point, with the same viewport in all variants.
The shader makes no texture fetches. The two formats are RGBA32_UINT and
RG32_UINT. The narrower format also changes the color write mask.

The default mode changes the Vulkan render area and scissor together and
uses discard loads. The fixed-area test changes only the scissor within
a fixed render area and uses LOAD to preserve the inactive region.
Readback checks every active pixel in both regions after the timed draws.
Each sweep has seven blocks, 96 warmup draws and 20 timestamp intervals
per trial. Block order rotates the resolution. Each table row ran in at
most four of the six variant orders, and the 8-byte 1440×810 row ran only
in column order or its reverse, so its two-regions-one-image variant
always ran second (`benchmarks/workloads/offscreen/run.sh` lines 153–157
at commit 5bf7972). No GPU frequency sample is paired with individual draws.

```sh
out=benchmarks/experiments/local/regions-repro
mkdir -p "$out"
nix develop -j 1 --cores 2 -c benchmarks/workloads/offscreen/run.sh result-mesa-control "$out" --traffic-regions
nix develop -j 1 --cores 2 -c python3 benchmarks/workloads/offscreen/summarize.py "$out/frames.csv"
```

Use fresh directories with `--traffic-regions-noccs` and
`--traffic-regions-fixed-area` for the other conditions. Use the validation
modes `--validate-traffic-regions`,
`--validate-traffic-regions-fixed-area` and
`--validate-traffic-regions-batched` with Khronos validation available.

## Results

Values are medians of seven block medians in milliseconds per draw.

| Active area | Bytes per pixel | One region | Two regions, one image | Two regions, two images |
| --- | ---: | ---: | ---: | ---: |
| 960×540 | 16 | 0.084 | 0.142 | 0.154 |
| 1120×630 | 16 | 0.115 | 0.669 | 0.643 |
| 1280×720 | 16 | 0.148 | 1.145 | 1.122 |
| 1440×810 | 16 | 0.658 | 1.415 | 1.396 |
| 1120×630 | 8 | 0.060 | 0.063 | 0.060 |
| 1280×720 | 8 | 0.078 | 0.089 | 0.076 |
| 1440×810 | 8 | 0.096 | 0.380 | 0.314 |

For 16-byte 720p, the default, `INTEL_DEBUG=noccs`, and repeated
default runs measured 1.145, 1.109 and 1.054 ms for two regions in one
image. The block ranges overlap. Disabling CCS did not remove the slowdown.
The option sets `DEBUG_NO_CCS`, which rejects CCS in the ISL eligibility
path. [Mesa 26.3.1 debug option][debug] · [ISL eligibility check][isl]

Inference: switching images is unnecessary for the slowdown. The
resolution and format dependence support a working-set explanation.
The thresholds do not measure individual cache capacity. A different
byte width also changes the format and pixel output configuration.

Source observation: in Mesa 26.3.1, ANV marks the render area dirty when
its offset or extent changes. The graphics state update uses that flag
when computing viewport and scissor state. The TBIMR render-target update
nearby is gated on graphics version 12.5. That branch does not execute on
Alder Lake graphics version 12.0. [ANV rendering entry][render] ·
[ANV graphics state][gfx]

[debug]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/src/intel/dev/intel_debug.c#L87
[isl]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/src/intel/isl/isl.c#L4270
[render]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/src/intel/vulkan/genX_cmd_buffer.c#L6536
[gfx]: https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/src/intel/vulkan/genX_gfx_state.c#L2619

With LOAD and a fixed render area, the 16-byte 720p result was 0.164 ms
for one region and 1.160 ms for two regions of one image. The ranges
were 0.147–0.243 and 1.086–1.181 ms. Render-area changes are therefore
unnecessary for the slowdown. A separate validation run caught a missing
read access scope in the new LOAD test. The test now synchronizes
attachment reads and writes. All three fixed-area variants passed
synchronization validation before measurement. All 588 measured trials
across the four sweeps passed their pixel checks.

## Draw ordering experiment

The `--traffic-regions-batched` mode keeps the same fixed render area,
LOAD operation, barriers and two active regions. It changes the sequence
from ABAB to AAAABBBB for independent, deterministic draws. The CPU
compares both regions against the same reference. The optimized mode
passed separate Khronos synchronization validation and all 147 trials
passed pixel checks.

| RGBA32_UINT at 720p | Alternating every draw | Alternating every four draws |
| --- | ---: | ---: |
| Two regions, one image, median draw | 1.160 ms | 0.293 ms |
| Two regions, one image, median block mean | 1.165 ms | 0.425 ms |
| Two regions, one image, median block p95 | 1.351 ms | 0.929 ms |
| Two regions, two images, median block mean | 1.036 ms | 0.420 ms |

The mean is calculated within each 20-draw block, then summarized across
seven independent blocks. Mean ranges for the one-image case were
1.073–1.194 ms and 0.397–0.613 ms. The shorter reuse distance improved
average cost even with slower first draws after a switch. Twenty timed
draws cover two complete eight-draw cycles and four additional draws.
The result applies to this ordering of independent writes. ANV cannot
generally reorder application draws with observable dependencies.
