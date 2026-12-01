# ANV target reuse with fixed allocation count

The [first reuse sweep](anv-target-reuse.md) changed both image allocation
count and the number of images drawn into. This test keeps three images
allocated in each run. It checks whether reusing one active image remains
fast when the other two are present. If allocating the extra images causes
the slowdown by itself, the one-active-image case should lose its fast path.

## Method

On 2026-11-30, the verified [ANV 26.3.1 control](../../reports/mesa-intel-control.md)
ran on PCI 8086:46a6, Linux 7.3.5-zen1, AC power and the balanced profile.
Package temperature rose from 59 °C to 72 °C. The run did not measure GPU
frequency during draws.

Every run allocates three 1920×1080 RGBA32_UINT images and the same
readback buffer size for the selected active area. It draws in round-robin
order into one, two or three of the images. The inactive images are allocated
but receive no commands. Tiling, shader, barriers and attachment operations
follow the first sweep. Each run uses 96 warmup draws and 20 GPU timestamp
intervals. CPU readback follows the timed draws and checks all active images.
Seven blocks rotate the order of sizes. Each size ran in at most four of the
six orders of the reuse cases, and 1920×1080 ran only in table order or its
reverse, so its two-active-image case always ran second
(`benchmarks/workloads/offscreen/run.sh` lines 153–157 at commit 5bf7972).

```sh
out=benchmarks/experiments/local/reuse-controlled-repro
mkdir -p "$out"
nix develop -j 1 --cores 2 -c benchmarks/workloads/offscreen/run.sh result-mesa-control "$out" --traffic-sweep-reuse-controlled
nix develop -j 1 --cores 2 -c python3 benchmarks/workloads/offscreen/summarize.py "$out/frames.csv"
```

## Results

Median of seven block medians in milliseconds per draw.

| Active area | One active image | Two active images | Three active images |
| --- | ---: | ---: | ---: |
| 960×540 | 0.084 | 0.169 | 0.487 |
| 1120×630 | 0.115 | 0.592 | 0.749 |
| 1200×675 | 0.132 | 0.764 | 0.875 |
| 1280×720 | 0.217 | 0.922 | 0.994 |
| 1360×765 | 0.329 | 1.094 | 1.116 |
| 1440×810 | 0.570 | 1.241 | 1.259 |
| 1920×1080 | 2.199 | 2.267 | 2.220 |

At 720p, the block median ranges were 0.147–0.303 ms, 0.877–0.986 ms
and 0.966–1.039 ms for one, two and three active images. At 1080p the
ranges overlapped. All 147 trials passed their pixel checks. Separate
Khronos synchronization validation passed for all three active-image counts.

The measurements rule out allocation count alone as the explanation for the
720p gap. At 1120×630, two active images already lose much of the fast
path. At 960×540, two are much closer to one. This supports a working-set
effect. It does not establish which cache is involved. Inactive images do
not exercise image placement, residency or the attachment switch path in
the same way as active images.

Next, compare alternating image views with alternating equal-size,
disjoint rectangles in one image. Then vary the attachment byte width.
If the timing follows bytes touched even without an image switch, that
strengthens the working-set explanation. Record GPU frequency during a
longer confirmation run. A driver patch needs a production path that can
preserve the working set or avoid redundant traffic with verified correctness.
