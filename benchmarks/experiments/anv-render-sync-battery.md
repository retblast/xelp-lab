# ANV wide-target synchronization on battery

Measured on 2026-11-30 UTC with the unpatched Intel-only Mesa 26.3.1 control, Alder Lake-P GT2 (8086:46a6), and i915 on kernel 7.3.5-zen1. AC was disconnected and the balanced profile was active. The final timed suite took about two seconds of wall time. There was no driver rebuild or power-setting change.

The benchmark draws to the same kind of 16-byte-per-pixel target as the [traffic experiment](anv-render-traffic.md), with zero texture fetches. It discards the old attachment contents. Each trial uses 12 warm-up draws and six timestamped groups of four draws. Each group yields one GPU interval divided by four. Three blocks rotate the order of the modes at each resolution.

- **Broad:** use a separate rendering instance per draw and a broad execution scope for the color-write dependency.
- **Color:** retain the rendering instances and color-write dependency, but limit execution scope to color attachment output.
- **Grouped:** use the color dependency between groups and put four draws in one rendering instance. Color writes within that instance follow Vulkan rasterization order. [Vulkan rasterization order](https://docs.vulkan.org/spec/latest/chapters/primsrast.html#primsrast-order)

After the start timestamp of every timed group, all three modes record a memory barrier with source stage `ALL_COMMANDS`, destination stage `ALL_GRAPHICS` and no access masks. Warm-up draws have no such barrier (`benchmarks/workloads/offscreen/scene.c` lines 596–610 at commit 5bf7972). One of the four timed draws in Color, and each timed rendering instance in Grouped, therefore follows a broad execution dependency.

All last-image pixel comparisons passed. Separate Khronos synchronization validation passed for all three modes and for the existing arithmetic path.

## Results

Values are the median and range of three block medians in milliseconds per draw. The separate trace counts are emitted `PIPE_CONTROL` commands carrying each flag in a 320×180 trial. The trace runs are outside the reported timings.

| Mode | 720p median (range) | 1080p median (range) | Render-target flush flag | Command-stream stall flag |
| --- | ---: | ---: | ---: | ---: |
| Broad | 0.409 (0.303–0.512) | 2.462 (2.336–2.650) | 42 | 44 |
| Color | 0.229 (0.149–0.431) | 2.711 (2.389–2.847) | 42 | 15 |
| Grouped | 0.422 (0.171–0.427) | 2.582 (2.550–2.587) | 15 | 15 |

Narrowing the scope reduced emitted stall flags. Grouping also reduced emitted render-target flush flags by 27. The 1080p slowdown persisted in both cases, and the block ranges overlapped. Within timed groups that all contained the broad start barrier, this test found no reliable benefit from these synchronization changes ([independent review](../../reports/independent-review.md)). The trace counts describe emitted commands. They do not measure cache traffic or time spent flushing. [Pinned ANV barrier path](https://gitlab.freedesktop.org/mesa/mesa/-/blob/fec8830e9c94b1d67f3d8469467d5529fb2978cd/src/intel/vulkan/genX_cmd_buffer.c#L5813)

Sysfs exposed a free-running memory-controller PMU. An unprivileged `perf_event_open` attempt for its system-wide total-traffic event returned `EACCES` with `perf_event_paranoid=2`. No memory-controller rate was measured. Memory traffic and cache capacity remain hypotheses. Keep M8 open and avoid an ANV patch based on the current trace alone. A later counter capture should pair a measured idle interval with a longer repeatable workload on AC and account for non-GPU traffic.

## Reproduce

Run in a new output directory. The probe is short by design.

```sh
out=benchmarks/experiments/local/sync-probe-new
mkdir -p "$out"
nix develop -j 1 --cores 2 -c benchmarks/workloads/offscreen/run.sh \
  result-mesa-control "$out" --sync-probe
nix develop -j 1 --cores 2 -c python3 benchmarks/workloads/offscreen/summarize.py "$out/frames.csv"
```

Use `--validate-sync` with the Khronos layer manifest on `VK_LAYER_PATH` to run the three validation cases separately.
