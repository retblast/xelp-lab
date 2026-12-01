# Nix development and integration

The flake pins the running Nixpkgs revision and its archive hash. Mesa 26.3.1 also has a fixed source hash in the pinned Nixpkgs package. The 64-bit and 32-bit baseline outputs preserve its package options. The experimental outputs build only ANV and Iris. Compare any patch against an unpatched Intel-only build with the same arguments and patches list empty. `nix/packages/mesa.nix` takes the patch list. The debug output enables optimized debug symbols.

```sh
nix build -j 2 --cores 2 .#mesa-experimental -o result-mesa
scripts/verify-mesa ./result-mesa vulkan 64 -- vulkaninfo --summary
scripts/verify-mesa ./result-mesa glx 64 -- glxinfo -B
```

The development shell sets `VK_ADD_LAYER_PATH` to the pinned `vulkan-validation-layers` package, so the runners' validation modes find the Khronos layer without a manual path. The layer loads only when a runner enables it.

Use `mesa-experimental32` and `vulkan-tools32` for a proven 32-bit executable. For Vulkan, the launcher selects the target Intel ICD manifest. For GLX, it selects Mesa's GLX vendor library and puts the prefix's `lib` first on the library path. Mesa 24.2 and later ignore `LIBGL_DRIVERS_PATH`, so that library path selects the Gallium driver. The checker confirms dynamic linker initialization of the target library. Also check the Vulkan device or GL renderer reported by the app. GLX tracing identifies Mesa's GLX vendor library. Use the reported accelerated renderer as the Iris smoke-test criterion. EGL and native Wayland OpenGL need separate loader validation.

## Steam

At the pinned revision, the Steam FHS wrapper exports both `/run/opengl-driver` and `/run/opengl-driver-32` for DRI and EGL. Pressure-vessel builds its own graphics provider view. The native launch script alone is insufficient for container validation. Record the runtime and container graphics provider. Inspect game-process mappings and the container-relative ICD and DRI paths, then compare the libraries against both intended store outputs. Start with one 64-bit and one 32-bit Vulkan game or a small probe in the corresponding runtime.

## Opt-in systems

The pin declares `hardware.graphics.package`, `hardware.graphics.package32`, and `hardware.graphics.enable32Bit` in `nixos/modules/hardware/graphics.nix`. The current host uses graphics with 32-bit support and has a custom Zen kernel package. Its configuration was read only.

The exported Mesa module is opt-in. Use it in a separate specialisation if approved. It replaces Mesa package selection within that configuration. Retain the parent system, extra graphics packages, and the chosen 32-bit enablement. This Intel-only build is for the target machine.

The pinned kernel module defines `boot.kernelPackages` and appends `boot.kernelPatches` as a package-set extension. The separate kernel output is a stock Nixpkgs package for build and source comparison. It does not reproduce the active Zen kernel. An actual i915 or Xe boot experiment requires a separately evaluated kernel config and a reviewed boot plan. See [kernel recovery](../reports/kernel-recovery.md).
