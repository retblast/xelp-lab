# XeLP Lab

XeLP Lab studies the open Linux graphics stack on Alder Lake-P GT2. The first investigation checks whether ANV emits a native packed integer dot product.

## Start here

- [Current status](STATUS.md)
- [Roadmap and experiment backlog](ROADMAP.md)
- [Hardware and software profile](hardware/capabilities.md)
- [Technical references](research/references/index.md)
- [Benchmark protocol](benchmarks/README.md)
- [Nix and Steam integration notes](nix/README.md)

## Reproduce the baseline

Run the read-only inventory as a normal user. Keep the full output local.

```sh
nix flake check --no-build
nix develop -j 2 --cores 2
mkdir -p hardware/system-profile/local
scripts/inventory > hardware/system-profile/local/inventory.txt
scripts/verify-mesa /run/opengl-driver vulkan 64 -- vulkaninfo --summary
scripts/verify-mesa /run/opengl-driver glx 64 -- glxinfo -B
```

Use `scripts/with-mesa DRIVER_PREFIX API WIDTH -- COMMAND` for a native workload after the driver check. The tracing wrapper adds overhead, so take timings in a separate run. See the Nix notes for the Intel-only build, 32-bit applications, and Steam containers.

The [packed-dot workload](benchmarks/workloads/packed-dot/) validates SPIR-V, inspects assembly after compute pipeline compilation, checks execution against a CPU reference, and times packed against scalar arithmetic. See the [experiment notes](research/hypotheses/packed-dot.md).

## Check the tooling

`tests/run-all.sh` runs the test suites under `tests/`. They need no GPU and write only to temporary directories. Run them in the pinned development shell after changing a workload, runner, summarizer, or script.
