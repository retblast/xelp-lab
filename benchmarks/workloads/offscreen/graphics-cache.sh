#!/usr/bin/env bash
set -euo pipefail
if [[ $# != 3 || ! -d $1 || ! -d $2 || ! -d $3 ]]; then
	printf 'Usage: %s CONTROL_MESA CANDIDATE_MESA EXISTING_OUTPUT_DIRECTORY\n' "$0" >&2
	exit 2
fi
scene=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo=$(realpath "$scene/../../..")
source "$repo/benchmarks/workloads/common.sh"
xelp_trap_errors
out=$(realpath -- "$3")
xelp_require_empty_dir "$out"
declare -A drivers=([control]="$(realpath -- "$1")" [candidate]="$(realpath -- "$2")") libraries hashes
# Resolve each ICD library as the Vulkan loader does, and refuse an A/A comparison.
for name in control candidate; do
	icd=${drivers[$name]}/share/vulkan/icd.d/intel_icd.x86_64.json
	[[ -r $icd ]] || xelp_die "Missing Intel ICD: $icd"
	library=$(jq -er '.ICD.library_path' "$icd") || xelp_die "No library_path in $icd"
	case $library in
		/*) ;;
		*/*) library=${icd%/*}/$library ;;
		*) xelp_die "Cannot resolve library_path $library in $icd. The loader finds a bare name through the dynamic linker search path, not the prefix." ;;
	esac
	libraries[$name]=$(realpath -e -- "$library") || xelp_die "Missing driver library: $library"
	hash=$(sha256sum -- "${libraries[$name]}")
	hashes[$name]=${hash%% *}
done
if [[ ${libraries[control]} == "${libraries[candidate]}" || ${hashes[control]} == "${hashes[candidate]}" ]]; then
	xelp_die "Control and candidate use the same driver library: ${libraries[control]} and ${libraries[candidate]} (sha256 ${hashes[control]})"
fi
build=$(mktemp -d)
trap 'rm -rf -- "$build"' EXIT
xelp_scrub_env
export LC_ALL=C MESA_SHADER_CACHE_DISABLE=true VK_LOADER_LAYERS_DISABLE='~implicit~'
unset INTEL_DEBUG
for stage in vert frag; do
	glslangValidator -V --target-env vulkan1.3 "$scene/scene.$stage" -o "$build/$stage.spv"
	spirv-val --target-env vulkan1.3 "$build/$stage.spv"
done
cc -O2 -std=c11 -Wall -Wextra -Werror -o "$build/scene" "$scene/scene.c" \
	$(pkg-config --cflags --libs vulkan)
args=("$build/scene" "$build/vert.spv" "$build/frag.spv" 320 180 32)
{
	uname -sr
	for name in control candidate; do printf '%s=%s\n' "$name" "${drivers[$name]}"; done
	for name in control candidate; do
		printf '%s_library=%s\n%s_library_sha256=%s\n' "$name" "${libraries[$name]}" "$name" "${hashes[$name]}"
	done
	xelp_record_env
	xelp_source_identity "$repo" "$scene/scene.c" "$scene/scene.vert" "$scene/scene.frag" \
		"$build/scene" "$build/vert.spv" "$build/frag.spv"
	xelp_snapshot
} > "$out/setup.txt"
for name in control candidate; do
	XELP_GRAPHICS_CACHE="$out/$name.bin" XELP_GRAPHICS_CACHE_SEED=1 \
		"$repo/scripts/verify-mesa" "${drivers[$name]}" vulkan 64 -- "${args[@]}" > "$out/seed-$name.log" 2>&1 ||
		xelp_die "The seed run failed. See $out/seed-$name.log"
	grep -Eq '^graphics-cache,1,[0-9]+,0$' "$out/seed-$name.log" ||
		xelp_die "The seed run did not report one cache miss. See $out/seed-$name.log"
	grep -Fq 'PASS: 57600 pixels' "$out/seed-$name.log" ||
		xelp_die "The pixel check did not pass. See $out/seed-$name.log"
done
printf 'block,driver,call,wall_ns,app_cache_hit\n' > "$out/graphics-cache.csv"
for block in {1..12}; do
	if ((block % 2)); then order=(control candidate); else order=(candidate control); fi
	for name in "${order[@]}"; do
		log=$out/$block-$name.log
		XELP_GRAPHICS_CACHE="$out/$name.bin" timeout 8s \
			"$repo/scripts/with-mesa" "${drivers[$name]}" vulkan 64 -- "${args[@]}" > "$log" ||
			xelp_die "The trial failed. See $log"
		[[ $(grep -Ec '^graphics-cache,[12],[0-9]+,1$' "$log") == 2 ]] ||
			xelp_die "Expected two cache hits in $log"
		grep -Fq 'PASS: 57600 pixels' "$log" || xelp_die "The pixel check did not pass. See $log"
		sed -n "s/^graphics-cache,/$block,$name,/p" "$log" >> "$out/graphics-cache.csv"
	done
done
if command -v strace >/dev/null; then
	for name in control candidate; do
		XELP_GRAPHICS_CACHE="$out/$name.bin" XELP_GRAPHICS_TRACE=1 timeout 8s \
			strace -f -qq -yy -T -e trace=ioctl,mmap,write -o "$out/$name.strace" \
			"$repo/scripts/with-mesa" "${drivers[$name]}" vulkan 64 -- "${args[@]}" \
			> "$out/$name-traced.log" 2> "$out/$name-traced-phases.log" ||
			xelp_die "The traced run failed. See $out/$name-traced-phases.log"
		grep -Fq 'PASS: 57600 pixels' "$out/$name-traced.log" ||
			xelp_die "The pixel check did not pass. See $out/$name-traced.log"
	done
fi
