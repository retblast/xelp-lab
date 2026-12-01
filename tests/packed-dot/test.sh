#!/usr/bin/env bash
# Check the packed-dot cases, the assembly gate in time.sh and summarize.py without a GPU.
set -euo pipefail
tests=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo=$(realpath "$tests/../..")
workload=$repo/benchmarks/workloads/packed-dot
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

# A CPU model of wrong saturation in the three AccSat instructions. Each mutant
# must change a checked output for at least one case that inspect.c lists.
python3 -B - "$workload/inspect.c" <<'EOF'
import math
import re
import sys

source = open(sys.argv[1]).read()
table = re.search(r"static const uint32_t cases\[\]\[9\] = \{\n(.*?)\n\t\};", source, re.S)
if not table:
	sys.exit("FAIL: inspect.c has no case table")
names = {"INT32_MAX": 0x7fffffff, "(uint32_t)INT32_MIN": 0x80000000, "UINT32_MAX": 0xffffffff}
rows = []
for group in re.findall(r"\{([^{}]*)\}", re.sub(r"/\*.*?\*/", "", table.group(1), flags=re.S)):
	words = [word.strip() for word in group.split(",")]
	rows.append(tuple(names[word] if word in names else int(word, 0) for word in words))
if not rows or any(len(row) != 3 for row in rows):
	sys.exit("FAIL: each case must list two packed operands and an accumulator")
seed = [(0, 0, 0), (0x01020304, 0x05060708, 23), (0x80808080, 0x80808080, 0x7fffffff),
	(0x80808080, 0xffffffff, 0x80000000), (0x80808080, 0x7f7f7f7f, 0x80000000),
	(0xffffffff, 0xffffffff, 0xffffffff), (0x7f7f7f7f, 0xfffe8180, 0x7fffffff),
	(0x017f80ff, 0xf8027f80, 42)]
if rows[:8] != seed:
	sys.exit("FAIL: the first eight cases seed the timed rows and must not change")
print(f"ok: inspect.c lists {len(rows)} cases and keeps the eight timed seeds first")

INT_MIN, INT_MAX, UINT_MAX = -2**31, 2**31 - 1, 2**32 - 1
OPS = {"SDotAccSat": (True, True), "UDotAccSat": (False, False), "SUDotAccSat": (True, False)}


def products(op, a, b):
	def lanes(word, signed):
		values = [(word >> shift) & 255 for shift in (0, 8, 16, 24)]
		return [value - 256 if signed and value >= 128 else value for value in values]
	return [x * y for x, y in zip(lanes(a, OPS[op][0]), lanes(b, OPS[op][1]))]


def limits(op):
	return (0, UINT_MAX) if op == "UDotAccSat" else (INT_MIN, INT_MAX)


def accumulator(op, acc):
	return acc - 2**32 if op != "UDotAccSat" and acc > INT_MAX else acc


def clamp(value, low, high):
	return max(low, min(high, value))


def reference(op, a, b, acc):
	return clamp(accumulator(op, acc) + sum(products(op, a, b)), *limits(op))


def partial(op, groups, side):
	"""Saturate after each lane group at one or both limits, then at both after the last."""
	def run(a, b, acc):
		low, high = limits(op)
		inner = (low if side != "upper" else -math.inf, high if side != "lower" else math.inf)
		lane = products(op, a, b)
		total = accumulator(op, acc)
		for group in groups:
			total = clamp(total + sum(lane[index] for index in group), *inner)
		return clamp(total, low, high)
	return run


def wraps(op, boundary):
	"""Wrap instead of saturating when the sum lands exactly one past a limit."""
	def run(a, b, acc):
		total = accumulator(op, acc) + sum(products(op, a, b))
		return total if total == boundary else reference(op, a, b, acc)
	return run


def zero_dot(op):
	def run(a, b, acc):
		return 0 if sum(products(op, a, b)) == 0 else reference(op, a, b, acc)
	return run


orders = {"each lane, 0 to 3": ((0,), (1,), (2,), (3,)), "each lane, 3 to 0": ((3,), (2,), (1,), (0,)),
	  "lane pairs 01, 23": ((0, 1), (2, 3)), "lane pairs 23, 01": ((2, 3), (0, 1))}
sides = {"both": "both limits", "upper": "the upper limit", "lower": "the lower limit"}
mutants = {}
# Unsigned lane products are never negative, so per-lane saturation is exact for UDotAccSat.
for op in ("SDotAccSat", "SUDotAccSat"):
	for order, groups in orders.items():
		for side, label in sides.items():
			mutants[f"{op} saturating after {order} at {label}"] = op, partial(op, groups, side)
for op, boundary in (("SDotAccSat", INT_MAX + 1), ("SDotAccSat", INT_MIN - 1),
		     ("SUDotAccSat", INT_MAX + 1), ("SUDotAccSat", INT_MIN - 1), ("UDotAccSat", UINT_MAX + 1)):
	mutants[f"{op} wrapping a sum of {boundary}"] = op, wraps(op, boundary)
for op in OPS:
	mutants[f"{op} returning 0 for a zero dot"] = op, zero_dot(op)

for name, (op, run) in mutants.items():
	failing = [str(index) for index, row in enumerate(rows)
		   if run(*row) & UINT_MAX != reference(op, *row) & UINT_MAX]
	if not failing:
		sys.exit(f"FAIL: no case separates {name}")
	print(f"ok: {name} fails case {', '.join(failing)}")
EOF

# The dp4a gate from time.sh, run on captures in the format inspect prints.
. "$repo/benchmarks/workloads/common.sh"
source <(sed -n '/^require_dp4a_only_in_packed() {$/,/^}$/p' "$workload/time.sh")
declare -F require_dp4a_only_in_packed > /dev/null || fail "time.sh defines no require_dp4a_only_in_packed"

# Write a capture with one NIR line and, if given, a GEN Assembly section.
capture() {
	local file=$1 nir=$2
	shift 2
	{
		printf 'Intel(R) Graphics (ADL GT2), PCI 8086:46a6, Mesa 26.3.1\n'
		printf '\n=== Executable 0: NIR (final) ===\n%s\n' "$nir"
		if (($#)); then
			printf '\n=== Executable 0: GEN Assembly ===\n'
			printf '%s\n' "$@"
		fi
	} > "$file"
}

# Start a capture set from three captures that satisfy the gate.
captures() {
	mkdir -p "$1"
	capture "$1/packed.txt" 'con 32 %10 = sdot_4x8_iadd %8, %9, %0' \
		'dp4a (16) r20:d r12:d r14:d r16:d' 'add (16) r22:d r20:d r18:d'
	capture "$1/scalar.txt" 'con 32 %10 = imul %8, %9' \
		'bfe (16) r20:d r12:d r14:d r16:d' 'mul (16) r22:d r20:d r18:d' 'add (16) r24:d r22:d r20:d'
	capture "$1/control.txt" 'con 32 %10 = iadd %8, %9' 'add (16) r20:d r12:d r14:d'
}

# Require the gate to reject a capture set and name the capture that broke the rule.
expect_gate_failure() {
	if (require_dp4a_only_in_packed "$1") 2> "$work/gate.err"; then
		fail "the gate accepted $3"
	fi
	grep -Fq "The $2 capture" "$work/gate.err" && grep -Fq "$1/$2.txt" "$work/gate.err" ||
		fail "the gate rejected $3 without naming the $2 capture: $(cat "$work/gate.err")"
	printf 'ok: the gate rejects %s: %s\n' "$3" "$(sed "s|$1/||" "$work/gate.err")"
}

captures "$work/good"
(require_dp4a_only_in_packed "$work/good") || fail "the gate rejected dp4a only in the packed GEN Assembly"
printf 'ok: the gate accepts dp4a only in the packed GEN Assembly\n'

captures "$work/no-dp4a"
capture "$work/no-dp4a/packed.txt" 'con 32 %10 = sdot_4x8_iadd %8, %9, %0' 'mul (16) r20:d r12:d r14:d'
expect_gate_failure "$work/no-dp4a" packed "a packed capture without dp4a"

captures "$work/nir-only"
capture "$work/nir-only/packed.txt" 'dp4a (16) r20:d r12:d r14:d r16:d' 'mul (16) r20:d r12:d r14:d'
expect_gate_failure "$work/nir-only" packed "dp4a outside the GEN Assembly section"

captures "$work/after-assembly"
capture "$work/after-assembly/packed.txt" 'con 32 %10 = sdot_4x8_iadd %8, %9, %0' 'mul (16) r20:d r12:d r14:d'
printf '\n=== Executable 1: NIR (final) ===\ndp4a (16) r20:d r12:d r14:d r16:d\n' >> "$work/after-assembly/packed.txt"
expect_gate_failure "$work/after-assembly" packed "dp4a in a section after GEN Assembly"

captures "$work/scalar-dp4a"
capture "$work/scalar-dp4a/scalar.txt" 'con 32 %10 = imul %8, %9' 'dp4a (16) r20:d r12:d r14:d r16:d'
expect_gate_failure "$work/scalar-dp4a" scalar "dp4a in the scalar capture"

captures "$work/control-dp4a"
capture "$work/control-dp4a/control.txt" 'con 32 %10 = iadd %8, %9' '  dp4a (16) r20:d r12:d r14:d r16:d'
expect_gate_failure "$work/control-dp4a" control "dp4a in the control capture"

captures "$work/no-assembly"
capture "$work/no-assembly/control.txt" 'con 32 %10 = iadd %8, %9'
expect_gate_failure "$work/no-assembly" control "a capture without GEN Assembly"

captures "$work/device-only"
printf 'Other GPU, PCI 1234:5678, driver 1.0.0\n' > "$work/device-only/packed.txt"
expect_gate_failure "$work/device-only" packed "a capture with only the device line"

# Hand-computed summary of timing/timestamps.csv. Packed takes 80 + block µs.
# Scalar takes three times packed, except 90 µs in block 12, so packed wins 11
# blocks and the median scalar/packed is 3. Control takes twice packed in odd
# blocks and block 12 and equals packed in the rest, so the median packed/control
# is 0.5 while the ratio of medians would be 86.5/164.
python3 -B "$workload/summarize.py" "$tests/timing" > "$work/summary.csv" ||
	fail "summarize.py rejected the timing fixture"
tr -d '\r' < "$work/summary.csv" | diff -u - <(printf '%s\n' \
	'variant,p50_us,min_us,max_us' \
	'packed,86.500,81.000,92.000' \
	'scalar,256.500,90.000,273.000' \
	'control,164.000,82.000,184.000' \
	'' \
	'blocks,packed_faster_blocks,median_scalar_over_packed,median_packed_over_control' \
	'12,11,3.000,0.500') || fail "summarize.py printed a different summary"
printf 'ok: summarize.py prints the hand-computed medians, ranges and paired ratios\n'

# Edit the fixture with an awk program and require summarize.py to reject it before printing.
expect_summary_failure() {
	mkdir -p "$work/$1"
	awk -F, -v OFS=, "$2" "$tests/timing/timestamps.csv" > "$work/$1/timestamps.csv"
	if python3 -B "$workload/summarize.py" "$work/$1" > "$work/$1/out" 2> "$work/$1/err"; then
		fail "summarize.py accepted $3"
	fi
	[[ ! -s $work/$1/out ]] || fail "summarize.py printed output before rejecting $3"
	printf 'ok: summarize.py rejects %s: %s\n' "$3" "$(tail -n 1 "$work/$1/err")"
}

expect_summary_failure missing '!($1 == 12 && $2 == "packed")' "a block without its packed sample"
expect_summary_failure duplicate '{ print } $1 == 5 && $2 == "scalar"' "a repeated sample"
expect_summary_failure zero '$1 == 7 && $2 == "control" { $8 = 0 } { print }' "a zero interval"
expect_summary_failure workload '$1 == 3 && $2 == "packed" { $5 = 32 } { print }' "a different iteration count"
expect_summary_failure clock '$1 == 9 && $2 == "scalar" { $7 = 83.3333333 } { print }' "a second timestamp clock"
expect_summary_failure extra '{ print } END { print "13,packed,32768,32,64,36,52.0833321,93000" }' "a thirteenth block"
