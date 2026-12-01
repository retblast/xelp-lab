#!/usr/bin/env bash
# Build the unprivileged workload and wait for a separate perf capture.
set -euo pipefail
if [[ $# -lt 2 || $# -gt 3 || ! -d $1 || ! -d $2 || ( $# == 3 && $3 != --check ) ]]; then
	printf 'Usage: %s MESA_PREFIX EXISTING_OUTPUT_DIRECTORY [--check]\n' "$0" >&2
	exit 2
fi
scene=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo=$(realpath "$scene/../../..")
source "$repo/benchmarks/workloads/common.sh"
xelp_trap_errors
out=$(realpath -- "$2")
xelp_require_empty_dir "$out"
driver=$(realpath -- "$1")
build=$(mktemp -d)
trap 'rm -rf -- "$build"' EXIT
xelp_scrub_env
export LC_ALL=C MESA_SHADER_CACHE_DISABLE=true VK_LOADER_LAYERS_DISABLE='~implicit~'
unset INTEL_DEBUG
for stage in vert frag; do
	shader=scene.vert
	if [[ $stage == frag ]]; then shader=traffic.frag; fi
	glslangValidator -V --target-env vulkan1.3 "$scene/$shader" -o "$build/$stage.spv"
	spirv-val --target-env vulkan1.3 "$build/$stage.spv"
done
cc -O2 -std=c11 -Wall -Wextra -Werror -o "$build/scene" "$scene/scene.c" \
	$(pkg-config --cflags --libs vulkan)
args=("$build/scene" "$build/vert.spv" "$build/frag.spv")
"$repo/scripts/verify-mesa" "$driver" vulkan 64 -- "${args[@]}" 320 180 0 4 256 --discard --fixed-target \
	>"$out/provenance.log" 2>&1 || xelp_die "The provenance run failed. See $out/provenance.log"
grep -Fq 'PASS: 57600 pixels' "$out/provenance.log" ||
	xelp_die "The pixel check did not pass. See $out/provenance.log"
{
	uname -sr
	printf 'driver=%s\n' "$driver"
	xelp_record_env
	xelp_source_identity "$repo" "$scene/scene.c" "$scene/scene.vert" "$scene/traffic.frag" \
		"$build/scene" "$build/vert.spv" "$build/frag.spv"
	xelp_snapshot
} > "$out/setup.txt"
args=("$repo/scripts/with-mesa" "$driver" vulkan 64 -- "${args[@]}")
if [[ ${3:-} == --check ]]; then
	timeout 6s "${args[@]}" 640 360 0 4 256 --discard --imc >"$out/check.log" ||
		xelp_die "The check run failed. See $out/check.log"
	grep -Fq 'PASS: 230400 pixels' "$out/check.log" || xelp_die "The pixel check did not pass. See $out/check.log"
	grep '^window,' "$out/check.log" || xelp_die "No window line in $out/check.log"
else
	python3 "$scene/imc.py" collect "$out" "${args[@]}"
fi
