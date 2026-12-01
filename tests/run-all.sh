#!/usr/bin/env bash
# Run every test suite under tests/ and report the ones that fail.
set -uo pipefail
tests=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
failed=()
for suite in "$tests"/*/test.sh; do
	name=${suite#"$tests"/}
	printf '== %s\n' "$name"
	if ! bash "$suite"; then
		failed+=("$name")
	fi
done
if ((${#failed[@]})); then
	printf 'FAILED: %s\n' "${failed[@]}" >&2
	exit 1
fi
printf 'All suites passed.\n'
