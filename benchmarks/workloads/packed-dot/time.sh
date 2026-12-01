#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 || ! -r $1 || ! -d $2 ]]; then
	printf 'Usage: %s INTEL_ICD EXISTING_OUTPUT_DIRECTORY\n' "$0" >&2
	exit 2
fi
workload=$(dirname -- "${BASH_SOURCE[0]}")
repo=$(realpath "$workload/../../..")
. "$repo/benchmarks/workloads/common.sh"
xelp_scrub_env
xelp_trap_errors
output=$2
xelp_require_empty_dir "$output"
build=$(mktemp -d)
trap 'rm -rf -- "$build"' EXIT
unset VK_ICD_FILENAMES VK_ADD_DRIVER_FILES
export VK_DRIVER_FILES
VK_DRIVER_FILES=$(realpath -- "$1")
export MESA_SHADER_CACHE_DISABLE=true VK_LOADER_LAYERS_DISABLE='~implicit~'

# Require dp4a in the packed capture's GEN Assembly and none in the scalar or control capture.
require_dp4a_only_in_packed() {
	local variant
	for variant in packed scalar control; do
		grep -q '^=== Executable .*: GEN Assembly ===$' "$1/$variant.txt" ||
			xelp_die "The $variant capture has no GEN Assembly: $1/$variant.txt"
		if awk '
			/^=== Executable .*: GEN Assembly ===$/ { assembly = 1; next }
			/^=== / { assembly = 0 }
			assembly && /^[[:space:]]*dp4a[[:space:]]/ { found = 1 }
			END { exit !found }
		' "$1/$variant.txt"; then
			[[ $variant == packed ]] ||
				xelp_die "The $variant capture has dp4a in GEN Assembly: $1/$variant.txt"
		elif [[ $variant == packed ]]; then
			xelp_die "The packed capture has no dp4a in GEN Assembly: $1/packed.txt"
		fi
	done
}

cc -O2 -std=c11 -Wall -Wextra -Werror -o "$build/inspect" "$workload/inspect.c" \
	$(pkg-config --cflags --libs vulkan)
{
	uname -sr
	printf 'icd=%s\n' "$VK_DRIVER_FILES"
	xelp_record_env
	xelp_source_identity "$repo" "$workload/inspect.c" "$workload/timing.spvasm.in" "$build/inspect"
} > "$output/setup.txt"
for variant in packed scalar control; do
	awk -v variant="$variant" '
		$0 != "DOT_STEP" { print; next }
		variant == "packed" { print "%delta = OpSDot %i %value %bi PackedVectorFormat4x8Bit"; next }
		variant == "control" { print "%delta = OpCopyObject %i %bi"; next }
		{
			split("0 8 16 24", offsets)
			for (lane = 1; lane <= 4; lane++) {
				printf "%%av%d = OpBitFieldSExtract %%i %%value %%c%s %%c8\n", lane, offsets[lane]
				printf "%%bv%d = OpBitFieldSExtract %%i %%bi %%c%s %%c8\n", lane, offsets[lane]
				printf "%%prod%d = OpIMul %%i %%av%d %%bv%d\n", lane, lane, lane
			}
			print "%pair1 = OpIAdd %i %prod1 %prod2"
			print "%pair2 = OpIAdd %i %prod3 %prod4"
			print "%delta = OpIAdd %i %pair1 %pair2"
		}
	' "$workload/timing.spvasm.in" > "$build/$variant.spvasm"
	spirv-as --target-env vulkan1.3 -o "$build/$variant.spv" "$build/$variant.spvasm"
	spirv-val --target-env vulkan1.3 "$build/$variant.spv"
	"$build/inspect" "$build/$variant.spv" > "$output/$variant.txt"
done
require_dp4a_only_in_packed "$output"

xelp_snapshot >> "$output/setup.txt"
printf 'block,variant,invocations,local_size,iterations,timestamp_bits,timestamp_period_ns,gpu_ns\n' > "$output/timestamps.csv"
orders=('packed scalar control' 'packed control scalar' 'scalar packed control'
        'scalar control packed' 'control packed scalar' 'control scalar packed')
for ((block = 0; block < 12; block++)); do
	IFS=' ' read -r -a order <<< "${orders[block % ${#orders[@]}]}"
	for variant in "${order[@]}"; do
		mode=--dot
		if [[ $variant == control ]]; then mode=--control; fi
		result=$("$build/inspect" "$build/$variant.spv" "$mode")
		sample=${result##*$'\n'}
		[[ $sample == sample,* ]] || { printf '%s\n' "$result" >&2; exit 1; }
		printf '%s,%s,%s\n' "$((block + 1))" "$variant" "${sample#sample,*,}" >> "$output/timestamps.csv"
		printf '%s,%s,%s\n' "$((block + 1))" "$variant" "${result%%$'\n'*}" >> "$output/devices.txt"
	done
done
xelp_snapshot >> "$output/setup.txt"
