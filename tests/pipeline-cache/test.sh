#!/usr/bin/env bash
# Check pipeline-cache/summarize.py on generated trials without a GPU.
set -euo pipefail
tests=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
summarize=$(realpath "$tests/../../benchmarks/workloads/pipeline-cache/summarize.py")
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

# Write six trials per driver in the order run.sh writes them. A fresh batch
# takes 1200 then 47 × 400 µs (stock) or 1500 then 47 × 500 µs (lab), so its
# total is 20 or 25 ms. A reuse batch takes 2 µs (stock) or 3 µs (lab) per call
# after a first call that brings its total to the listed value for the block.
trials() {
	mkdir -p "$1"
	awk -v out="$1" -v caches="$2" 'BEGIN {
		split(caches, stage, " ")
		split("250 500 100 400 160 200", stock_reuse, " ")
		split("500 1250 200 1000 250 625", lab_reuse, " ")
		pipelines = out "/pipelines.csv"
		sizes = out "/cache-sizes.csv"
		print "block,driver,cache,variant,wall_ns,feedback_valid,app_cache_hit" > pipelines
		print "block,driver,cache,initial_bytes,result_bytes" > sizes
		for (block = 1; block <= 6; block++) {
			split(block % 2 ? "stock lab" : "lab stock", order, " ")
			for (d = 1; d <= 2; d++) {
				driver = order[d]
				for (s = 1; s in stage; s++) {
					cache = stage[s]
					for (variant = 0; variant < 48; variant++) {
						if (cache == "fresh")
							us = driver == "stock" ? (variant ? 400 : 1200) : (variant ? 500 : 1500)
						else if (driver == "stock")
							us = variant ? 2 : stock_reuse[block] - 47 * 2
						else
							us = variant ? 3 : lab_reuse[block] - 47 * 3
						printf "%d,%s,%s,%d,%d,1,%d\n", block, driver, cache, variant, us * 1000,
							(cache == "reuse") > pipelines
					}
					printf "%d,%s,%s,%d,101780\n", block, driver, cache,
						(cache == "reuse" ? 101780 : 0) > sizes
				}
			}
		}
	}'
}

# Write six import probes per driver. Lab takes the listed share of the stock
# time in each block, except 15% for first1 and 100% for first2.
probes() {
	awk 'BEGIN {
		split("read import1 first1 same1 distinct1 import2 first2 same2 distinct2", phase, " ")
		split("25 50 10 75 20 40", share, " ")
		print "block,driver,phase,wall_ns,app_cache_hit"
		for (block = 1; block <= 6; block++) {
			split(block % 2 ? "stock lab" : "lab stock", order, " ")
			for (d = 1; d <= 2; d++) {
				for (k = 1; k <= 9; k++) {
					percent = phase[k] == "first1" ? 15 : phase[k] == "first2" ? 100 : share[block]
					ns = 100000 * k * (order[d] == "stock" ? 100 : percent) / 100
					printf "%d,%s,%s,%d,%s\n", block, order[d], phase[k], ns,
						(phase[k] ~ /^(read|import[12])$/ ? "" : 1)
				}
			}
		}
	}' > "$1/probe.csv"
}

# Require summarize.py to reject a trial directory without printing anything.
expect_failure() {
	local label=$1
	shift
	if python3 -B "$summarize" "$@" > "$work/out" 2> "$work/err"; then
		fail "summarize.py accepted $label"
	fi
	[[ ! -s $work/out ]] || fail "summarize.py printed output before rejecting $label"
	printf 'ok: summarize.py rejects %s: %s\n' "$label" "$(tail -n 1 "$work/err")"
}

# Copy the good trials with an awk edit to pipelines.csv.
edited() {
	mkdir -p "$work/$1"
	cp -- "$work/good/cache-sizes.csv" "$work/$1/"
	awk -F, -v OFS=, "$2" "$work/good/pipelines.csv" > "$work/$1/pipelines.csv"
}

trials "$work/good" "fresh reuse"
python3 -B "$summarize" "$work/good" | tr -d '\r' > "$work/rows.csv" ||
	fail "summarize.py rejected complete fresh and reuse trials"
[[ $(head -n 1 "$work/rows.csv") == block,driver,cache,valid,hits,first_us,p50_us,p99_us,total_ms,input_bytes,output_bytes ]] ||
	fail "summarize.py printed a different header"
[[ $(wc -l < "$work/rows.csv") == 25 ]] || fail "summarize.py printed other than 24 trials"
for row in 1,stock,fresh,48,0,1200.000,400.000,1200.000,20.0000,0,101780 \
	3,stock,reuse,48,48,6.000,2.000,6.000,0.1000,101780,101780 \
	2,lab,reuse,48,48,1109.000,3.000,1109.000,1.2500,101780,101780; do
	grep -Fxq -- "$row" "$work/rows.csv" || fail "summarize.py did not print $row"
done
printf 'ok: summarize.py accepts complete trials and prints one row per trial\n'

# Medians over six trials. Stock reuse totals sort to 100 160 200 250 400 500 µs
# and its paired fresh/reuse ratios to 40 50 80 100 125 200, so the medians are
# 0.225 ms and 90, while the ratio of median totals would be 88.9. Lab reuse
# totals sort to 200 250 500 625 1000 1250 µs and its ratios to 20 25 40 50 100
# 125. Reuse p99 is the first call: 6 66 106 156 306 406 µs for stock and 59
# 109 359 484 859 1109 µs for lab.
python3 -B "$summarize" --summary "$work/good" > "$work/summary.csv" ||
	fail "summarize.py --summary rejected complete trials"
tr -d '\r' < "$work/summary.csv" | diff -u - <(printf '%s\n' \
	'driver,cache,calls,hits,p50_us,p99_us,total_ms' \
	'stock,fresh,288,0,400.000,1200.000,20.0000' \
	'stock,reuse,288,288,2.000,131.000,0.2250' \
	'lab,fresh,288,0,500.000,1500.000,25.0000' \
	'lab,reuse,288,288,3.000,421.500,0.5625' \
	'' \
	'driver,fresh_over_reuse' \
	'stock,90.000' \
	'lab,45.000') || fail "summarize.py --summary printed different numbers"
printf 'ok: summarize.py --summary prints the hand-computed medians and paired ratios\n'

edited reuse-no-hits '$1 == 4 && $2 == "lab" && $3 == "reuse" { $7 = 0 } { print }'
expect_failure "a reuse batch without hits" "$work/reuse-no-hits"
edited reuse-miss '$1 == 2 && $2 == "stock" && $3 == "reuse" && $4 == 17 { $7 = 0 } { print }'
expect_failure "one reuse call without a hit" "$work/reuse-miss"
edited invalid 'NR > 1 { $6 = 0; $7 = 0 } { print }'
expect_failure "invalid feedback on every call" "$work/invalid"
edited invalid-one '$1 == 5 && $2 == "lab" && $3 == "fresh" && $4 == 0 { $6 = 0 } { print }'
expect_failure "one call with invalid feedback" "$work/invalid-one"
edited fresh-hit '$1 == 6 && $2 == "stock" && $3 == "fresh" && $4 == 47 { $7 = 1 } { print }'
expect_failure "a fresh hit in the last trial" "$work/fresh-hit"
expect_failure "a fresh hit with --summary" --summary "$work/fresh-hit"

trials "$work/probe" fresh
probes "$work/probe"
python3 -B "$summarize" "$work/probe" | tr -d '\r' > "$work/probe-rows.csv" ||
	fail "summarize.py rejected complete import probes"
[[ $(head -n 1 "$work/probe-rows.csv") == driver,phase,p50_us,min_us,max_us && $(wc -l < "$work/probe-rows.csv") == 19 ]] ||
	fail "summarize.py printed a different probe table"
printf 'ok: summarize.py accepts complete import probes and prints one row per driver and phase\n'

# Paired reductions 1 - lab/stock are 75 50 90 25 80 60% by block, so the median is 67.5%.
python3 -B "$summarize" --summary "$work/probe" > "$work/probe-summary.csv" ||
	fail "summarize.py --summary rejected complete import probes"
tr -d '\r' < "$work/probe-summary.csv" | diff -u - <(printf '%s\n' \
	'phase,reduction_pct' 'read,67.500' 'import1,67.500' 'first1,85.000' 'same1,67.500' \
	'distinct1,67.500' 'import2,67.500' 'first2,0.000' 'same2,67.500' 'distinct2,67.500') ||
	fail "summarize.py --summary printed different probe reductions"
printf 'ok: summarize.py --summary prints the hand-computed paired probe reductions\n'

mkdir -p "$work/probe-fresh-hit"
cp -- "$work/probe/probe.csv" "$work/probe/cache-sizes.csv" "$work/probe-fresh-hit/"
awk -F, -v OFS=, '$1 == 3 && $2 == "lab" && $4 == 5 { $7 = 1 } { print }' \
	"$work/probe/pipelines.csv" > "$work/probe-fresh-hit/pipelines.csv"
expect_failure "a fresh hit before an import probe" "$work/probe-fresh-hit"
