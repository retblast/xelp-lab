{
  mkShell,
  bash,
  curl,
  git,
  jq,
  ripgrep,
  pkg-config,
  poppler-utils,
  python3,
  pciutils,
  mesa-demos,
  vulkan-tools,
  vulkan-headers,
  vulkan-loader,
  vulkan-validation-layers,
  glslang,
  libdrm,
  spirv-tools,
  strace,
}:
mkShell {
  packages = [
    bash curl git jq ripgrep pkg-config poppler-utils python3 pciutils
    mesa-demos vulkan-tools vulkan-headers vulkan-loader glslang libdrm spirv-tools strace
  ];
  # The validation runs find the pinned Khronos layer here. An explicit layer loads only when enabled.
  VK_ADD_LAYER_PATH = "${vulkan-validation-layers}/share/vulkan/explicit_layer.d";
}
