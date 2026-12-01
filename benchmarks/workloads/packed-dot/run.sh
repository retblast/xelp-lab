#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 || ! -r $1 || ( $# == 2 && $2 != --execute ) ]]; then
	printf 'Usage: %s /path/to/intel_icd.x86_64.json [--execute]\n' "$0" >&2
	exit 2
fi

icd=$(realpath -- "$1")
workload=$(dirname -- "${BASH_SOURCE[0]}")
repo=$(realpath "$workload/../../..")
. "$repo/benchmarks/workloads/common.sh"
xelp_scrub_env
xelp_trap_errors
build=$(mktemp -d)
trap 'rm -rf -- "$build"' EXIT

shader=packed
if [[ $# == 2 ]]; then shader=correctness; fi
spirv-as --target-env vulkan1.3 -o "$build/packed.spv" "$workload/$shader.spvasm"
spirv-val --target-env vulkan1.3 "$build/packed.spv"
cc -std=c11 -Wall -Wextra -Werror -o "$build/inspect" "$workload/inspect.c" \
	$(pkg-config --cflags --libs vulkan)

unset VK_ICD_FILENAMES VK_ADD_DRIVER_FILES
if [[ $# == 2 ]]; then
	VK_DRIVER_FILES="$icd" MESA_SHADER_CACHE_DISABLE=true \
		"$build/inspect" "$build/packed.spv" --execute
	exit
fi
VK_DRIVER_FILES="$icd" MESA_SHADER_CACHE_DISABLE=true \
	"$build/inspect" "$build/packed.spv" | tee "$build/compiled.txt"
if ! awk '
	/^=== Executable .*: GEN Assembly ===$/ { assembly = 1; next }
	/^=== / { assembly = 0 }
	assembly && /^[[:space:]]*dp4a[[:space:]]/ { found = 1 }
	END { exit !found }
' "$build/compiled.txt"; then
	printf 'No dp4a instruction found in captured GEN Assembly\n' >&2
	exit 1
fi
