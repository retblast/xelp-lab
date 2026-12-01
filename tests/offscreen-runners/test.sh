#!/usr/bin/env bash
# Check the offscreen runners without a GPU: the trial plans, the refusals of a used output
# directory and of an A/A driver pair, and the startup checks of scene.c.
set -euo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo=$(realpath "$here/../..")
offscreen=$repo/benchmarks/workloads/offscreen
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export TMPDIR=$tmp LC_ALL=C

ok() { printf 'ok - %s\n' "$*"; }
fail() { printf 'FAIL - %s\n' "$*"; exit 1; }

# Run a command that must fail with exit status 1 and print a message matching an extended regex.
# Usage: expect_refusal DESCRIPTION PATTERN COMMAND...
expect_refusal() {
	local description=$1 pattern=$2 status=0
	shift 2
	"$@" > "$tmp/output" 2>&1 || status=$?
	[[ $status == 1 ]] || fail "$description: exit status $status, expected 1: $(tail -n 1 "$tmp/output")"
	grep -Eq -- "$pattern" "$tmp/output" || fail "$description: expected '$pattern', got: $(tail -n 1 "$tmp/output")"
}

# The properties of one trial plan. The awk program reads run.sh --plan output.
plan_checks='
BEGIN {
	FS = ","
	nv = split(variants, names, " ")
	for (i = 1; i <= nv; i++) known[names[i]] = 1
}
function fail(message) {
	printf "FAIL - plan %s: %s\n", label, message
	failed = 1
	exit 1
}
NR == 1 {
	if ($0 != "block,position,case,arguments,variant") fail("unexpected header " $0)
	next
}
{
	if (NF != 5) fail("line " NR " has " NF " fields")
	b = $1 + 0; p = $2 + 0; c = $3 + 0; v = $5
	if (!(v in known)) fail("line " NR " runs unknown variant " v)
	k = b SUBSEP p
	if (!(k in where)) where[k] = c
	else if (where[k] != c) fail("block " b " position " p " runs cases " where[k] " and " c)
	if ((k SUBSEP v) in seen) fail("block " b " position " p " runs variant " v " twice")
	seen[k, v] = 1
	at[k, ++slots[k]] = v
	if ((c SUBSEP v) in arguments && arguments[c, v] != $4) fail("case " c " variant " v " has two argument lists")
	arguments[c, v] = $4
	if (b > blocks) blocks = b
	if (p >= positions) positions = p + 1
	if (c >= cases) cases = c + 1
}
END {
	if (failed) exit 1
	for (b = 1; b <= blocks; b++)
		for (p = 0; p < positions; p++) {
			k = b SUBSEP p
			if (!(k in where)) fail("block " b " lacks position " p)
			if (slots[k] != nv) fail("block " b " position " p " runs " slots[k] " of " nv " variants")
			in_block[b, where[k]]++
			in_position[where[k], p]++
			order = ""
			for (s = 1; s <= nv; s++) {
				order = order " " at[k, s]
				in_slot[where[k], at[k, s], s]++
			}
			if (!((where[k] SUBSEP order) in orders)) distinct[where[k]]++
			orders[where[k], order]++
		}
	for (b = 1; b <= blocks; b++)
		for (c = 0; c < cases; c++)
			if (in_block[b, c] != 1) fail("block " b " runs case " c " " (in_block[b, c] + 0) " times")
	printf "ok - plan %s: %d blocks each run all %d cases with each of %d variants once\n", label, blocks, cases, nv
	if (rule == "sync") {
		for (c = 0; c < cases; c++)
			if (in_position[c, c] != blocks) fail("size " c " leaves position " c)
		for (c = 0; c < cases; c++)
			for (i = 1; i <= nv; i++)
				for (s = 1; s <= nv; s++)
					if (in_slot[c, names[i], s] != 1)
						fail("size " c " runs scope " names[i] " in slot " s " " (in_slot[c, names[i], s] + 0) " times")
		printf "ok - plan %s: the sizes keep their order and each runs each scope once in each slot\n", label
		exit 0
	}
	if (blocks != cases) fail(blocks " blocks for " cases " cases")
	for (c = 0; c < cases; c++)
		for (p = 0; p < positions; p++)
			if (in_position[c, p] != 1) fail("case " c " runs in position " p " " (in_position[c, p] + 0) " times")
	printf "ok - plan %s: each case runs once in each position\n", label
	if (nv == 2) {
		for (c = 0; c < cases; c++)
			for (i = 1; i <= nv; i++)
				if (in_slot[c, names[i], 1] < 3 || in_slot[c, names[i], 1] > 4)
					fail("case " c " runs variant " names[i] " first in " (in_slot[c, names[i], 1] + 0) " of " blocks " blocks")
		printf "ok - plan %s: each case runs each of the two orders 3 or 4 times\n", label
	}
	if (nv == 3) {
		for (c = 0; c < cases; c++) {
			if (distinct[c] != 6) fail("case " c " runs " (distinct[c] + 0) " of the six orders")
			for (i = 1; i <= nv; i++)
				for (s = 1; s <= nv; s++)
					if (in_slot[c, names[i], s] < 2 || in_slot[c, names[i], s] > 3)
						fail("case " c " runs variant " names[i] " in slot " s " " (in_slot[c, names[i], s] + 0) " times")
		}
		printf "ok - plan %s: each case runs all six orders and each variant 2 or 3 times in each slot\n", label
	}
}'

timed_modes=(default --traffic --traffic-discard --traffic-sweep --traffic-sweep-fixed --sync-probe --traffic-sweep-reuse
	--traffic-sweep-reuse-controlled --traffic-regions --traffic-regions-noccs --traffic-regions-fixed-area --traffic-regions-batched)
validation_modes=(--validate --validate-traffic --validate-sync --validate-traffic-reuse --validate-traffic-reuse-controlled
	--validate-traffic-regions --validate-traffic-regions-fixed-area --validate-traffic-regions-batched)

for mode in "${timed_modes[@]}"; do
	mode_args=()
	if [[ $mode != default ]]; then mode_args=("$mode"); fi
	"$offscreen/run.sh" --plan "${mode_args[@]}" > "$tmp/plan.csv" 2> "$tmp/output" ||
		fail "run.sh --plan $mode: $(tail -n 1 "$tmp/output")"
	variants=1 rule=rotate
	if [[ $mode == --sync-probe ]]; then variants='broad color grouped' rule=sync; fi
	if [[ $mode == --traffic-sweep-reuse ]]; then variants='1 3'; fi
	if [[ $mode == --traffic-sweep-reuse-controlled || $mode == --traffic-regions* ]]; then variants='1 2 3'; fi
	awk -v label="$mode" -v variants="$variants" -v rule="$rule" "$plan_checks" "$tmp/plan.csv"
	# The fixture holds the scene arguments that the earlier runner gave each case and variant.
	name=${mode#--}
	awk -F, -v name="$name" 'NR > 1 { print name "," $3 "," $5 "," $4 }' "$tmp/plan.csv" | sort -u > "$tmp/arguments"
	grep "^$name," "$here/plan-arguments.csv" | sort > "$tmp/expected" || true
	diff "$tmp/expected" "$tmp/arguments" > "$tmp/output" ||
		fail "plan $mode: scene arguments differ from plan-arguments.csv: $(head -n 3 "$tmp/output" | tr '\n' ' ')"
	ok "plan $mode: scene arguments match plan-arguments.csv"
done

status=0
"$offscreen/run.sh" --plan --validate-traffic > "$tmp/output" 2>&1 || status=$?
[[ $status == 2 ]] && grep -Fq 'Usage:' "$tmp/output" || fail "run.sh --plan --validate-traffic: exit status $status"
ok 'run.sh --plan refuses a validation mode'

# A used output directory: each runner must stop before its first write.
prefix=$tmp/prefix used=$tmp/used
mkdir -p "$prefix" "$used"
printf 'earlier result\n' > "$used/earlier.txt"
used_message='Use a new, empty output directory.'
check_unchanged() {
	[[ $(ls -A "$used") == earlier.txt ]] || fail "$1 wrote to the used output directory: $(ls -A "$used" | tr '\n' ' ')"
}
for mode in "${timed_modes[@]}" "${validation_modes[@]}"; do
	mode_args=()
	if [[ $mode != default ]]; then mode_args=("$mode"); fi
	expect_refusal "run.sh $mode with a used directory" "$used_message" "$offscreen/run.sh" "$prefix" "$used" "${mode_args[@]}"
	check_unchanged "run.sh $mode"
done
ok "run.sh refuses a used output directory in all $((${#timed_modes[@]} + ${#validation_modes[@]})) modes"
expect_refusal 'submit.sh with a used directory' "$used_message" "$offscreen/submit.sh" "$prefix" "$used"
check_unchanged submit.sh
ok 'submit.sh refuses a used output directory'
expect_refusal 'imc.sh with a used directory' "$used_message" "$offscreen/imc.sh" "$prefix" "$used"
expect_refusal 'imc.sh --check with a used directory' "$used_message" "$offscreen/imc.sh" "$prefix" "$used" --check
check_unchanged imc.sh
ok 'imc.sh refuses a used output directory, with and without --check'
expect_refusal 'graphics-cache.sh with a used directory' "$used_message" \
	"$offscreen/graphics-cache.sh" "$prefix" "$prefix" "$used"
check_unchanged graphics-cache.sh
ok 'graphics-cache.sh refuses a used output directory'

# Driver pairs for graphics-cache.sh. Each prefix holds an Intel ICD manifest.
mkdir -p "$tmp/lib"
printf 'driver a\n' > "$tmp/lib/libvulkan_a.so"
printf 'driver a\n' > "$tmp/lib/libvulkan_a-copy.so"
printf 'driver b\n' > "$tmp/lib/libvulkan_b.so"
manifest() { # PREFIX LIBRARY_PATH
	mkdir -p "$1/share/vulkan/icd.d"
	printf '{"file_format_version":"1.0.1","ICD":{"library_path":"%s","api_version":"1.3.0"}}\n' "$2" \
		> "$1/share/vulkan/icd.d/intel_icd.x86_64.json"
}
manifest "$tmp/a" "$tmp/lib/libvulkan_a.so"
ln -s a "$tmp/a-link"
manifest "$tmp/a-relative" ../../../../lib/libvulkan_a.so
manifest "$tmp/a-bare" libvulkan_a.so
manifest "$tmp/a-copy" "$tmp/lib/libvulkan_a-copy.so"
manifest "$tmp/b" "$tmp/lib/libvulkan_b.so"
same_message='Control and candidate use the same driver library'
for candidate in a-link a-relative a-copy a-bare; do
	out=$tmp/out-$candidate message=$same_message
	if [[ $candidate == a-bare ]]; then message='Cannot resolve library_path libvulkan_a.so'; fi
	mkdir "$out"
	expect_refusal "graphics-cache.sh a $candidate" "$message" "$offscreen/graphics-cache.sh" "$tmp/a" "$tmp/$candidate" "$out"
	[[ -z $(ls -A "$out") ]] || fail "graphics-cache.sh a $candidate wrote to its output directory"
	ok "graphics-cache.sh refuses control a with candidate $candidate"
done
# A distinct pair passes the check and reaches the build, which a stub stops.
mkdir -p "$tmp/stub" "$tmp/out-b"
printf '#!/bin/sh\necho "stub build reached" >&2\nexit 1\n' > "$tmp/stub/glslangValidator"
chmod +x "$tmp/stub/glslangValidator"
status=0
PATH=$tmp/stub:$PATH "$offscreen/graphics-cache.sh" "$tmp/a" "$tmp/b" "$tmp/out-b" > "$tmp/output" 2>&1 || status=$?
[[ $status != 0 ]] && grep -Fq 'stub build reached' "$tmp/output" && ! grep -Fq "$same_message" "$tmp/output" ||
	fail "graphics-cache.sh a b did not reach the build: $(tail -n 1 "$tmp/output")"
ok 'graphics-cache.sh accepts two different driver libraries'

# scene.c startup checks. No Vulkan driver is reachable, so a case that passes them stops at its
# first Vulkan call: the loader refuses the instance or reports no device.
vulkan_stage='vkCreateInstance|Select exactly one'
build_scene() { # OUTPUT SOURCE [CC_FLAGS...]
	cc -O2 -std=c11 -Wall -Wextra -Werror "${@:3}" -o "$1" "$2" $(pkg-config --cflags --libs vulkan)
}
run_scene() {
	env -i PATH="$PATH" VK_DRIVER_FILES="$tmp/no-driver.json" VK_LOADER_LAYERS_DISABLE='~all~' "$@"
}
build_scene "$tmp/scene" "$offscreen/scene.c" || fail 'scene.c does not build'
ok 'scene.c builds'
expect_refusal 'scene with valid arguments' "$vulkan_stage" run_scene "$tmp/scene" vert frag 0320 180 32
ok 'scene accepts valid arguments, including leading zeros, and stops at its first Vulkan call without a driver'
for width in ' 320' '+320' '-18446744073709551296' '320x' '' '0x10' '1921' '99999999999999999999'; do
	expect_refusal "scene width '$width'" 'Invalid bounded scene argument' run_scene "$tmp/scene" vert frag "$width" 180 32
done
expect_refusal 'scene height 1081' 'Invalid bounded scene argument' run_scene "$tmp/scene" vert frag 320 1081 32
expect_refusal 'scene iterations 129' 'Invalid bounded scene argument' run_scene "$tmp/scene" vert frag 320 180 129
ok 'scene refuses space, sign, wrap-around, other characters, overflow and out-of-range values'
expect_refusal 'scene without a mode word' 'Usage:' run_scene "$tmp/scene" vert frag 320 180 0 4 256 --discard --bogus
expect_refusal 'scene with seven arguments' 'Usage:' run_scene "$tmp/scene" vert frag 320 180 0 4
ok 'scene refuses an unknown option and a wrong argument count'

build_scene "$tmp/scene-salted" "$offscreen/scene.c" -DXELP_SALT_DRAWS || fail 'the salted scene.c does not build'
expect_refusal 'salted scene --submit-probe' 'The salted build does not support --submit-probe' \
	run_scene "$tmp/scene-salted" vert frag 320 180 0 1 256 --discard --submit-probe
build_scene "$tmp/scene-hazard" "$offscreen/scene.c" -DXELP_SEED_HAZARD || fail 'the seeded-hazard scene.c does not build'
ok 'the salted and seeded-hazard builds compile, and the salted build refuses --submit-probe'

# Couplings: change one constant in a copy and check that the build or the startup refuses it.
mutate() { # OUTPUT FROM TO
	sed "s/$2/$3/" "$offscreen/scene.c" > "$1"
	grep -Fq -- "$3" "$1" || fail "the mutation $2 -> $3 did not apply"
}
coupling_message='Warm-up draws must end at a draw group and target cycle boundary'
mutate "$tmp/group.c" '? 12 : 96;' '? 14 : 96;'
build_scene "$tmp/group" "$tmp/group.c"
expect_refusal 'warm-up 14 with groups of 4' "$coupling_message" run_scene "$tmp/group" vert frag 320 180 0 4 256 --discard --sync-color
expect_refusal 'warm-up 14 without groups' "$vulkan_stage" run_scene "$tmp/group" vert frag 320 180 0 4 256 --discard --imc
ok 'scene refuses a warm-up count that splits a draw group, before any Vulkan call'
mutate "$tmp/cycle.c" '? 12 : 96;' '? 12 : 92;'
build_scene "$tmp/cycle" "$tmp/cycle.c"
expect_refusal 'warm-up 92 with batched regions' "$coupling_message" \
	run_scene XELP_FIXED_RENDER_AREA=1 XELP_BATCH_REGIONS=1 "$tmp/cycle" vert frag 320 180 0 4 256 --discard --split-regions
expect_refusal 'warm-up 92 with alternating regions' "$vulkan_stage" \
	run_scene "$tmp/cycle" vert frag 320 180 0 4 256 --discard --split-regions
ok 'scene refuses a warm-up count that splits the eight-draw batched region cycle, before any Vulkan call'
mutate "$tmp/pitch.c" 'region_pitch = 1088' 'region_pitch = 1000'
if build_scene "$tmp/pitch" "$tmp/pitch.c" > "$tmp/output" 2>&1; then fail 'scene.c builds with a region pitch below the maximum height'; fi
grep -Fq 'Each region must hold the tallest image' "$tmp/output" || fail "unexpected build error: $(head -n 1 "$tmp/output")"
ok 'scene.c does not build with a region pitch below the maximum height'
