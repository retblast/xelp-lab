# Shared helpers for the benchmark runners. Source this file from a runner.

# Report the failed command when a bare check ends the script under `set -e`.
xelp_trap_errors() {
	set -E
	trap 'printf "%s: line %s: check failed: %s\n" "${BASH_SOURCE[0]}" "$LINENO" "$BASH_COMMAND" >&2' ERR
}

xelp_die() {
	printf '%s\n' "$*" >&2
	exit 1
}

# Refuse an output directory that already holds anything. Call before the first write.
xelp_require_empty_dir() {
	[[ -d $1 ]] || xelp_die "Output directory does not exist: $1"
	if [[ -n $(find "$1" -mindepth 1 -maxdepth 1 -print -quit) ]]; then
		xelp_die "Use a new, empty output directory. $1 already holds files."
	fi
}

# Clear inherited variables that add layers, redirect layer output, or steer
# driver selection. Layer search paths stay. INTEL_DEBUG is the runner's call.
# Run this before the runner exports its own settings.
xelp_scrub_env() {
	local name
	unset LD_PRELOAD DRI_PRIME DXVK_HUD MANGOHUD MANGOHUD_CONFIG MANGOHUD_CONFIGFILE \
		VK_INSTANCE_LAYERS VK_LOADER_DEBUG VK_LOADER_LAYERS_ENABLE VK_LOADER_LAYERS_ALLOW \
		VK_LOADER_DRIVERS_SELECT VK_LOADER_DRIVERS_DISABLE
	for name in $(compgen -v); do
		case $name in
			VK_LAYER_PATH) ;;
			VK_LAYER_* | VK_KHRONOS_VALIDATION_* | VK_VALIDATION_* | XELP_* | ANV_* | MESA_VK_*)
				unset "$name"
				;;
		esac
	done
}

# Print the loader and driver environment the workload will see.
xelp_record_env() {
	env | LC_ALL=C grep -E '^(VK_|MESA_|INTEL_|ANV_|XELP_|LD_PRELOAD=|LD_LIBRARY_PATH=|DRI_PRIME=|__GL|__EGL|MANGOHUD|DXVK_|mesa_glthread=|vblank_mode=)' |
		LC_ALL=C sort || true
}

# Print one conditions sample: time, load, affinity, power state, GPU clocks, temperature.
xelp_snapshot() {
	local f
	date -u +%FT%TZ
	cat /proc/loadavg
	awk '/^Cpus_allowed_list:/{print}' /proc/self/status
	for f in /sys/firmware/acpi/platform_profile /sys/class/power_supply/*/{online,status,capacity} \
		/sys/class/drm/card*/gt_{act,cur,min,max}_freq_mhz \
		/sys/class/drm/card*/gt/gt*/rps_{act,cur}_freq_mhz; do
		if [[ -r $f ]]; then printf '%s %s\n' "$f" "$(cat "$f")"; fi
	done
	if command -v sensors >/dev/null; then
		sensors 2>/dev/null | awk '/Package id/{print}' || true
	fi
}

# Print the lab commit, whether the tree is clean, and a hash of each given file.
xelp_source_identity() {
	local repo=$1 file
	shift
	if git -C "$repo" rev-parse --git-dir >/dev/null 2>&1; then
		printf 'lab_commit=%s\n' "$(git -C "$repo" rev-parse HEAD)"
		if [[ -n $(git -C "$repo" status --porcelain) ]]; then
			printf 'lab_tree=dirty\n'
		else
			printf 'lab_tree=clean\n'
		fi
	else
		printf 'lab_commit=unknown\n'
	fi
	for file in "$@"; do sha256sum -- "$file"; done
}

# Enable the Khronos layer with settings from a file the runner controls, so
# an inherited setting cannot move or filter its messages. Pass a directory
# the runner owns. Call xelp_scrub_env first.
xelp_validation_env() {
	printf '%s\n' \
		'khronos_validation.validate_sync = true' \
		'khronos_validation.debug_action = VK_DBG_LAYER_ACTION_LOG_MSG' \
		'khronos_validation.log_filename = stdout' \
		'khronos_validation.report_flags = error,warn' \
		> "$1/vk_layer_settings.txt"
	export VK_LAYER_SETTINGS_PATH=$1/vk_layer_settings.txt
	export VK_INSTANCE_LAYERS=VK_LAYER_KHRONOS_validation VK_LOADER_DEBUG=layer
}

# Fail unless a log shows that the layer loaded and reported nothing.
xelp_require_clean_validation() {
	grep -Fq 'libVkLayer_khronos_validation.so' "$1" ||
		xelp_die "The Khronos validation layer did not load. See $1"
	if grep -Eq 'Validation Error|VUID-|SYNC-HAZARD' "$1"; then
		xelp_die "Vulkan validation reported an error. See $1"
	fi
}

# Fail unless a log from a build with a seeded hazard shows the layer reporting it.
xelp_require_hazard_report() {
	grep -Fq 'SYNC-HAZARD' "$1" ||
		xelp_die "Synchronization validation is not active: the seeded hazard was not reported. See $1"
}
