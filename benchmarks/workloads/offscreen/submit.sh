#!/usr/bin/env bash
set -euo pipefail
if [[ $# != 2 || ! -d $1 || ! -d $2 ]]; then
	printf 'Usage: %s MESA_PREFIX EXISTING_OUTPUT_DIRECTORY\n' "$0" >&2
	exit 2
fi
scene=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo=$(realpath "$scene/../../..")
source "$repo/benchmarks/workloads/common.sh"
xelp_trap_errors
out=$(realpath -- "$2")
driver=$(realpath -- "$1")
xelp_require_empty_dir "$out"
build=$(mktemp -d)
trap 'rm -rf -- "$build"' EXIT
xelp_scrub_env
export LC_ALL=C MESA_SHADER_CACHE_DISABLE=true VK_LOADER_LAYERS_DISABLE='~implicit~'
unset INTEL_DEBUG
glslangValidator -V --target-env vulkan1.3 "$scene/scene.vert" -o "$build/vert.spv"
glslangValidator -V --target-env vulkan1.3 "$scene/traffic.frag" -o "$build/frag.spv"
for stage in vert frag; do spirv-val --target-env vulkan1.3 "$build/$stage.spv"; done
cc -O2 -std=c11 -Wall -Wextra -Werror -o "$build/scene" "$scene/scene.c" \
	$(pkg-config --cflags --libs vulkan)
# The control build has a known hazard that synchronization validation must report.
cc -O2 -std=c11 -Wall -Wextra -Werror -DXELP_SEED_HAZARD -o "$build/scene-hazard" "$scene/scene.c" \
	$(pkg-config --cflags --libs vulkan)
args=("$build/scene" "$build/vert.spv" "$build/frag.spv" 320 180 0 1 256 --discard --submit-probe)
xelp_validation_env "$build"
XELP_FIXED_RENDER_AREA=1 "$repo/scripts/verify-mesa" "$driver" vulkan 64 -- \
	"$build/scene-hazard" "$build/vert.spv" "$build/frag.spv" 320 180 0 4 256 --discard --split-regions \
	> "$out/validation-control.log" 2>&1 || true
xelp_require_hazard_report "$out/validation-control.log"
"$repo/scripts/verify-mesa" "$driver" vulkan 64 -- "${args[@]}" > "$out/validation.log" 2>&1 ||
	xelp_die "The validation run failed. See $out/validation.log"
xelp_require_clean_validation "$out/validation.log"
grep -Fq 'PASS: final submitted draw matches the CPU reference' "$out/validation.log" ||
	xelp_die "The final draw check did not pass. See $out/validation.log"
unset VK_INSTANCE_LAYERS VK_LOADER_DEBUG VK_LAYER_SETTINGS_PATH
{
	uname -sr
	printf 'driver=%s\n' "$driver"
	xelp_record_env
	xelp_source_identity "$repo" "$scene/scene.c" "$scene/scene.vert" "$scene/traffic.frag" \
		"$build/scene" "$build/vert.spv" "$build/frag.spv"
	xelp_snapshot
} > "$out/setup.txt"
printf 'block,unused_allocations,batch_size,sample,cpu_ns,wall_ns,complete_ns\n' > "$out/submit.csv"
counts=(0 128 512)
for block in {1..6}; do
	for index in "${!counts[@]}"; do
		count=${counts[(block - 1 + index) % 3]}
		log=$out/$block-$count.log
		XELP_UNUSED_ALLOCATIONS=$count timeout 12s "$repo/scripts/with-mesa" "$driver" vulkan 64 -- "${args[@]}" > "$log" ||
			xelp_die "The trial failed. See $log"
		[[ $(grep -c '^submit,' "$log") == 128 ]] || xelp_die "Expected 128 submit lines in $log"
		grep -Fq 'PASS: final submitted draw matches the CPU reference' "$log" ||
			xelp_die "The final draw check did not pass. See $log"
		sed -n "s/^submit,/$block,/p" "$log" >> "$out/submit.csv"
	done
done
if command -v strace >/dev/null; then
	for count in 0 512; do
		XELP_UNUSED_ALLOCATIONS=$count timeout 15s strace -f -qq -v -T -e trace=ioctl -o "$out/submit-$count.strace" \
			"$repo/scripts/with-mesa" "$driver" vulkan 64 -- "${args[@]}" > "$out/trace-$count.log" ||
			xelp_die "The traced run failed. See $out/trace-$count.log"
		grep -Fq 'PASS: final submitted draw matches the CPU reference' "$out/trace-$count.log" ||
			xelp_die "The final draw check did not pass. See $out/trace-$count.log"
	done
fi
