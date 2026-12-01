#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C
mode=${3:-}
if [[ ${1:-} == --plan ]]; then mode=${2:-}; fi
if [[ ( ${1:-} == --plan && ( $# -gt 2 || $mode == --validate* ) ) ||
      ( ${1:-} != --plan && ( $# -lt 2 || $# -gt 3 || ! -d $1 || ! -d $2 ) ) ||
      ( ( $# == 3 || ( ${1:-} == --plan && $# == 2 ) ) &&
        $mode != --validate && $mode != --traffic && $mode != --validate-traffic && $mode != --traffic-discard &&
        $mode != --traffic-sweep && $mode != --traffic-sweep-fixed &&
        $mode != --sync-probe && $mode != --validate-sync && $mode != --traffic-sweep-reuse && $mode != --validate-traffic-reuse &&
        $mode != --traffic-sweep-reuse-controlled && $mode != --validate-traffic-reuse-controlled &&
        $mode != --traffic-regions && $mode != --traffic-regions-noccs && $mode != --validate-traffic-regions &&
        $mode != --traffic-regions-fixed-area && $mode != --validate-traffic-regions-fixed-area &&
        $mode != --traffic-regions-batched && $mode != --validate-traffic-regions-batched ) ]]; then
	printf 'Usage: %s MESA_PREFIX EXISTING_OUTPUT_DIRECTORY [--validate|--traffic|--traffic-discard|--traffic-sweep|--traffic-sweep-fixed|--validate-traffic|--sync-probe|--validate-sync|--traffic-sweep-reuse|--validate-traffic-reuse|--traffic-sweep-reuse-controlled|--validate-traffic-reuse-controlled|--traffic-regions|--traffic-regions-noccs|--validate-traffic-regions|--traffic-regions-fixed-area|--validate-traffic-regions-fixed-area|--traffic-regions-batched|--validate-traffic-regions-batched]\n       %s --plan [TIMED_MODE]\n' "$0" "$0" >&2
	exit 2
fi
scene=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo=$(realpath "$scene/../../..")
source "$repo/benchmarks/workloads/common.sh"
xelp_trap_errors
load_options=()
case $mode in
	--traffic-discard|--traffic-sweep) load_options=(--discard) ;;
	--traffic-sweep-fixed|--traffic-sweep-reuse) load_options=(--discard --fixed-target) ;;
esac
header=block,width,height,iterations,frame,gpu_ns
marker=sample
cases=('640 360 0' '1280 720 0' '1920 1080 0' '1280 720 32' '1280 720 128')
if [[ $mode == --traffic* ]]; then
	header=block,width,height,fetches,target_bytes,texture_side,frame,gpu_ns
	marker=traffic
	cases=('1280 720 1 1 2048' '1280 720 4 1 2048' '1280 720 8 1 2048' '1280 720 8 1 256'
	       '1920 1080 0 1 256' '1920 1080 0 2 256' '1920 1080 0 4 256' '1280 720 0 4 256')
fi
if [[ $mode == --traffic-sweep* ]]; then
	cases=('1280 720 0 4 256' '1440 810 0 4 256' '1536 864 0 4 256'
	       '1600 900 0 4 256' '1664 936 0 4 256' '1792 1008 0 4 256' '1920 1080 0 4 256')
fi
if [[ $mode == --traffic-sweep-reuse-controlled ]]; then
	cases=('960 540 0 4 256' '1120 630 0 4 256' '1200 675 0 4 256'
	       '1280 720 0 4 256' '1360 765 0 4 256' '1440 810 0 4 256' '1920 1080 0 4 256')
fi
if [[ $mode == --traffic-regions* ]]; then
	cases=('960 540 0 4 256' '1120 630 0 4 256' '1280 720 0 4 256' '1440 810 0 4 256'
	       '1120 630 0 2 256' '1280 720 0 2 256' '1440 810 0 2 256')
	header+=,region_case
fi
if [[ $mode == --traffic-sweep-reuse* ]]; then header+=,targets; fi
if [[ $mode == --sync-probe ]]; then cases=('1280 720 0 4 256' '1920 1080 0 4 256'); fi
scopes=(broad color grouped)
region_options=(--single-region --split-regions --split-images)
orders=('1 2 3' '1 3 2' '2 1 3' '2 3 1' '3 1 2' '3 2 1')
# Print one line per trial in run order: block, position, case, scene arguments, variant.
trial_plan() {
	local blocks=${#cases[@]} block position index variant arguments i
	local -a variants options
	if [[ $mode == --sync-probe ]]; then blocks=3; fi
	for ((block = 1; block <= blocks; block++)); do
		for ((position = 0; position < ${#cases[@]}; position++)); do
			# Rotate the order so each case runs once in each position.
			index=$(((position + block - 1) % ${#cases[@]}))
			variants=(1)
			if [[ $mode == --sync-probe ]]; then
				# Three blocks cannot rotate two sizes. They rotate the scopes within each size.
				index=$position
				variants=()
				for i in 0 1 2; do variants+=("${scopes[(i + block - 1) % 3]}"); done
			fi
			if [[ $mode == --traffic-sweep-reuse ]]; then
				# Alternate the variant order of each case from block to block.
				variants=(1 3)
				if (( (block + index) % 2 )); then variants=(3 1); fi
			fi
			if [[ $mode == --traffic-sweep-reuse-controlled || $mode == --traffic-regions* ]]; then
				# Seven blocks give each case all six orders of the three variants.
				read -r -a variants <<< "${orders[(block + index) % 6]}"
			fi
			for variant in "${variants[@]}"; do
				options=("${load_options[@]}")
				if [[ $mode == --sync-probe ]]; then options=(--discard "--sync-$variant"); fi
				if [[ $mode == --traffic-sweep-reuse && $variant == 3 ]]; then options=(--discard --rotate-targets); fi
				if [[ $mode == --traffic-sweep-reuse-controlled ]]; then options=(--discard "--reuse-$variant"); fi
				if [[ $mode == --traffic-regions* ]]; then options=(--discard "${region_options[variant - 1]}"); fi
				arguments=${cases[index]}
				if (( ${#options[@]} )); then arguments+=" ${options[*]}"; fi
				printf '%s,%s,%s,%s,%s\n' "$block" "$position" "$index" "$arguments" "$variant"
			done
		done
	done
}
if [[ ${1:-} == --plan ]]; then
	printf 'block,position,case,arguments,variant\n'
	trial_plan
	exit 0
fi
out=$(realpath -- "$2")
xelp_require_empty_dir "$out"
build=$(mktemp -d)
trap 'rm -rf -- "$build"' EXIT
driver=$(realpath -- "$1")
xelp_scrub_env
export MESA_SHADER_CACHE_DISABLE=true VK_LOADER_LAYERS_DISABLE='~implicit~'
if [[ $mode == *reuse* || $mode == *regions* ]]; then unset INTEL_DEBUG; fi
if [[ $mode == *-regions-batched ]]; then export XELP_BATCH_REGIONS=1; fi
if [[ $mode == *-regions-fixed-area || $mode == *-regions-batched ]]; then export XELP_FIXED_RENDER_AREA=1; fi
if [[ $mode == --traffic-regions-noccs ]]; then export INTEL_DEBUG=noccs; fi
fragment=scene.frag
if [[ $mode == *traffic* || $mode == *sync* ]]; then fragment=traffic.frag; fi
glslangValidator -V --target-env vulkan1.3 "$scene/scene.vert" -o "$build/vert.spv"
glslangValidator -V --target-env vulkan1.3 "$scene/$fragment" -o "$build/frag.spv"
for stage in vert frag; do spirv-val --target-env vulkan1.3 "$build/$stage.spv"; done
cc -O2 -std=c11 -Wall -Wextra -Werror -o "$build/scene" "$scene/scene.c" \
	$(pkg-config --cflags --libs vulkan)
args=("$build/scene" "$build/vert.spv" "$build/frag.spv")
if [[ $mode == --validate* ]]; then
	# The salted build salts each draw, so its pixel check fails unless the timed draws wrote every checked pixel.
	glslangValidator -V --target-env vulkan1.3 -DXELP_SALT_DRAWS "$scene/scene.vert" -o "$build/salted-vert.spv"
	glslangValidator -V --target-env vulkan1.3 -DXELP_SALT_DRAWS "$scene/$fragment" -o "$build/salted-frag.spv"
	# The control build has a known hazard that synchronization validation must report.
	glslangValidator -V --target-env vulkan1.3 "$scene/traffic.frag" -o "$build/control-frag.spv"
	for stage in salted-vert salted-frag control-frag; do spirv-val --target-env vulkan1.3 "$build/$stage.spv"; done
	cc -O2 -std=c11 -Wall -Wextra -Werror -DXELP_SALT_DRAWS -o "$build/scene-salted" "$scene/scene.c" \
		$(pkg-config --cflags --libs vulkan)
	cc -O2 -std=c11 -Wall -Wextra -Werror -DXELP_SEED_HAZARD -o "$build/scene-hazard" "$scene/scene.c" \
		$(pkg-config --cflags --libs vulkan)
	salted=("$build/scene-salted" "$build/salted-vert.spv" "$build/salted-frag.spv")
	xelp_validation_env "$build"
	env -u XELP_BATCH_REGIONS XELP_FIXED_RENDER_AREA=1 "$repo/scripts/verify-mesa" "$driver" vulkan 64 -- \
		"$build/scene-hazard" "$build/vert.spv" "$build/control-frag.spv" 320 180 0 4 256 --discard --split-regions \
		> "$out/validation-control.log" 2>&1 || true
	xelp_require_hazard_report "$out/validation-control.log"
	cases=('320 180 32')
	if [[ $mode == --validate-traffic ]]; then cases=('320 180 8 1 2048' '320 180 0 2 256' '320 180 0 4 256 --discard' '320 180 0 4 256 --discard --fixed-target'); fi
	if [[ $mode == --validate-traffic-reuse ]]; then cases=('320 180 0 4 256 --discard --rotate-targets'); fi
	if [[ $mode == --validate-traffic-reuse-controlled ]]; then
		cases=('320 180 0 4 256 --discard --reuse-1' '320 180 0 4 256 --discard --reuse-2'
		       '320 180 0 4 256 --discard --reuse-3')
	fi
	if [[ $mode == --validate-traffic-regions* ]]; then
		cases=('320 180 0 4 256 --discard --single-region' '320 180 0 4 256 --discard --split-regions'
		       '320 180 0 2 256 --discard --split-images')
	fi
	if [[ $mode == --validate-sync ]]; then
		cases=('320 180 0 4 256 --discard --sync-broad' '320 180 0 4 256 --discard --sync-color'
		       '320 180 0 4 256 --discard --sync-grouped')
	fi
	for index in "${!cases[@]}"; do
		read -r -a params <<< "${cases[index]}"
		pixels=57600
		if [[ $mode == --validate-traffic-reuse ]]; then pixels=172800; fi
		if [[ $mode == --validate-traffic-reuse-controlled ]]; then pixels=$((57600 * (index + 1))); fi
		if [[ $mode == --validate-traffic-regions* && $index != 0 ]]; then pixels=115200; fi
		for build_name in normal salted; do
			run=("${args[@]}")
			log=$out/validation-$index.log
			if [[ $build_name == salted ]]; then run=("${salted[@]}") log=$out/validation-salted-$index.log; fi
			"$repo/scripts/verify-mesa" "$driver" vulkan 64 -- "${run[@]}" "${params[@]}" "${load_options[@]}" > "$log" 2>&1 ||
				xelp_die "The validation run failed. See $log"
			xelp_require_clean_validation "$log"
			grep -Fq "PASS: $pixels pixels" "$log" || xelp_die "The pixel check did not pass. See $log"
		done
	done
	printf 'PASS: Khronos validation and CPU pixel check\n'
	exit 0
fi
probe=(320 180 32)
if [[ $mode == --traffic* ]]; then probe=(320 180 8 1 256); fi
if [[ $mode == --sync-probe ]]; then probe=(320 180 0 4 256 --discard --sync-color); fi
"$repo/scripts/verify-mesa" "$driver" vulkan 64 -- "${args[@]}" "${probe[@]}" > "$out/provenance.log" 2>&1 ||
	xelp_die "The provenance run failed. See $out/provenance.log"
grep -q '^PASS:' "$out/provenance.log" || xelp_die "The provenance run did not pass. See $out/provenance.log"
{
	uname -sr
	printf 'driver=%s\nmode=%s\nINTEL_DEBUG=%s\n' "$driver" "${mode:-arithmetic}" "${INTEL_DEBUG:-}"
	xelp_record_env
	xelp_source_identity "$repo" "$scene/scene.c" "$scene/scene.vert" "$scene/$fragment" \
		"$build/scene" "$build/vert.spv" "$build/frag.spv"
	xelp_snapshot
} > "$out/setup.txt"
mapfile -t plan < <(trial_plan)
{ printf 'block,position,case,arguments,variant\n'; printf '%s\n' "${plan[@]}"; } > "$out/plan.csv"
if [[ $mode == --sync-probe ]]; then
	printf 'block,width,height,scope,group,gpu_ns_per_draw\n' > "$out/frames.csv"
	for trial in "${plan[@]}"; do
		IFS=, read -r block _ _ arguments scope <<< "$trial"
		read -r -a params <<< "$arguments"
		log=$out/$block-${params[0]}x${params[1]}-$scope.log
		timeout 8s "$repo/scripts/with-mesa" "$driver" vulkan 64 -- "${args[@]}" "${params[@]}" > "$log" ||
			xelp_die "The trial failed. See $log"
		[[ $(grep -c '^sync,' "$log") == 6 ]] || xelp_die "Expected six sync lines in $log"
		grep -Fq "PASS: $((params[0] * params[1])) pixels" "$log" || xelp_die "The pixel check did not pass. See $log"
		sed -n "s/^sync,/$block,/p" "$log" >> "$out/frames.csv"
	done
	for scope in "${scopes[@]}"; do
		INTEL_DEBUG=pc timeout 8s "$repo/scripts/with-mesa" "$driver" vulkan 64 -- "${args[@]}" \
			320 180 0 4 256 --discard "--sync-$scope" > "$out/trace-$scope.log" 2>&1 ||
			xelp_die "The trace run failed. See $out/trace-$scope.log"
		grep -Fq 'PASS: 57600 pixels' "$out/trace-$scope.log" ||
			xelp_die "The pixel check did not pass. See $out/trace-$scope.log"
	done
	xelp_snapshot >> "$out/setup.txt"
	exit 0
fi
printf '%s\n' "$header" > "$out/frames.csv"
for trial in "${plan[@]}"; do
	IFS=, read -r block position _ arguments targets <<< "$trial"
	read -r -a params <<< "$arguments"
	checked_regions=$targets
	if [[ $mode == --traffic-regions* && $targets == 3 ]]; then checked_regions=2; fi
	log=$out/$block-${params[0]}x${params[1]}-$position-$targets.log
	timeout 15s "$repo/scripts/with-mesa" "$driver" vulkan 64 -- "${args[@]}" "${params[@]}" > "$log" ||
		xelp_die "The trial failed. See $log"
	[[ $(grep -c "^$marker," "$log") == 20 ]] || xelp_die "Expected 20 $marker lines in $log"
	grep -Fq "PASS: $((params[0] * params[1] * checked_regions)) pixels" "$log" ||
		xelp_die "The pixel check did not pass. See $log"
	suffix=
	if [[ $mode == --traffic-sweep-reuse* || $mode == --traffic-regions* ]]; then suffix=,$targets; fi
	sed -n "s/^$marker,\(.*\)$/$block,\1$suffix/p" "$log" >> "$out/frames.csv"
done
xelp_snapshot >> "$out/setup.txt"
