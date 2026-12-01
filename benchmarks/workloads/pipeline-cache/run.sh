#!/usr/bin/env bash
# Compare empty and serialized application pipeline caches in separate processes.
set -euo pipefail
export LC_ALL=C
if [[ $# -lt 3 || $# -gt 4 || ! -d $1 || ! -d $2 || ! -d $3 || ( $# == 4 && $4 != --reverse && $4 != --probe && $4 != --stress ) ]]; then
	printf 'Usage: %s STOCK_MESA LAB_MESA EXISTING_OUTPUT_DIRECTORY [--reverse|--probe|--stress]\n' "$0" >&2
	exit 2
fi
workload=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
packed=$workload/../packed-dot
repo=$(realpath "$workload/../../..")
. "$repo/benchmarks/workloads/common.sh"
xelp_scrub_env
xelp_trap_errors
stock=$(realpath -- "$1")
lab=$(realpath -- "$2")
out=$(realpath -- "$3")
mode=${4:-}
order_option=()
export XELP_PIPELINE_COUNT=48
if [[ $mode == --stress ]]; then XELP_PIPELINE_COUNT=1536; fi
if [[ $mode == --reverse ]]; then order_option=(--reverse); fi
xelp_require_empty_dir "$out"
build=$(mktemp -d)
trap 'rm -rf -- "$build"' EXIT
export MESA_SHADER_CACHE_DISABLE=true
export VK_LOADER_LAYERS_DISABLE='~implicit~'

# Add a specialization constant to a checked result. Each variant must write a different value.
awk '
	/^OpDecorate %block/ { print "OpDecorate %offset SpecId 0" }
	/^%block =/ { print "%offset = OpSpecConstant %i 0" }
	/^%out3 =/ {
		print "%adjusted = OpIAdd %i %r3 %offset"
		print "%out3 = OpBitcast %u %adjusted"
		next
	}
	{ print }
' "$packed/correctness.spvasm" > "$build/cache.spvasm"
# Each insertion must apply once, or the variants would not differ.
for line in 'OpDecorate %offset SpecId 0' '%offset = OpSpecConstant %i 0' '%adjusted = OpIAdd %i %r3 %offset'; do
	[[ $(grep -cFx -- "$line" "$build/cache.spvasm") == 1 ]] ||
		xelp_die "The generated cache shader needs exactly one line: $line"
done
spirv-as --target-env vulkan1.3 -o "$build/cache.spv" "$build/cache.spvasm"
spirv-val --target-env vulkan1.3 "$build/cache.spv"
cc -O2 -std=c11 -Wall -Wextra -Werror -o "$build/inspect" "$packed/inspect.c" \
	$(pkg-config --cflags --libs vulkan)
{
	uname -sr
	printf 'stock=%s\nlab=%s\n' "$stock" "$lab"
	xelp_record_env
	xelp_source_identity "$repo" "$packed/inspect.c" "$packed/correctness.spvasm" "$build/cache.spv" "$build/inspect"
	xelp_snapshot
} > "$out/setup.txt"

for name in stock lab; do
	driver=${!name}
	"$repo/scripts/verify-mesa" "$driver" vulkan 64 -- \
		"$build/inspect" "$build/cache.spv" --execute > "$out/$name-provenance.log" 2>&1
	grep -Fq 'PCI 8086:46a6' "$out/$name-provenance.log"
done

printf 'block,driver,cache,variant,wall_ns,feedback_valid,app_cache_hit\n' > "$out/pipelines.csv"
printf 'block,driver,cache,initial_bytes,result_bytes\n' > "$out/cache-sizes.csv"
if [[ $mode == --probe ]]; then
	printf 'block,driver,phase,wall_ns,app_cache_hit\n' > "$out/probe.csv"
fi
for block in {1..6}; do
	if ((block % 2)); then order=(stock lab); else order=(lab stock); fi
	for name in "${order[@]}"; do
		driver=${!name}
		run=$out/$block-$name
		mkdir -- "$run"
		stages=(fresh reuse)
		if [[ $mode == --probe ]]; then stages=(fresh probe); fi
		for stage in "${stages[@]}"; do
			log=$run/$stage.log
			timeout 20s "$repo/scripts/with-mesa" "$driver" vulkan 64 -- \
				"$build/inspect" "$build/cache.spv" "--cache-$stage" "$run/pipelines.bin" "${order_option[@]}" > "$log"
			[[ $(grep -c '^PASS:' "$log") == 2 ]]
			if [[ $stage == probe ]]; then
				[[ $(grep -c '^probe,' "$log") == 9 ]]
				sed -n "s/^probe,/$block,$name,/p" "$log" >> "$out/probe.csv"
				continue
			fi
			[[ $(grep -c '^pipeline,' "$log") == "$XELP_PIPELINE_COUNT" ]]
			sed -n "s/^pipeline,/$block,$name,$stage,/p" "$log" >> "$out/pipelines.csv"
			sed -n "s/^cache,/$block,$name,$stage,/p" "$log" >> "$out/cache-sizes.csv"
		done
	done
done
if [[ $mode == --probe || $mode == --stress ]] && command -v strace >/dev/null; then
	for name in stock lab; do
		driver=${!name}
		trace_options=(--cache-probe "$out/1-$name/pipelines.bin")
		if [[ $mode == --stress ]]; then
			trace_options=(--cache-fresh "$out/$name-traced-pipelines.bin")
		fi
		XELP_CACHE_TRACE=1 timeout 30s strace -qq -yy -T -e trace=ioctl,mmap,write \
			-o "$out/$name.strace" "$repo/scripts/with-mesa" "$driver" vulkan 64 -- \
			"$build/inspect" "$build/cache.spv" "${trace_options[@]}" \
			> "$out/$name-traced.log" 2> "$out/$name-phases.log"
	done
fi
if [[ $mode == --stress ]]; then
	for name in stock lab; do
		driver=${!name}
		log=$out/$name-all-variants.log
		XELP_CACHE_VALIDATE_ALL=1 timeout 60s "$repo/scripts/with-mesa" "$driver" vulkan 64 -- \
			"$build/inspect" "$build/cache.spv" --cache-reuse "$out/1-$name/pipelines.bin" > "$log"
		[[ $(grep -c '^PASS:' "$log") == "$XELP_PIPELINE_COUNT" ]]
	done
fi
xelp_snapshot >> "$out/setup.txt"
