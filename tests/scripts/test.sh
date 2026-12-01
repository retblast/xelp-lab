#!/usr/bin/env bash
# Check the scripts under scripts/ and fetch-prm.sh with fake driver prefixes and stub tools.
# Needs bash, coreutils, awk, jq, a C compiler and the libdrm headers. Uses no GPU or network.
set -euo pipefail
export LC_ALL=C
tests=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd -- "$tests/../.." && pwd)
scripts=$repo/scripts
stubs=$tests/stubs
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
work=$(cd -- "$work" && pwd -P)
export TMPDIR=$work/tmp
mkdir -- "$TMPDIR" "$work/bin" "$work/home"
out=$work/out
err=$work/err

# Run a command and keep its exit status, standard output and standard error.
run() {
	status=0
	"$@" > "$out" 2> "$err" || status=$?
}
# Print one line per check. Stop at the first failure and show the last run's output.
check() {
	local name=$1
	shift
	if "$@"; then
		printf 'ok: %s\n' "$name"
		return
	fi
	printf 'FAIL: %s (last status %s)\n' "$name" "${status-}" >&2
	sed 's/^/  stdout: /' -- "$out" | tail -n 20 >&2
	sed 's/^/  stderr: /' -- "$err" | tail -n 20 >&2
	exit 1
}
exited() { [[ $status == "$1" ]]; }
has() { grep -Fq -- "$2" "$1"; }
lacks() { ! grep -Fq -- "$2" "$1"; }
line() { grep -Fxq -- "$2" "$1"; }
matches() { grep -Eq -- "$2" "$1"; }
nomatch() { ! grep -Eq -- "$2" "$1"; }
count() { [[ $(grep -Fc -- "$2" "$1") == "$3" ]]; }
# Name the [section] that holds the first line containing the text.
in_section() {
	[[ $(awk -v text="$3" '/^\[.*\]$/ { section = $0 } index($0, text) { print section; exit }' "$1") == "$2" ]]
}

run cc -std=c11 -Wall -Wextra -Werror -shared -fPIC -o "$work/bin/driver.so" "$tests/fixtures/driver.c"
check 'build the stand-in driver library' exited 0
run cc -std=c11 -Wall -Wextra -Werror -o "$work/bin/load" "$tests/fixtures/load.c" -ldl
check 'build the loader workload' exited 0
run cc -std=c11 -Wall -Wextra -Werror -static -nostdlib -fno-stack-protector \
	-o "$work/bin/nolinker" "$tests/fixtures/nolinker.c"
check 'build the workload without the dynamic linker' exited 0
load=$work/bin/load

# A store path and a buildEnv prefix that links each file to it, like /run/opengl-driver.
store=$work/store
mkdir -p -- "$store/lib" "$store/share/vulkan/icd.d"
for library in libvulkan_intel.so libGLX_mesa.so.0 libgallium-test.so; do
	cp -- "$work/bin/driver.so" "$store/lib/$library"
done
printf '{"file_format_version": "1.0.1", "ICD": {"library_path": "%s", "api_version": "1.4.0"}}\n' \
	"$store/lib/libvulkan_intel.so" > "$store/share/vulkan/icd.d/intel_icd.x86_64.json"
cp -- "$store/share/vulkan/icd.d/intel_icd.x86_64.json" "$store/share/vulkan/icd.d/intel_icd.i686.json"
prefix=$work/prefix
mkdir -p -- "$prefix/lib/dri" "$prefix/share/vulkan/icd.d"
for file in "$store"/lib/*; do ln -s -- "$file" "$prefix/lib/"; done
for file in "$store"/share/vulkan/icd.d/*; do ln -s -- "$file" "$prefix/share/vulkan/icd.d/"; done
icd=$prefix/share/vulkan/icd.d/intel_icd.x86_64.json
outside=$work/outside
mkdir -- "$outside"
cp -- "$work/bin/driver.so" "$outside/libvulkan_other.so"
cp -- "$work/bin/driver.so" "$outside/libhelper.so"
manifest() {
	mkdir -p -- "$1/share/vulkan/icd.d"
	printf '%s\n' "$2" > "$1/share/vulkan/icd.d/intel_icd.x86_64.json"
}
manifest "$work/relative" '{"ICD": {"library_path": "../../../lib/libvulkan_intel.so"}}'
mkdir -- "$work/relative/lib"
cp -- "$work/bin/driver.so" "$work/relative/lib/libvulkan_intel.so"
manifest "$work/bare" '{"ICD": {"library_path": "libvulkan_intel.so"}}'
manifest "$work/nokey" '{"ICD": {"api_version": "1.4.0"}}'
mkdir -p -- "$work/dri-only/lib/dri"
cp -- "$work/bin/driver.so" "$work/dri-only/lib/dri/iris_dri.so"

# Print only driver selection, so a failure does not show the rest of the environment.
selection=(bash -c 'env | grep -E "^(VK_|LIBGL_|__GLX_|__EGL_|MESA_LOADER_|GALLIUM_|LD_LIBRARY_PATH=)" || true')
run env VK_DRIVER_FILES=/inherited.json VK_ICD_FILENAMES=/inherited.json VK_ADD_DRIVER_FILES=/extra.json \
	"$scripts/with-mesa" "$prefix" vulkan 64 -- "${selection[@]}"
check 'with-mesa vulkan exports VK_DRIVER_FILES' line "$out" "VK_DRIVER_FILES=$icd"
check 'with-mesa vulkan exports VK_ICD_FILENAMES for loaders before 1.3.207' line "$out" "VK_ICD_FILENAMES=$icd"
check 'with-mesa vulkan clears VK_ADD_DRIVER_FILES' lacks "$out" 'VK_ADD_DRIVER_FILES='
run "$scripts/with-mesa" "$prefix" vulkan 32 -- "${selection[@]}"
check 'with-mesa vulkan 32 selects the i686 manifest' \
	line "$out" "VK_DRIVER_FILES=$prefix/share/vulkan/icd.d/intel_icd.i686.json"
run env __GLX_FORCE_VENDOR_LIBRARY_0=nvidia __GLX_FORCE_VENDOR_LIBRARY_1=nvidia LIBGL_ALWAYS_SOFTWARE=1 \
	LIBGL_ALWAYS_INDIRECT=1 GALLIUM_DRIVER=llvmpipe LD_LIBRARY_PATH=/inherited \
	"$scripts/with-mesa" "$prefix" glx 64 -- "${selection[@]}"
check 'with-mesa glx selects the Mesa GLX vendor' line "$out" '__GLX_VENDOR_LIBRARY_NAME=mesa'
check 'with-mesa glx selects Iris' line "$out" 'MESA_LOADER_DRIVER_OVERRIDE=iris'
check 'with-mesa glx exports LIBGL_DRIVERS_PATH for Mesa before 24.2' line "$out" "LIBGL_DRIVERS_PATH=$prefix/lib/dri"
check 'with-mesa glx prepends the prefix to LD_LIBRARY_PATH' line "$out" "LD_LIBRARY_PATH=$prefix/lib:/inherited"
check 'with-mesa glx clears __GLX_FORCE_VENDOR_LIBRARY_<n>' lacks "$out" '__GLX_FORCE_VENDOR_LIBRARY_'
check 'with-mesa glx clears software and indirect rendering' \
	nomatch "$out" '^(LIBGL_ALWAYS_SOFTWARE|LIBGL_ALWAYS_INDIRECT|GALLIUM_DRIVER)='
run "$scripts/with-mesa" "$work/dri-only" glx 64 -- true
check 'with-mesa glx refuses a prefix without libGLX_mesa.so.0' exited 2
check 'with-mesa glx names the missing GLX library' \
	line "$err" "Missing Mesa GLX library: $work/dri-only/lib/libGLX_mesa.so.0"
run "$scripts/with-mesa" "$prefix" vulkan 64 -- bash -c 'exit 7'
check 'with-mesa keeps the workload exit status' exited 7

run "$scripts/verify-mesa" "$prefix" vulkan 64 -- \
	"$load" "$store/lib/libvulkan_intel.so" "$store/lib/libgallium-test.so"
check 'verify-mesa verifies an absolute library_path in a buildEnv prefix' exited 0
check 'verify-mesa prints the verified library' \
	matches "$err" '^Verified driver initialization \(PID [0-9]+\): .*/store/lib/libvulkan_intel\.so$'
check 'verify-mesa does not warn about libraries the prefix links' lacks "$err" 'Warning'
run "$scripts/verify-mesa" "$work/relative" vulkan 64 -- "$load" "$work/relative/lib/libvulkan_intel.so"
check 'verify-mesa resolves a relative library_path from the manifest directory' exited 0
run "$scripts/verify-mesa" "$prefix" glx 64 -- "$load" "$prefix/lib/libGLX_mesa.so.0" "$prefix/lib/libgallium-test.so"
check 'verify-mesa verifies the Mesa GLX vendor library' exited 0
check 'verify-mesa glx does not warn about the prefix Gallium library' lacks "$err" 'Warning'
run "$scripts/verify-mesa" "$prefix" vulkan 64 -- "$load"
check 'verify-mesa fails when the workload never loads the driver' exited 1
check 'verify-mesa reports the missing initialization' \
	line "$err" "Driver initialization missing: $store/lib/libvulkan_intel.so"
run "$scripts/verify-mesa" "$prefix" vulkan 64 -- bash -c 'exit 3'
check 'verify-mesa returns the exit status of a failed workload' exited 3
run "$scripts/verify-mesa" "$work/bare" vulkan 64 -- touch "$work/bare-ran"
check 'verify-mesa refuses a bare library_path' exited 1
check 'verify-mesa explains why a bare name cannot be verified' \
	has "$err" 'The loader resolves a bare name through the dynamic linker search path, not the prefix.'
check 'verify-mesa does not run the workload for a bare name' test ! -e "$work/bare-ran"
run "$scripts/verify-mesa" "$work/nokey" vulkan 64 -- true
check 'verify-mesa fails for a manifest without library_path' exited 1
check 'verify-mesa names the missing key' \
	line "$err" "Missing ICD.library_path in $work/nokey/share/vulkan/icd.d/intel_icd.x86_64.json"
run "$scripts/verify-mesa" "$prefix" vulkan 64 -- "$work/bin/nolinker"
check 'verify-mesa fails when no linker trace was produced' exited 1
check 'verify-mesa says that no linker trace was produced' has "$err" 'No dynamic linker trace was produced.'
check 'verify-mesa does not call a missing trace a missing driver' lacks "$err" 'Driver initialization missing'
run "$scripts/verify-mesa" "$prefix" vulkan 64 -- \
	"$load" "$store/lib/libvulkan_intel.so" "$outside/libvulkan_other.so" "$outside/libhelper.so"
check 'verify-mesa still passes when another driver also initialized' exited 0
check 'verify-mesa warns about a driver initialized outside the prefix' \
	matches "$err" "^Warning: driver initialized outside .* \(PID [0-9]+\): .*/outside/libvulkan_other\.so\$"
check 'verify-mesa ignores libraries that are not drivers' lacks "$err" 'libhelper.so'
run "$scripts/verify-mesa" "$prefix" vulkan 64 -- "$load" "$outside/libvulkan_other.so"
check 'verify-mesa warns about the outside driver when the selected one is missing' \
	has "$err" "): $outside/libvulkan_other.so"
check 'verify-mesa still reports the missing driver' exited 1
run "$scripts/verify-mesa" "$prefix" vulkan 16 -- true
check 'verify-mesa names a bad ELF width' line "$err" 'Expected ELF width 64 or 32.'
run "$scripts/verify-mesa" "$prefix" egl 64 -- true
check 'verify-mesa names a bad API' line "$err" 'Expected API vulkan or glx.'

mkdir -- "$work/smoke"
run env PATH="$stubs:$PATH" "$scripts/smoke-mesa" "$prefix" "$work/smoke"
check 'smoke-mesa names a failed driver verification and its log' \
	line "$err" "FAIL: expected verify-mesa to pass for ANV. Read $work/smoke/anv.log"
run env PATH="$stubs:$PATH" STUB_LOAD="$load" "$scripts/smoke-mesa" "$prefix" "$work/smoke"
check 'smoke-mesa names a missing GLX initialization and its log' \
	line "$err" "FAIL: expected GLX to initialize libGLX_mesa from $prefix. Read $work/smoke/iris.log"

# The pkg-config stub hides libdrm, so inventory skips the i915 topology query on a lab GPU.
inventory() {
	env -i PATH="$stubs:$PATH" HOME="$work/home" TMPDIR="$TMPDIR" STUB_LOG="$work/stub.log" "$@" \
		"$scripts/inventory"
}
run inventory
check 'inventory runs with stub probes' exited 0
graphics=$work/graphics
sed -n '/^\[graphics\]$/,/^\[tools\]$/p' "$out" > "$graphics"
check 'inventory reports no inherited driver selection' line "$graphics" 'Driver selection unset for probes: none'
check 'inventory keeps the GL vendor' line "$graphics" 'OpenGL vendor string: Intel'
check 'inventory keeps the GL renderer' line "$graphics" 'OpenGL renderer string: Mesa Intel(R) Graphics (ADL GT2)'
check 'inventory keeps the core profile version' \
	line "$graphics" 'OpenGL core profile version string: 4.6 (Core Profile) Mesa 26.3.1'
check 'inventory keeps the compatibility profile version' \
	line "$graphics" 'OpenGL version string: 4.6 (Compatibility Profile) Mesa 26.3.1'
check 'inventory keeps the ES profile version' \
	line "$graphics" 'OpenGL ES profile version string: OpenGL ES 3.2 Mesa 26.3.1'
check 'inventory keeps the Mesa Device line' line "$graphics" '    Device: Mesa Intel(R) Graphics (ADL GT2) (0x46a6)'
check 'inventory keeps the Mesa Accelerated line' line "$graphics" '    Accelerated: yes'
check 'inventory keeps the GL extension lists' count "$graphics" '    GL_ARB_ES2_compatibility' 2
check 'inventory drops other GL details' nomatch "$graphics" '(context flags|profile mask|Video memory)'
check 'inventory keeps the Vulkan device name' \
	matches "$graphics" '^[[:space:]]*deviceName[[:space:]]*= Intel\(R\) Graphics \(ADL GT2\)$'
check 'inventory drops monitor names from vulkaninfo' nomatch "$graphics" '(displayName|currentDisplay|Example Monitor)'
check 'inventory drops Vulkan UUIDs' lacks "$graphics" 'UUID'
check 'inventory prints xrandr under [drm]' in_section "$out" '[drm]' 'eDP-1 connected'
check 'inventory prints the NixOS version' line "$out" '26.11pre1125864.2786a2a72088 (Codename)'
check 'inventory prints the nixpkgs revision' line "$out" '2786a2a72088ecf32aea5b3ec52099e6a7cff78f'
check 'inventory omits the configuration revision' lacks "$out" 'private-configuration-revision'
: > "$work/stub.log"
run inventory VK_DRIVER_FILES=/selected/intel_icd.x86_64.json VK_ICD_FILENAMES=/old/intel_icd.x86_64.json \
	LIBGL_ALWAYS_SOFTWARE=1 __GLX_VENDOR_LIBRARY_NAME=nvidia __EGL_VENDOR_LIBRARY_FILENAMES=/egl.json DRI_PRIME=1
check 'inventory runs with inherited driver selection' exited 0
first=$(sed -n '/^\[graphics\]$/{n;p;}' "$out")
check 'inventory names inherited driver selection at the top of [graphics]' \
	[ "$first" == 'Driver selection unset for probes: VK_DRIVER_FILES=/selected/intel_icd.x86_64.json' ]
for variable in VK_ICD_FILENAMES=/old/intel_icd.x86_64.json LIBGL_ALWAYS_SOFTWARE=1 __GLX_VENDOR_LIBRARY_NAME=nvidia \
	__EGL_VENDOR_LIBRARY_FILENAMES=/egl.json DRI_PRIME=1; do
	check "inventory names inherited ${variable%%=*}" line "$out" "Driver selection unset for probes: $variable"
done
check 'inventory ran vulkaninfo' has "$work/stub.log" 'vulkaninfo ran'
check 'inventory runs vulkaninfo without inherited driver selection' lacks "$work/stub.log" 'vulkaninfo env'
check 'inventory ran glxinfo' has "$work/stub.log" 'glxinfo ran'
check 'inventory runs glxinfo without inherited driver selection' lacks "$work/stub.log" 'glxinfo env'

# Test read_fields from inventory on fixture files.
eval "$(sed -n '/^read_fields() {$/,/^}$/p' "$scripts/inventory")"
check 'inventory defines read_fields' [ -n "$(declare -F read_fields)" ]
fields=$work/fields
mkdir -- "$fields"
: > "$fields/empty"
printf 'first\nsecond\n' > "$fields/multi"
printf 'value\n' > "$fields/single"
printf 'secret\n' > "$fields/unreadable"
chmod 000 -- "$fields/unreadable"
read_fields "$fields"/{empty,multi,single,absent} > "$out"
printf '%s: \n%s: first\n\tsecond\n%s: value\n' "$fields/empty" "$fields/multi" "$fields/single" > "$work/expected"
check 'read_fields ends every value with a newline and indents continuation lines' cmp -s "$out" "$work/expected"
if ((EUID == 0)); then
	printf 'skip: read_fields marks an unreadable file (root reads every file)\n'
else
	read_fields "$fields/unreadable" > "$out"
	check 'read_fields marks an unreadable file' line "$out" "$fields/unreadable: unreadable"
fi

run pkg-config --cflags libdrm
check 'pkg-config finds the libdrm headers' exited 0
read -r -a drm_flags < "$out"
run cc -std=c11 -Wall -Wextra -Werror "${drm_flags[@]}" -o "$work/bin/i915-topology" "$scripts/i915-topology.c"
check 'i915-topology.c compiles with -std=c11 -Wall -Wextra -Werror' exited 0
run "$work/bin/i915-topology"
check 'i915-topology rejects a wrong argument count' exited 2
check 'i915-topology prints a usage line' matches "$err" '^Usage: .* RENDER_NODE$'
run "$work/bin/i915-topology" /dev/null
check 'i915-topology fails on a node without the i915 query' exited 1
check 'i915-topology prints the errno text' matches "$err" '^i915 topology size query failed: [[:alpha:]]'
run "$scripts/read-i915-topology" /dev/null
check 'read-i915-topology builds the program and reports a failed query' \
	matches "$err" '^i915 topology size query failed: [[:alpha:]]'

references=$work/references
mkdir -- "$references"
cp -- "$repo/research/references/fetch-prm.sh" "$references/"
digest() { printf 'pdf for %s\n' "$1" | sha256sum | cut -d ' ' -f 1; }
printf 'sha256\tname\turl\n%s\ta\thttps://example.invalid/a.pdf\n%s\tb\thttps://example.invalid/b.pdf' \
	"$(digest https://example.invalid/a.pdf)" "$(digest https://example.invalid/b.pdf)" > "$references/prm.tsv"
cache=$work/cache
fetch() { env PATH="$stubs:$PATH" STUB_LOG="$work/fetch.log" "$BASH" "$references/fetch-prm.sh" "$cache"; }
run fetch
check 'fetch-prm.sh succeeds on a TSV without a trailing newline' exited 0
check 'fetch-prm.sh fetches and extracts the last row' test -f "$cache/b.pdf" -a -f "$cache/b.txt"
check 'fetch-prm.sh keeps each download and its redirects on HTTPS' \
	count "$work/fetch.log" ' --proto =https --proto-redir =https ' 2
: > "$work/fetch.log"
run fetch
check 'fetch-prm.sh skips verified PDFs and up-to-date text' test ! -s "$work/fetch.log"
touch -d '1 hour ago' -- "$cache/b.txt"
run fetch
check 'fetch-prm.sh extracts only text older than its PDF' count "$work/fetch.log" "pdftotext -layout $cache/b.pdf " 1
check 'fetch-prm.sh extracts nothing else' count "$work/fetch.log" 'pdftotext ' 1
mkdir -- "$work/no-pdftotext"
ln -s -- "$stubs/curl" "$work/no-pdftotext/curl"
ln -s -- "$(command -v sha256sum)" "$work/no-pdftotext/sha256sum"
: > "$work/fetch.log"
run env PATH="$work/no-pdftotext" STUB_LOG="$work/fetch.log" "$BASH" "$references/fetch-prm.sh" "$work/cache-2"
check 'fetch-prm.sh stops when pdftotext is missing' exited 127
check 'fetch-prm.sh names the missing tool' line "$err" 'Missing required tool: pdftotext'
check 'fetch-prm.sh checks tools before downloading' test ! -s "$work/fetch.log" -a ! -e "$work/cache-2"
