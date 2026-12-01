# Intel-only Mesa control

The lab flake resolves Mesa 26.3.1 from the pinned Nixpkgs revision. The control uses only ANV and Iris in its Vulkan and Gallium driver lists. It keeps the Nixpkgs package patches and adds no lab patches.

| Item | Store path |
| --- | --- |
| Derivation | `/nix/store/8y6vf6ghnmrydqrfib2pxj5ynyj5x6kb-mesa-26.3.1.drv` |
| Output | `/nix/store/rn3371dj9b5hyvl1iywvz60zlwb9sdw4-mesa-26.3.1` |

## Build attempt · 2026-11-30 UTC

The build started with one Nix job and two build cores. Nix downloaded most of the requested store paths. Transfers for LLVM, Clang, and other large inputs stalled. Nix retried from partial offsets and recovered enough to run Meson.

The first attempt failed at Meson configuration. Nixpkgs enables features selected as auto, but no selected driver supports the Gallium VA frontend. The lab package now sets `-Dgallium-va=disabled`. The retry configured, compiled, and installed successfully. The ignored `result-mesa-control` link keeps this output available for future comparisons. Build and verification logs remain under `benchmarks/experiments/local/`. The build does not activate the output.

The [smoke script](../scripts/smoke-mesa) passed on both the installed 64-bit Mesa 26.3.1 and the new Intel-only output. It confirmed the ANV ICD, traced the Mesa GLX vendor and Gallium libraries, checked the accelerated Alder Lake GT2 renderer, and passed all 48 packed-dot CPU comparisons. Flake evaluation passed. The experimental 32-bit output was evaluated only. No comparative performance run was made.

## Reproduce

```sh
nix build -j 1 --cores 2 -o result-mesa-control .#mesa-experimental
prefix=$(nix build --no-link --print-out-paths -j 1 --cores 2 .#mesa-experimental) || exit
logs=benchmarks/experiments/local/mesa-intel-control-smoke
mkdir -p "$logs"
nix develop -j 1 --cores 2 -c scripts/smoke-mesa "$prefix" "$logs"
```
