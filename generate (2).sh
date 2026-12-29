#!/bin/bash
# Generator for the complete live-build project tree (Phases 1-3).
# Usage: ./generate.sh [target-directory]
# Re-running is idempotent. An existing distro.conf is preserved so a
# renamed distribution is not silently reset to the default.
set -euo pipefail

log() {
    printf '[generate] %s\n' "$*"
}

die() {
    printf '[generate] ERROR: %s\n' "$*" >&2
    exit 1
}

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
target_dir="${1:-$script_dir}"
mkdir -p -- "$target_dir"
target_dir="$(cd -- "$target_dir" && pwd)"

write_file() {
    local relative_path="$1"
    local mode="$2"
    local destination="$target_dir/$relative_path"
    mkdir -p -- "$(dirname -- "$destination")"
    cat > "$destination"
    chmod "$mode" "$destination"
    log "wrote $relative_path (mode $mode)"
}

log "generating Phase 3 tree in $target_dir"

if [[ -f "$target_dir/distro.conf" ]]; then
    log "preserving existing distro.conf"
else
    write_file "distro.conf" "0644" <<'GENERATED_DISTRO_CONF'
# shellcheck shell=bash
# Single definition of the distribution name for the whole project.
# Every script and generated configuration file must read the name from
# this file. Do not copy the value into another file.
DISTRO_NAME="CustomOS"
GENERATED_DISTRO_CONF
fi

write_file "auto/config" "0755" <<'GENERATED_AUTO_CONFIG'
#!/bin/bash
# live-build automation entry point. Running "lb config" in the project
# root executes this script; "noauto" prevents infinite recursion.
set -euo pipefail

log() {
    printf '[auto/config] %s\n' "$*"
}

die() {
    printf '[auto/config] ERROR: %s\n' "$*" >&2
    exit 1
}

project_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
distro_conf="$project_root/distro.conf"

[[ -f "$distro_conf" ]] || die "missing $distro_conf"
# shellcheck source=/dev/null
. "$distro_conf"

[[ -n "${DISTRO_NAME:-}" ]] || die "DISTRO_NAME is empty in distro.conf"
if [[ ! "$DISTRO_NAME" =~ ^[A-Za-z][A-Za-z0-9_-]*$ ]]; then
    die "DISTRO_NAME must match ^[A-Za-z][A-Za-z0-9_-]*\$ (got: $DISTRO_NAME)"
fi
if (( ${#DISTRO_NAME} > 32 )); then
    die "DISTRO_NAME must be at most 32 characters for the ISO volume label"
fi

command -v lb >/dev/null 2>&1 || die "lb not found; run scripts/prepare-host.sh on Debian 12 first"

image_name="${DISTRO_NAME,,}"
iso_volume="${DISTRO_NAME^^}"

cd "$project_root"
log "configuring $DISTRO_NAME: Debian bookworm amd64, iso-hybrid, syslinux (BIOS) + grub-efi (UEFI, Secure Boot enabled)"

# Bootloader choice, verified against live-build 20230502 source:
# binary_iso only adds the isohybrid MBR for the syslinux BIOS
# bootloader, which is what makes the same ISO boot Legacy BIOS from
# USB as well as from optical media. grub-pc is therefore not used as
# the live BIOS bootloader; grub-pc-bin is still installed in the
# chroot in Phase 2 for Calamares to install on BIOS target systems.
# --firmware-chroot/--firmware-binary are false because Phase 2 lists
# every firmware package explicitly instead of accepting live-build's
# uncontrolled automatic firmware selection.
# --apt-recommends is false so the XFCE desktop is assembled only from
# packages named explicitly in Phase 2 package lists.
exec lb config noauto \
    --mode debian \
    --system live \
    --distribution bookworm \
    --architecture amd64 \
    --archive-areas "main contrib non-free non-free-firmware" \
    --updates true \
    --security true \
    --binary-image iso-hybrid \
    --bootloaders "syslinux,grub-efi" \
    --uefi-secure-boot enable \
    --debian-installer none \
    --apt-recommends false \
    --firmware-chroot false \
    --firmware-binary false \
    --bootappend-live "boot=live components" \
    --checksums sha256 \
    --memtest none \
    --win32-loader false \
    --image-name "$image_name" \
    --iso-application "$DISTRO_NAME" \
    --iso-volume "$iso_volume" \
    "$@"
GENERATED_AUTO_CONFIG

write_file "auto/build" "0755" <<'GENERATED_AUTO_BUILD'
#!/bin/bash
# live-build automation entry point. Running "lb build" in the project
# root executes this script; "noauto" prevents infinite recursion.
set -euo pipefail

log() {
    printf '[auto/build] %s\n' "$*"
}

die() {
    printf '[auto/build] ERROR: %s\n' "$*" >&2
    exit 1
}

project_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

[[ "$EUID" -eq 0 ]] || die "lb build must run as root (chroot and mount operations)"
command -v lb >/dev/null 2>&1 || die "lb not found; run scripts/prepare-host.sh on Debian 12 first"
[[ -f "$project_root/config/common" ]] || die "config/common missing; run lb config first"

cd "$project_root"
log "starting lb build; output is logged to build.log with proxy credentials redacted"

# The sed filter redacts credentials embedded in proxy URLs, which
# live-build prints. pipefail (set above) makes an lb failure fail
# this script even though lb is not the last command in the pipeline.
lb build noauto "$@" 2>&1 \
    | sed --unbuffered -E 's#(https?://)[^/@[:space:]]+@#\1***@#g' \
    | tee build.log

log "lb build finished successfully"
GENERATED_AUTO_BUILD

write_file "auto/clean" "0755" <<'GENERATED_AUTO_CLEAN'
#!/bin/bash
# live-build automation entry point. Running "lb clean" in the project
# root executes this script; "noauto" prevents infinite recursion.
# Source files under config/ (package lists, hooks, includes) are
# preserved; only generated live-build state is removed.
set -euo pipefail

log() {
    printf '[auto/clean] %s\n' "$*"
}

die() {
    printf '[auto/clean] ERROR: %s\n' "$*" >&2
    exit 1
}

project_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

command -v lb >/dev/null 2>&1 || die "lb not found; run scripts/prepare-host.sh on Debian 12 first"

cd "$project_root"

if [[ -f config/common ]]; then
    log "running lb clean"
    lb clean noauto "$@"
else
    log "no generated config/common found; nothing for lb clean to do"
fi

# Removing the generated configuration files forces the next
# "lb config" to apply auto/config from scratch instead of merging
# with stale values. This matches the example auto/clean shipped in
# the Debian live-build package.
rm -f config/binary config/bootstrap config/chroot config/common config/source
rm -f build.log
log "clean complete"
GENERATED_AUTO_CLEAN

write_file "scripts/prepare-host.sh" "0755" <<'GENERATED_PREPARE_HOST'
#!/bin/bash
# Prepare a clean Debian 12 (bookworm) amd64 build host.
# This script refuses to run on any other distribution or release,
# refuses to edit the host APT sources, and is idempotent.
set -euo pipefail

log() {
    printf '[prepare-host] %s\n' "$*"
}

die() {
    printf '[prepare-host] ERROR: %s\n' "$*" >&2
    exit 1
}

project_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

[[ "$EUID" -eq 0 ]] || die "must run as root"

[[ -r /etc/os-release ]] || die "/etc/os-release is not readable"
# shellcheck source=/dev/null
. /etc/os-release
[[ "${ID:-}" == "debian" ]] || die "build host must be Debian (found ID=${ID:-unknown})"
[[ "${VERSION_ID:-}" == "12" ]] || die "build host must be Debian 12 (found VERSION_ID=${VERSION_ID:-unknown})"
[[ "${VERSION_CODENAME:-}" == "bookworm" ]] || die "build host must be bookworm (found VERSION_CODENAME=${VERSION_CODENAME:-unknown})"
log "host is Debian 12 (bookworm)"

host_arch="$(dpkg --print-architecture)"
[[ "$host_arch" == "amd64" ]] || die "build host architecture must be amd64 (found $host_arch)"

# At least 40 GiB free on the filesystem holding the project.
# CUSTOMOS_MIN_FREE_GIB may lower the threshold for constrained CI
# runners (the GitHub Actions workflow does this after freeing disk
# space and printing df output). Lowering it does not reduce the
# space the build actually needs; it only moves the failure later.
min_free_gib="${CUSTOMOS_MIN_FREE_GIB:-40}"
[[ "$min_free_gib" =~ ^[0-9]+$ ]] || die "CUSTOMOS_MIN_FREE_GIB must be a whole number of GiB (got: $min_free_gib)"
if (( min_free_gib < 40 )); then
    log "WARNING: free-space threshold lowered to $min_free_gib GiB by CUSTOMOS_MIN_FREE_GIB (default is 40 GiB)"
fi
available_kib="$(df -Pk "$project_root" | awk 'NR == 2 {print $4}')"
[[ "$available_kib" =~ ^[0-9]+$ ]] || die "could not determine free space for $project_root"
required_kib=$((min_free_gib * 1024 * 1024))
if (( available_kib < required_kib )); then
    die "need at least $min_free_gib GiB free on the project filesystem (found $((available_kib / 1024 / 1024)) GiB)"
fi
log "free space check passed: $((available_kib / 1024 / 1024)) GiB available"

# The host sources must offer every suite and area the project uses,
# because scripts/check-packages.sh verifies candidates against them.
# This script does not rewrite host sources: that is a deliberate
# operator decision, and a wrong rewrite can break the host.
sources_text=""
for sources_file in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
    if [[ -f "$sources_file" ]]; then
        sources_text+="$(cat -- "$sources_file")"$'\n'
    fi
done
[[ -n "$sources_text" ]] || die "no APT sources found in /etc/apt/sources.list or /etc/apt/sources.list.d/"

for token in bookworm bookworm-updates bookworm-security main contrib non-free non-free-firmware; do
    if ! grep -qw -- "$token" <<< "$sources_text"; then
        die "APT sources do not mention '$token'. Add bookworm, bookworm-updates and bookworm-security with areas 'main contrib non-free non-free-firmware', then re-run. This script will not edit host sources for you."
    fi
done
log "APT sources mention bookworm, bookworm-updates, bookworm-security and all four archive areas"

# i386 multiarch on the host lets check-packages.sh verify wine32:i386
# and other 32-bit candidates. The image chroot gets its own foreign
# architecture from live-build when a package list names a :i386
# package; this host setting does not affect the image.
if dpkg --print-foreign-architectures | grep -qx i386; then
    log "i386 foreign architecture already enabled"
else
    log "enabling i386 foreign architecture"
    dpkg --add-architecture i386
fi

# apt-get update can exit 0 while ignoring a failed index when old
# lists exist, so treat any Err:/E: line in its output as failure.
apt_update() {
    local output
    log "running apt-get update"
    if ! output="$(apt-get update 2>&1)"; then
        printf '%s\n' "$output" >&2
        die "apt-get update failed"
    fi
    printf '%s\n' "$output"
    if grep -qE '^(Err:|E:)' <<< "$output"; then
        die "apt-get update reported errors (see above); refusing to continue with possibly stale lists"
    fi
}

apt_update

# Host build tools. Versions are not pinned: candidates come from the
# bookworm suites configured above and are printed after installation.
# gnupg, file, rsync, cpio, bzip2, xz-utils and zstd are Recommends of
# live-build that the build actually uses, named explicitly because
# installation below uses --no-install-recommends.
host_packages=(
    live-build
    debootstrap
    squashfs-tools
    xorriso
    shellcheck
    ca-certificates
    gnupg
    file
    rsync
    cpio
    bzip2
    xz-utils
    zstd
)

log "installing host packages: ${host_packages[*]}"
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${host_packages[@]}"

command -v lb >/dev/null 2>&1 || die "lb still not found after installation"
command -v shellcheck >/dev/null 2>&1 || die "shellcheck still not found after installation"

log "installed versions:"
dpkg-query -W -f='${Package} ${Version}\n' "${host_packages[@]}"
log "lb version: $(lb --version)"
log "host preparation complete"
GENERATED_PREPARE_HOST

write_file "scripts/check-packages.sh" "0755" <<'GENERATED_CHECK_PACKAGES'
#!/bin/bash
# Verify that packages exist in the bookworm archive areas configured
# on this host, and that APT can resolve them together.
#
# Usage:
#   scripts/check-packages.sh [--no-update] [--no-simulate] [list-file ...]
#
# With no list files, every config/package-lists/*.list.chroot and
# *.list.binary file in the project is checked. List files contain
# one package per line; blank lines and # comments are ignored, and a
# package may carry an architecture suffix such as wine32:i386.
#
# Limitation, stated plainly: the resolution simulation runs against
# the host's installed set, so a conflict already satisfied on the
# host can be masked. The authoritative resolution gate is the
# live-build chroot stage in Phase 2. This script catches misspelled
# names, wrong archive areas and missing candidates early.
set -euo pipefail

log() {
    printf '[check-packages] %s\n' "$*"
}

die() {
    printf '[check-packages] ERROR: %s\n' "$*" >&2
    exit 1
}

project_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
do_update=1
do_simulate=1
list_files=()

while (( $# > 0 )); do
    case "$1" in
        --no-update)
            do_update=0
            ;;
        --no-simulate)
            do_simulate=0
            ;;
        --help|-h)
            printf 'Usage: %s [--no-update] [--no-simulate] [list-file ...]\n' "$0"
            exit 0
            ;;
        -*)
            die "unknown option: $1"
            ;;
        *)
            list_files+=("$1")
            ;;
    esac
    shift
done

[[ -r /etc/os-release ]] || die "/etc/os-release is not readable"
# shellcheck source=/dev/null
. /etc/os-release
[[ "${ID:-}" == "debian" && "${VERSION_CODENAME:-}" == "bookworm" ]] \
    || die "package checks must run in a Debian bookworm environment (found ID=${ID:-unknown}, VERSION_CODENAME=${VERSION_CODENAME:-unknown}); candidates from another release prove nothing"

if (( ${#list_files[@]} == 0 )); then
    shopt -s nullglob
    list_files=("$project_root"/config/package-lists/*.list.chroot "$project_root"/config/package-lists/*.list.binary)
    shopt -u nullglob
fi
(( ${#list_files[@]} > 0 )) || die "no package list files given and none found under config/package-lists/"

if (( do_update == 1 )); then
    [[ "$EUID" -eq 0 ]] || die "apt-get update needs root; re-run as root or pass --no-update"
    log "running apt-get update"
    if ! update_output="$(apt-get update 2>&1)"; then
        printf '%s\n' "$update_output" >&2
        die "apt-get update failed"
    fi
    printf '%s\n' "$update_output"
    if grep -qE '^(Err:|E:)' <<< "$update_output"; then
        die "apt-get update reported errors (see above); refusing to check against possibly stale lists"
    fi
fi

declare -A seen=()
packages=()
for list_file in "${list_files[@]}"; do
    [[ -f "$list_file" ]] || die "package list not found: $list_file"
    log "reading $list_file"
    while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
        line="${raw_line%%#*}"
        # Split on whitespace so several packages per line also work.
        read -r -a words <<< "$line"
        for word in "${words[@]}"; do
            if [[ ! "$word" =~ ^[a-z0-9][a-z0-9+.-]*(:[a-z0-9-]+)?$ ]]; then
                die "invalid package name '$word' in $list_file"
            fi
            if [[ -z "${seen[$word]:-}" ]]; then
                seen["$word"]=1
                packages+=("$word")
            fi
        done
    done < "$list_file"
done

(( ${#packages[@]} > 0 )) || die "no packages found in the given list files"
log "checking ${#packages[@]} unique packages"

needs_i386=0
for package in "${packages[@]}"; do
    if [[ "$package" == *:i386 ]]; then
        needs_i386=1
    fi
done
if (( needs_i386 == 1 )) && ! dpkg --print-foreign-architectures | grep -qx i386; then
    die "list contains :i386 packages but i386 multiarch is not enabled; run scripts/prepare-host.sh first"
fi

missing=()
for package in "${packages[@]}"; do
    candidate="$(apt-cache policy "$package" | awk '/^[[:space:]]*Candidate:/ {print $2; exit}')"
    if [[ -z "$candidate" || "$candidate" == "(none)" ]]; then
        printf 'MISSING  %s (no candidate)\n' "$package"
        missing+=("$package")
    else
        printf 'OK       %s %s\n' "$package" "$candidate"
    fi
done

if (( ${#missing[@]} > 0 )); then
    die "${#missing[@]} package(s) have no candidate in the configured bookworm areas: ${missing[*]}"
fi

if (( do_simulate == 1 )); then
    log "simulating installation of all packages together (--no-install-recommends, matching auto/config)"
    if ! simulate_output="$(apt-get install --simulate --no-install-recommends -- "${packages[@]}" 2>&1)"; then
        printf '%s\n' "$simulate_output" >&2
        die "APT could not resolve the package set together (see above)"
    fi
    printf '%s\n' "$simulate_output" | tail -n 5
    log "resolution simulation succeeded (host-installed packages can mask conflicts; Phase 2 chroot stage is authoritative)"
fi

log "all packages verified"
GENERATED_CHECK_PACKAGES

write_file "scripts/verify-phase1.sh" "0755" <<'GENERATED_VERIFY_PHASE1'
#!/bin/bash
# Phase 1 gate: shellcheck every script, confirm DISTRO_NAME is
# defined in exactly one place in the generated tree, run lb config,
# and assert the generated configuration matches the fixed decisions.
set -euo pipefail

log() {
    printf '[verify-phase1] %s\n' "$*"
}

die() {
    printf '[verify-phase1] ERROR: %s\n' "$*" >&2
    exit 1
}

project_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"

command -v lb >/dev/null 2>&1 || die "lb not found; run scripts/prepare-host.sh on Debian 12 first"
command -v shellcheck >/dev/null 2>&1 || die "shellcheck not found; run scripts/prepare-host.sh on Debian 12 first"

[[ -r /etc/os-release ]] || die "/etc/os-release is not readable"
# shellcheck source=/dev/null
. /etc/os-release
[[ "${ID:-}" == "debian" && "${VERSION_CODENAME:-}" == "bookworm" ]] \
    || die "Phase 1 gate must run in Debian bookworm (found ID=${ID:-unknown}, VERSION_CODENAME=${VERSION_CODENAME:-unknown})"

scripts=(
    generate.sh
    auto/config
    auto/build
    auto/clean
    scripts/prepare-host.sh
    scripts/check-packages.sh
    scripts/verify-phase1.sh
)

for script in "${scripts[@]}"; do
    [[ -f "$script" ]] || die "missing script: $script"
    [[ -x "$script" ]] || die "script is not executable: $script"
    bash -n "$script"
    log "bash -n OK: $script"
done

shellcheck "${scripts[@]}"
log "shellcheck OK: ${#scripts[@]} scripts"

# DISTRO_NAME must be defined once in the generated tree. generate.sh
# is excluded because it is the transport that writes distro.conf;
# the generated project itself must contain exactly one definition.
definition_count="$(grep -R --exclude=generate.sh --exclude-dir=config -cE '^[[:space:]]*DISTRO_NAME=' distro.conf auto scripts docs README.md | awk -F: '{sum += $NF} END {print sum}')"
[[ "$definition_count" == "1" ]] || die "DISTRO_NAME is defined $definition_count times in the generated tree; expected exactly 1 (distro.conf)"
log "DISTRO_NAME defined exactly once (distro.conf)"

# shellcheck source=/dev/null
. "$project_root/distro.conf"
[[ -n "${DISTRO_NAME:-}" ]] || die "DISTRO_NAME is empty"
image_name="${DISTRO_NAME,,}"
iso_volume="${DISTRO_NAME^^}"

log "running lb config"
lb config 2>&1 | sed --unbuffered -E 's#(https?://)[^/@[:space:]]+@#\1***@#g'
log "lb config succeeded"

assert_generated() {
    local file="$1"
    local expected_line="$2"
    if ! grep -Fxq -- "$expected_line" "$file"; then
        die "expected '$expected_line' in $file; actual matching lines:"
    fi
    log "OK $file: $expected_line"
}

assert_generated config/bootstrap 'LB_DISTRIBUTION="bookworm"'
assert_generated config/bootstrap 'LB_ARCHITECTURE="amd64"'
assert_generated config/bootstrap 'LB_ARCHIVE_AREAS="main contrib non-free non-free-firmware"'
assert_generated config/binary 'LB_IMAGE_TYPE="iso-hybrid"'
assert_generated config/binary 'LB_BOOTLOADERS="syslinux grub-efi"'
assert_generated config/binary 'LB_UEFI_SECURE_BOOT="enable"'
assert_generated config/binary 'LB_DEBIAN_INSTALLER="none"'
assert_generated config/binary 'LB_CHECKSUMS="sha256"'
assert_generated config/binary "LB_ISO_APPLICATION=\"$DISTRO_NAME\""
assert_generated config/binary "LB_ISO_VOLUME=\"$iso_volume\""
assert_generated config/chroot 'LB_UPDATES="true"'
assert_generated config/chroot 'LB_SECURITY="true"'
assert_generated config/common 'LB_APT_RECOMMENDS="false"'
assert_generated config/common "LB_IMAGE_NAME=\"$image_name\""
# live-config only runs with boot=live, and only runs its components
# (user creation, sudo, LightDM autologin) when told to. Losing
# either word leaves a live session with no user and no autologin.
assert_generated config/binary 'LB_BOOTAPPEND_LIVE="boot=live components"'

[[ -f config/package-lists/live.list.chroot ]] || die "live-build did not create config/package-lists/live.list.chroot"
log "OK config/package-lists/live.list.chroot exists"

log "PHASE 1 GATE: PASS"
GENERATED_VERIFY_PHASE1

write_file ".gitignore" "0644" <<'GENERATED_GITIGNORE'
# live-build generated state and output. Source files under config/
# (package-lists, hooks, includes, archives) are tracked; the files
# below are regenerated by lb config / lb build.
/binary/
/chroot/
/cache/
/.build/
/live-image-*
/*.iso
/*.iso.sha256sum
/build.log
/config/binary
/config/bootstrap
/config/chroot
/config/common
/config/source
/config/package-lists/live.list.chroot
/config/hooks/live/*.hook.chroot
/config/hooks/normal/1*.hook.chroot
/config/hooks/normal/5*.hook.chroot
/config/hooks/normal/8*.hook.chroot
/config/hooks/normal/9*.hook.chroot
GENERATED_GITIGNORE

write_file "README.md" "0644" <<'GENERATED_README'
# CustomOS live-build project

A Debian 12 (bookworm) amd64 live/install ISO built with Debian's
live-build, designed for dual-booting alongside Windows 10/11. The
live ISO boots Legacy BIOS via syslinux and UEFI (including Secure
Boot) via GRUB with Debian's signed shim; the installed system
always uses GRUB for dual boot.

**Status: Phase 3 of 3, build and boot tests still owed.** This
tree contains the full package lists, chroot hooks, Calamares
configuration, XFCE panel layout, Waydroid first-run setup,
Bottles first-login install, .exe/.msi handlers and automated
checks. No ISO from it has been boot-tested or install-tested
yet. Do not use it to install on a machine you care about until
the acceptance tests in `docs/PHASE3.md` have run.

## Safety warning

Installing any operating system alongside Windows can destroy the
Windows installation and its data if partitioning goes wrong. Before
any future install attempt: back up your data, save your BitLocker
recovery key, suspend BitLocker, disable Windows Fast Startup, shut
Windows down fully (not hibernate, not sleep), and boot the installer
in the same firmware mode (UEFI or Legacy BIOS) that Windows uses.
The checklist is below; `docs/PHASE2.md` documents
when "Install alongside" does not appear and the MBR, BitLocker,
Fast Startup, free-space and small-ESP hazards.

## Building with GitHub Actions (two hand-added files)

The repository needs exactly two files added by hand:

1. `generate.sh` at the repository root — creates the whole project.
2. `.github/workflows/build.yml` — runs `bash generate.sh`, builds
   in a privileged `debian:bookworm` container, and uploads the ISO
   and its SHA256 as workflow artifacts. It has a Run workflow
   button (`workflow_dispatch`).

Everything else is generated. Do not commit the generated tree.

## Building locally

A clean Debian 12 (bookworm) amd64 VM or privileged container, root,
network access, at least 40 GiB free. The host APT sources must
include bookworm, bookworm-updates and bookworm-security with areas
`main contrib non-free non-free-firmware`. The preparation script
checks this and refuses to rewrite host sources for you.

```sh
bash generate.sh              # regenerate this tree (idempotent)
sudo ./scripts/prepare-host.sh
sudo ./scripts/verify-phase1.sh
sudo ./scripts/verify-phase2.sh
sudo lb config
sudo lb build
```

To rename the distribution, edit the single value in `distro.conf`
and regenerate. Nothing else in the tree hard-codes the name.

## Layout

See `docs/PHASE1.md` for traceability and assumptions,
`docs/PHASE2.md` for the Calamares audit and dual-boot hazards,
and `docs/PHASE3.md` for the desktop/Android/Windows pieces and
the acceptance tests still owed.
GENERATED_README

write_file "docs/PHASE1.md" "0644" <<'GENERATED_PHASE1_DOC'
# Phase 1: skeleton, host preparation and lb config gate

## Scope of this phase

Delivered: requirements traceability, assumptions, planned directory
tree, `generate.sh`, `distro.conf`, `auto/config`, `auto/build`,
`auto/clean`, `scripts/prepare-host.sh`, `scripts/check-packages.sh`,
`scripts/verify-phase1.sh`, `README.md`, `.gitignore`.

Not delivered yet, by design: package lists, chroot hooks, Calamares
configuration, desktop layout, Waydroid/Wine/Bottles integration,
ISO build and boot tests. Those are Phase 2 and Phase 3. Nothing in
this phase produces an installable image.

## Assumptions

1. Build host: clean Debian 12 (bookworm) amd64 VM or privileged
   container, root, network access to the Debian archive, at least
   40 GiB free on the project filesystem. `prepare-host.sh` enforces
   the release, architecture and free-space checks and refuses to
   edit host APT sources.
2. The host APT sources already offer bookworm, bookworm-updates and
   bookworm-security with areas `main contrib non-free
   non-free-firmware`. The preparation script verifies the tokens are
   present and stops with instructions if they are not.
3. live-build is the bookworm package (version 1:20230502 at the time
   of writing). Every `lb config` option used in `auto/config` was
   checked against `lb config --help` and the `lb_config(1)` manpage
   from that package.
4. The distribution name is a single value in `distro.conf`
   (default CustomOS), restricted to
   `^[A-Za-z][A-Za-z0-9_-]*$` and 32 characters so it is safe as an
   ISO volume label, image name and hostname component. The
   generator script necessarily contains the initial value because it
   writes `distro.conf`; in the generated tree the definition exists
   exactly once, which `verify-phase1.sh` asserts.
5. Calamares, not debian-installer, is the installer, so
   `--debian-installer none`.
6. `--apt-recommends false`: every package in the image is named
   explicitly in Phase 2 lists, including the Recommends that are
   actually wanted. This makes Phase 2 package auditing mandatory,
   not optional.
7. `--firmware-chroot false` and `--firmware-binary false`: firmware
   packages are listed explicitly in Phase 2 instead of accepting
   live-build's automatic firmware selection.

## Bootloader decision (Legacy BIOS)

`auto/config` uses `--bootloaders "syslinux,grub-efi"` with
`--uefi-secure-boot enable`, not `grub-pc,grub-efi`. Reason, verified
in the bookworm live-build source (`/usr/lib/live/build/binary_iso`):
the isohybrid MBR (`-isohybrid-mbr .../isohdpfx.bin`) is only added
when the BIOS bootloader is syslinux. With grub-pc the ISO would
boot Legacy BIOS from optical media but would not be a proper
hybrid image for USB. syslinux (isolinux) for BIOS plus grub-efi
with Debian's signed shim and GRUB for UEFI Secure Boot is also the
combination Debian's own live images use. `grub-pc-bin` is still
installed in the chroot in Phase 2 so Calamares can install GRUB on
BIOS target systems; the live medium's BIOS bootloader and the
installed system's bootloader are separate concerns.

## Planned directory tree (all phases)

Phase 1 creates the files marked [1]. The rest are created in the
phase shown and do not exist yet.

```
customos-live-build/
  generate.sh                  [1] writes this tree, idempotent
  distro.conf                  [1] single distribution-name definition
  README.md                    [1] status, safety warning, Phase 1 use
  .gitignore                   [1] generated live-build state
  auto/
    config                     [1] lb config options (fixed decisions)
    build                      [1] lb build with redacted logging
    clean                      [1] lb clean, preserves source files
  scripts/
    prepare-host.sh            [1] Debian 12 host checks + build tools
    check-packages.sh          [1] candidate + resolution checker
    verify-phase1.sh           [1] Phase 1 gate
    build-iso.sh               [3] clean/config/build, SHA256, logging
    test-iso.sh                [3] ISO inspection and QEMU boot tests
  docs/
    PHASE1.md                  [1] this file
    PHASE2.md                  [2] package/Calamares audit record
    PHASE3.md                  [3] desktop/Android/Windows-software record
  config/
    package-lists/
      live.list.chroot         [lb] generated by lb config
      live-session.list.chroot [2] live-boot/config, user-setup, sudo
      base.list.chroot         [2] kernel, live system, essentials
      boot.list.chroot         [2] GRUB/shim/os-prober/NTFS/EFI tools
      calamares.list.chroot    [2] calamares + Debian settings
      firmware.list.chroot     [2] firmware and microcode
      hardware.list.chroot     [2] zram, Mesa/Vulkan, NM, BlueZ, PipeWire
      desktop.list.chroot      [2] XFCE4, LightDM, themes, essentials
      windows.list.chroot      [2] Wine, winetricks, flatpak
      waydroid-deps.list.chroot [2] weston and Waydroid dependencies
    hooks/normal/
      0100-grub-os-prober.hook.chroot   [2] one GRUB_DISABLE_OS_PROBER line
      0200-zram.hook.chroot             [2] zram config + service enable
      0300-waydroid-repo.hook.chroot    [2] signed-by repo, install waydroid
      0400-flatpak-remote.hook.chroot   [2] Flathub system remote
      0500-services.hook.chroot         [2] enable NM/Bluetooth/LightDM
      0600-live-session-check.hook.chroot [2] fail if live packages missing
    includes.chroot/
      etc/calamares/           [2] Calamares overrides (audited)
      etc/skel/                [3] XFCE panel and desktop defaults
      usr/local/bin/           [3] Waydroid/Bottles/exe-handler helpers
      usr/share/applications/  [3] desktop entries
      etc/systemd/system/      [3] Bottles first-boot unit
    archives/                  [2] only if a build-time archive is needed
```

## Requirements traceability

| Requirement | Where it is satisfied | Phase / gate |
| --- | --- | --- |
| Debian 12 bookworm amd64, no substitution | `auto/config` `--distribution bookworm --architecture amd64`; `prepare-host.sh` and `check-packages.sh` refuse other releases | 1, asserted by `verify-phase1.sh` |
| live-build on clean Debian 12 host, root, 40 GiB | `scripts/prepare-host.sh` | 1 |
| Hybrid ISO, Legacy BIOS + UEFI Secure Boot | `auto/config` iso-hybrid, syslinux + grub-efi, `--uefi-secure-boot enable`; shim/signed GRUB pulled by live-build binary stage | 1 config; 3 ISO inspection + QEMU SeaBIOS/OVMF/Secure Boot |
| Areas main contrib non-free non-free-firmware; updates + security | `auto/config` `--archive-areas`, `--updates true`, `--security true` | 1, asserted |
| One distribution-name variable | `distro.conf`; asserted single definition | 1 |
| Complete runnable files, no stubs | `generate.sh` writes every Phase 1 file; shellcheck gate | 1 |
| Verified package names / lb options | `check-packages.sh` against bookworm candidates; options checked vs packaged manpage/help | 1, repeated in 2 |
| Scripts: bash, set -euo pipefail, quoted, idempotent, logging | all Phase 1 scripts; shellcheck in gate | 1 |
| Chroot work needs no systemd/D-Bus; enable, never start | Phase 2 hooks use `systemctl enable` only | 2 |
| Generator script, exact tree, modes | `generate.sh`; modes set per file | 1 |
| Correct live-build layout | package-lists, hooks/normal, includes.chroot, archives as above | 2 |
| GRUB/shim/os-prober/ntfs-3g/efibootmgr packages, no conflicts | `config/package-lists/boot.list.chroot`; resolution simulation + chroot stage | 2 gate |
| Exactly one active GRUB_DISABLE_OS_PROBER=false, build fails otherwise | `0100-grub-os-prober.hook.chroot` with post-write assertion | 2 |
| Calamares must not override os-prober setting; Windows listed after install | audit of calamares-settings-debian modules/scripts; post-install check | 2 audit, 3 dual-boot tests |
| No force-mount of hibernated NTFS, no automatic ntfsfix, no Windows fstab entries | no such code anywhere; Calamares partition config audit; README warnings | 2, 3 |
| Calamares alongside + manual, nothing preselected, erase explicit | Calamares partition module override in `etc/calamares/` | 2 |
| Reuse ESP at /boot/efi without formatting; leave EFI/Microsoft intact | Calamares mount/bootloader audit; ESP before/after comparison test | 2 audit, 3 test |
| MBR four-primary limit, BitLocker, Fast Startup, low space, missing/small ESP | documented in Phase 2 record and README checklist; pre-install warning | 2, 3 |
| Pre-install warning and README checklist | README (summary now, full in Phase 3); Calamares welcome/warning config | 1 summary, 3 full |
| Conditions where alongside does not appear | Phase 2 record; no promise it always appears | 2 |
| zram PERCENT=50, fast algorithm, enabled | hardware list + `0200-zram.hook.chroot` | 2 |
| Mesa Vulkan + 32-bit for Wine | hardware/windows lists; foreign-arch handling by live-build | 2 |
| Firmware set + microcode, verified | firmware list via `check-packages.sh` | 2 |
| NetworkManager, BlueZ, PipeWire, graphical Bluetooth | hardware/desktop lists; service enable hook | 2 |
| XFCE4 + LightDM from individual packages, no task package | desktop list; `--apt-recommends false` from Phase 1 | 2 |
| Windows-like bottom panel via xfconf XML in /etc/skel | `includes.chroot/etc/skel/`; live + installed user check | 3 |
| Modern GTK/icon themes from Debian; no false compositing claims | desktop list; Phase 3 record | 2, 3 |
| No LibreOffice/games/indexers; essentials only | desktop list audit | 2 |
| Waydroid repo via signed-by keyring, no curl-pipe-shell, no apt-key, fail on error, print fingerprint | `0300-waydroid-repo.hook.chroot` | 2 |
| Binder/binderfs in shipped kernel | kernel config check recorded in Phase 2 | 2 |
| Waydroid first-run launcher, installed system only, pkexec helper, GSF ID flow, re-runnable | `usr/local/bin/` helpers + desktop entry; no live-session autostart | 3 |
| No Google sign-in automation; Play Store caveats | launcher text and README | 3 |
| Normal Waydroid launcher; software-rendering fallback | desktop entry; Phase 3 test | 3 |
| i386 multiarch, wine/wine64/wine32:i386/winetricks | windows list; live-build adds foreign architecture from :i386 suffix | 2 |
| Flatpak + Flathub system remote | windows list + `0400-flatpak-remote.hook.chroot` | 2 |
| Bottles from Flathub on first boot/login, retrying, offline-aware, never in chroot | systemd unit / first-login prompt in includes.chroot | 3 |
| .exe/.msi handlers via Bottles with Wine fallback, confirmation prompt | wrapper in `usr/local/bin/` + MIME/desktop entries | 3 |
| One phase per reply, stop at gates | this document and the phase reports | 1-3 |
| Acceptance tests incl. real Windows dual-boot, NOT TESTED items | `scripts/test-iso.sh` + manual checklist | 3 |

## Known limitations and unverified items at Phase 1

- UNVERIFIED: that the ISO boots on BIOS, UEFI and Secure Boot.
  `lb config` succeeding proves configuration only. Verification is
  the Phase 3 ISO inspection and QEMU tests.
- UNVERIFIED: every Phase 2 package name. `check-packages.sh` exists
  now; the lists it will check are written and verified in Phase 2.
- UNVERIFIED: Calamares behaviour of the packaged
  calamares-settings-debian version, including alongside
  availability and ESP handling. Phase 2 audits the packaged files
  before overriding anything.
- The package resolution simulation in `check-packages.sh` runs
  against the host's installed set and can mask conflicts. The
  authoritative gate is the Phase 2 chroot stage.
- `prepare-host.sh` checks that APT source files mention the
  required suites and areas; it does not parse deb822 stanzas, so a
  comment mentioning a suite could false-positive. The subsequent
  `apt-get update` error check and candidate checks are the real
  proof.
GENERATED_PHASE1_DOC

# ---------------------------------------------------------------------------
# Phase 2: package lists, hooks, Calamares configuration, checks.
# ---------------------------------------------------------------------------

write_file "config/package-lists/live-session.list.chroot" "0644" <<'GENERATED_LIST_LIVE_SESSION'
# Live-session packages, named explicitly. Do not rely on the
# live.list.chroot that lb config generates, and do not rely on
# Recommends: auto/config sets --apt-recommends false.
#
# user-setup is the critical one. It is only a Recommends of
# live-config, so with Recommends off it was missing from the image.
# live-config's 0030-user-setup component checks for
# /var/lib/dpkg/info/user-setup.list and exits silently without it,
# so the live user "user" (password "live") was never created and
# LightDM autologin had no account to log in. sudo is also only a
# Recommends of live-config; it is repeated here (and in
# base.list.chroot, because the installed system needs it too).
# 0600-live-session-check.hook.chroot fails the build if any of
# these packages is missing from the finished chroot.
live-boot
live-config
live-config-systemd
systemd-sysv
user-setup
sudo
GENERATED_LIST_LIVE_SESSION

write_file "config/package-lists/base.list.chroot" "0644" <<'GENERATED_LIST_BASE'
# Base system essentials. The live-session packages are named
# explicitly in live-session.list.chroot; nothing here relies on
# the live.list.chroot that lb config generates.
linux-image-amd64
initramfs-tools
sudo
ca-certificates
curl
gnupg
locales
console-setup
keyboard-configuration
tzdata
dbus
dbus-x11
polkitd
pkexec
policykit-1-gnome
systemd-timesyncd
udev
acpi
upower
udisks2
gvfs
gvfs-backends
at-spi2-core
xdg-user-dirs
xdg-utils
desktop-file-utils
shared-mime-info
hicolor-icon-theme
fonts-dejavu-core
fonts-liberation2
fonts-noto-core
bash-completion
less
file
pciutils
usbutils
iputils-ping
GENERATED_LIST_BASE

write_file "config/package-lists/boot.list.chroot" "0644" <<'GENERATED_LIST_BOOT'
# Boot and dual-boot packages for the INSTALLED system. The live ISO
# itself boots BIOS via syslinux and UEFI via grub-efi (auto/config);
# the installed system always uses GRUB. grub-pc (the package) is
# deliberately not listed: it conflicts with grub-efi-amd64, and
# Calamares runs grub-install itself, which only needs grub-pc-bin
# modules for BIOS targets and grub-efi-amd64 for UEFI targets.
# Listing these explicitly also marks them manual in APT, so the
# Calamares packages module autoremove cannot remove os-prober.
grub-efi-amd64
grub-pc-bin
grub-efi-amd64-signed
shim-signed
os-prober
ntfs-3g
efibootmgr
dosfstools
GENERATED_LIST_BOOT

write_file "config/package-lists/calamares.list.chroot" "0644" <<'GENERATED_LIST_CALAMARES'
# Installer and the filesystem tools Calamares may need for the
# filesystems offered in partition.conf (ext4, btrfs, xfs) and for
# optional LUKS automated partitioning. squashfs-tools and
# btrfs-progs are Recommends of calamares, named explicitly because
# auto/config sets --apt-recommends false.
calamares
calamares-settings-debian
squashfs-tools
btrfs-progs
xfsprogs
cryptsetup
cryptsetup-initramfs
keyutils
parted
gdisk
lvm2
GENERATED_LIST_CALAMARES

write_file "config/package-lists/firmware.list.chroot" "0644" <<'GENERATED_LIST_FIRMWARE'
# Firmware and microcode. firmware-linux-nonfree only depends on
# firmware-misc-nonfree and firmware-amd-graphics, so the Wi-Fi and
# Bluetooth firmware packages are named explicitly. Microcode is a
# Recommends of firmware-linux-nonfree, named explicitly because
# --apt-recommends is false.
firmware-linux-free
firmware-linux-nonfree
firmware-iwlwifi
firmware-realtek
firmware-atheros
firmware-brcm80211
firmware-amd-graphics
firmware-misc-nonfree
firmware-sof-signed
intel-microcode
amd64-microcode
GENERATED_LIST_FIRMWARE

write_file "config/package-lists/hardware.list.chroot" "0644" <<'GENERATED_LIST_HARDWARE'
# Hardware support for 4-8 GB RAM machines with Intel HD/UHD or AMD
# Radeon integrated graphics. The Intel Xorg driver is deliberately
# omitted: the modesetting driver in xserver-xorg-core is the
# supported path for HD/UHD graphics. 32-bit Mesa/Vulkan packages are
# for Wine; live-build adds the i386 foreign architecture when it
# sees the :i386 suffixes.
zram-tools
mesa-vulkan-drivers
mesa-vulkan-drivers:i386
libgl1-mesa-dri
libgl1-mesa-dri:i386
mesa-va-drivers
intel-media-va-driver
i965-va-driver
xserver-xorg-video-amdgpu
xserver-xorg-video-ati
network-manager
network-manager-gnome
wpasupplicant
bluez
blueman
pipewire
pipewire-pulse
pipewire-alsa
wireplumber
alsa-utils
pavucontrol
GENERATED_LIST_HARDWARE

write_file "config/package-lists/desktop.list.chroot" "0644" <<'GENERATED_LIST_DESKTOP'
# XFCE4 with LightDM, assembled from individual packages. No
# task-xfce-desktop, no LibreOffice, no games, no indexers.
# Panel layout and themes are applied in Phase 3 via /etc/skel.
xserver-xorg
xinit
lightdm
lightdm-gtk-greeter
xfce4-session
xfce4-panel
xfwm4
xfdesktop4
xfce4-settings
xfconf
thunar
thunar-volman
xfce4-terminal
mousepad
ristretto
xarchiver
xfce4-whiskermenu-plugin
xfce4-pulseaudio-plugin
xfce4-power-manager
xfce4-notifyd
xfce4-screenshooter
xfce4-taskmanager
arc-theme
zenity
xclip
papirus-icon-theme
firefox-esr
evince
synaptic
gparted
GENERATED_LIST_DESKTOP

write_file "config/package-lists/windows.list.chroot" "0644" <<'GENERATED_LIST_WINDOWS'
# Windows software support. Bottles is NOT here: it is not an apt
# package and is installed from Flathub on first boot/login of the
# installed system (Phase 3). flatpak install must never run in the
# build chroot.
wine
wine64
wine32:i386
winetricks
flatpak
GENERATED_LIST_WINDOWS

write_file "config/package-lists/waydroid-deps.list.chroot" "0644" <<'GENERATED_LIST_WAYDROID_DEPS'
# Waydroid dependencies available from Debian. The waydroid package
# itself comes from the official Waydroid repository, added by
# config/hooks/normal/0300-waydroid-repo.hook.chroot. weston provides
# the nested Wayland compositor used under the X11 XFCE session.
weston
xwayland
lxc
iptables
sqlite3
GENERATED_LIST_WAYDROID_DEPS

write_file "config/hooks/normal/0100-grub-os-prober.hook.chroot" "0755" <<'GENERATED_HOOK_GRUB'
#!/bin/bash
# Ensure /etc/default/grub contains exactly one active
# GRUB_DISABLE_OS_PROBER=false line, so update-grub on the installed
# system probes for Windows on both UEFI and BIOS installs.
# Fails the build if the file is missing or the result is wrong.
set -euo pipefail

log() {
    printf '[hook:grub-os-prober] %s\n' "$*"
}

die() {
    printf '[hook:grub-os-prober] ERROR: %s\n' "$*" >&2
    exit 1
}

grub_default_file="${GRUB_DEFAULT_FILE:-/etc/default/grub}"

[[ -f "$grub_default_file" ]] || die "$grub_default_file does not exist; grub-common must be installed before this hook"

tmp_file="$(mktemp)"
trap 'rm -f "$tmp_file"' EXIT

# Drop every existing os-prober line, active or commented, then
# append the single active line. grep exits 1 when it outputs
# nothing, which is harmless here and only here.
grep -vE '^[[:space:]]*#?[[:space:]]*GRUB_DISABLE_OS_PROBER=' "$grub_default_file" > "$tmp_file" || [[ $? -eq 1 ]]
printf 'GRUB_DISABLE_OS_PROBER=false\n' >> "$tmp_file"
cat "$tmp_file" > "$grub_default_file"

active_count="$(grep -cE '^GRUB_DISABLE_OS_PROBER=false$' "$grub_default_file" || true)"
total_count="$(grep -cE '^[[:space:]]*#?[[:space:]]*GRUB_DISABLE_OS_PROBER=' "$grub_default_file" || true)"
[[ "$active_count" == "1" ]] || die "expected exactly 1 active GRUB_DISABLE_OS_PROBER=false line in $grub_default_file, found $active_count"
[[ "$total_count" == "1" ]] || die "expected exactly 1 GRUB_DISABLE_OS_PROBER line of any kind in $grub_default_file, found $total_count"

log "exactly one active GRUB_DISABLE_OS_PROBER=false line in $grub_default_file"
GENERATED_HOOK_GRUB

write_file "config/hooks/normal/0200-zram.hook.chroot" "0755" <<'GENERATED_HOOK_ZRAM'
#!/bin/bash
# Configure zram swap at 50% of RAM with the lz4 algorithm (the
# fastest option zram-tools documents, and supported by the bookworm
# kernel: CONFIG_CRYPTO_LZ4=m) and enable the service. The service
# is enabled, never started, in the chroot.
set -euo pipefail

log() {
    printf '[hook:zram] %s\n' "$*"
}

die() {
    printf '[hook:zram] ERROR: %s\n' "$*" >&2
    exit 1
}

zram_default_file="${ZRAM_DEFAULT_FILE:-/etc/default/zramswap}"

mkdir -p -- "$(dirname -- "$zram_default_file")"
cat > "$zram_default_file" <<'ZRAM_CONFIG'
# zram swap configuration, written by the live-build zram hook.
ALGO=lz4
PERCENT=50
PRIORITY=100
ZRAM_CONFIG

grep -qx 'ALGO=lz4' "$zram_default_file" || die "ALGO=lz4 missing from $zram_default_file"
grep -qx 'PERCENT=50' "$zram_default_file" || die "PERCENT=50 missing from $zram_default_file"
log "wrote $zram_default_file (ALGO=lz4, PERCENT=50)"

if [[ "${ZRAM_SKIP_ENABLE:-0}" == "1" ]]; then
    log "ZRAM_SKIP_ENABLE=1; not enabling zramswap.service (test mode)"
else
    systemctl enable zramswap.service
    log "enabled zramswap.service"
fi
GENERATED_HOOK_ZRAM

write_file "config/hooks/normal/0300-waydroid-repo.hook.chroot" "0755" <<'GENERATED_HOOK_WAYDROID'
#!/bin/bash
# Add the official Waydroid repository with a signed-by keyring and
# install waydroid. The signing key fingerprint is pinned: if the
# downloaded key does not match, the build fails loudly instead of
# trusting a different key. No curl-pipe-shell, no apt-key.
set -euo pipefail

log() {
    printf '[hook:waydroid-repo] %s\n' "$*"
}

die() {
    printf '[hook:waydroid-repo] ERROR: %s\n' "$*" >&2
    exit 1
}

key_url="https://repo.waydro.id/waydroid.gpg"
keyring_file="/usr/share/keyrings/waydroid.gpg"
sources_file="/etc/apt/sources.list.d/waydroid.list"
expected_fingerprint="7CE0331F71E0A238BB1002D70E406D181DCEE19C"

command -v curl >/dev/null 2>&1 || die "curl not found; base.list.chroot must install it before hooks run"
command -v gpg >/dev/null 2>&1 || die "gpg not found; base.list.chroot must install gnupg before hooks run"

tmp_key="$(mktemp)"
trap 'rm -f "$tmp_key"' EXIT

log "downloading Waydroid repository key from $key_url"
curl -fsSL "$key_url" -o "$tmp_key" || die "failed to download $key_url"

fingerprint="$(gpg --batch --show-keys --with-colons "$tmp_key" | awk -F: '$1 == "fpr" {print $10; exit}')"
[[ -n "$fingerprint" ]] || die "could not read a fingerprint from the downloaded key"
log "Waydroid repository key fingerprint: $fingerprint"
[[ "$fingerprint" == "$expected_fingerprint" ]] \
    || die "key fingerprint mismatch: expected $expected_fingerprint, got $fingerprint; refusing to trust this key"

install -m 0644 "$tmp_key" "$keyring_file"
printf 'deb [signed-by=%s] https://repo.waydro.id/ bookworm main\n' "$keyring_file" > "$sources_file"
log "wrote $sources_file"

log "running apt-get update"
if ! update_output="$(apt-get update 2>&1)"; then
    printf '%s\n' "$update_output" >&2
    die "apt-get update failed after adding the Waydroid repository"
fi
printf '%s\n' "$update_output"
if grep -qE '^(Err:|E:)' <<< "$update_output"; then
    die "apt-get update reported errors (see above)"
fi

log "installing waydroid"
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends waydroid \
    || die "failed to install waydroid from the official repository"

command -v waydroid >/dev/null 2>&1 || die "waydroid command not found after installation"

# The package postinst enables waydroid-container.service. Disable
# it again: the container must not start in the live session or on
# first boot before the Android image exists. The Phase 3 first-run
# setup enables and starts it after waydroid init succeeds.
systemctl disable waydroid-container.service
log "waydroid installed; container service disabled until first-run setup on the installed system"
GENERATED_HOOK_WAYDROID

write_file "config/hooks/normal/0400-flatpak-remote.hook.chroot" "0755" <<'GENERATED_HOOK_FLATPAK'
#!/bin/bash
# Configure the Flathub system remote. This only registers the
# remote; no flatpak application is installed in the build chroot.
set -euo pipefail

log() {
    printf '[hook:flatpak-remote] %s\n' "$*"
}

die() {
    printf '[hook:flatpak-remote] ERROR: %s\n' "$*" >&2
    exit 1
}

command -v flatpak >/dev/null 2>&1 || die "flatpak not found; windows.list.chroot must install it before hooks run"

flatpak remote-add --system --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo \
    || die "failed to add the Flathub system remote"

if ! flatpak remotes --system | grep -qx flathub; then
    die "flathub remote not present after remote-add"
fi
log "Flathub system remote configured"
GENERATED_HOOK_FLATPAK

write_file "config/hooks/normal/0500-services.hook.chroot" "0755" <<'GENERATED_HOOK_SERVICES'
#!/bin/bash
# Enable the services the desktop needs. Services are enabled,
# never started, in the chroot. waydroid-container is deliberately
# not enabled here: it is enabled by the first-run setup on the
# installed system, after the Android image exists.
set -euo pipefail

log() {
    printf '[hook:services] %s\n' "$*"
}

for service in lightdm.service NetworkManager.service bluetooth.service; do
    systemctl enable "$service"
    log "enabled $service"
done
GENERATED_HOOK_SERVICES

write_file "config/hooks/normal/0600-live-session-check.hook.chroot" "0755" <<'GENERATED_HOOK_LIVE_SESSION_CHECK'
#!/bin/bash
# Fail the build if a package the live session needs is missing
# from the finished chroot.
#
# Why this exists: auto/config sets --apt-recommends false, and
# user-setup is only a Recommends of live-config. Without it,
# live-config's 0030-user-setup component exits silently at boot,
# the live user is never created, and LightDM stops at the login
# screen rejecting user/live. That failure is invisible at build
# time unless something checks, so this hook checks the actual
# installed state in the chroot, not just the package lists.
set -euo pipefail

log() {
    printf '[hook:live-session-check] %s\n' "$*"
}

die() {
    printf '[hook:live-session-check] ERROR: %s\n' "$*" >&2
    exit 1
}

required_packages=(
    live-boot
    live-config
    live-config-systemd
    systemd-sysv
    user-setup
    sudo
    lightdm
)

missing_packages=()
for package in "${required_packages[@]}"; do
    status="$(dpkg-query -W -f='${Status}' "$package" 2>/dev/null || true)"
    if [[ "$status" == "install ok installed" ]]; then
        log "OK $package is installed"
    else
        log "MISSING $package (dpkg status: ${status:-not installed})"
        missing_packages+=("$package")
    fi
done

if (( ${#missing_packages[@]} > 0 )); then
    die "required live-session package(s) missing from the image: ${missing_packages[*]}. Check config/package-lists/live-session.list.chroot; remember --apt-recommends is false, so Recommends are not installed automatically."
fi

# The exact gate live-config's user-creation component checks at
# boot. If this file is absent, no live user is created even when
# every other package is present.
[[ -e /var/lib/dpkg/info/user-setup.list ]] \
    || die "/var/lib/dpkg/info/user-setup.list is missing; live-config would silently skip creating the live user"
[[ -x /usr/lib/live/config/0030-user-setup ]] \
    || die "/usr/lib/live/config/0030-user-setup is missing or not executable; live-config cannot create the live user"

log "all required live-session packages are installed"
GENERATED_HOOK_LIVE_SESSION_CHECK

write_file "config/includes.chroot/etc/apt/sources.list" "0644" <<'GENERATED_SOURCES_LIST'
# Debian bookworm with all archive areas this distribution uses.
# contrib and non-free are required for winetricks, microcode and
# firmware updates; do not trim this to main only.
deb http://deb.debian.org/debian bookworm main contrib non-free non-free-firmware
deb http://deb.debian.org/debian bookworm-updates main contrib non-free non-free-firmware
deb http://deb.debian.org/debian-security bookworm-security main contrib non-free non-free-firmware
GENERATED_SOURCES_LIST

write_file "config/includes.chroot/etc/modules-load.d/customos-waydroid.conf" "0644" <<'GENERATED_MODULES_LOAD'
# Waydroid needs the binder driver. The bookworm kernel builds it as
# a module (CONFIG_ANDROID_BINDER_IPC=m, binder_linux.ko) without
# binderfs, so load it explicitly at boot.
binder_linux
GENERATED_MODULES_LOAD

write_file "config/includes.chroot/etc/calamares/settings.conf" "0644" <<'GENERATED_CALAMARES_SETTINGS'
# Calamares settings, based on calamares-settings-debian
# 12.0.9-1+deb12u2 with two safety changes:
#   prompt-install: true            (explicit confirmation before
#                                    the point of no return; Debian
#                                    ships false)
#   disable-cancel-during-exec: true (cancelling mid-install can
#                                    leave a half-written system)
# The exec sequence is otherwise Debian's. Three of Debian's process
# modules run replacement scripts shipped in this tree; see
# docs/PHASE2.md for the audit that justifies each replacement.
---
modules-search: [ local, /usr/lib/calamares/modules ]
oem-setup: false
disable-cancel: false
disable-cancel-during-exec: true
quit-at-end: false
sequence:
- show:
  - welcome
  - locale
  - keyboard
  - partition
  - users
  - summary
- exec:
  - partition
  - mount
  - unpackfs
  - dpkg-unsafe-io
  - sources-media
  - machineid
  - fstab
  - locale
  - keyboard
  - localecfg
  - users
  - displaymanager
  - networkcfg
  - hwclock
  - services-systemd
  - bootloader-config
  - grubcfg
  - bootloader
  - packages
  - luksbootkeyfile
  - plymouthcfg
  - initramfscfg
  - initramfs
  - dpkg-unsafe-io-undo
  - sources-media-unmount
  - sources-final
  - umount
- show:
  - finished
branding: customos
prompt-install: true
dont-chroot: false
GENERATED_CALAMARES_SETTINGS

write_file "config/includes.chroot/etc/calamares/modules/partition.conf" "0644" <<'GENERATED_CALAMARES_PARTITION'
# Partition module configuration for calamares 3.2.61 (bookworm).
# Keys verified against the packaged partition module binary.
# Nothing is preselected: initialPartitioningChoice is none, so
# "Install alongside", "Erase disk" and "Manual partitioning" all
# require an explicit choice. Alongside is only offered by Calamares
# when it finds a shrinkable existing system and, on UEFI, an
# existing EFI System Partition; see docs/PHASE2.md.
---
efiSystemPartition: "/boot/efi"
efiSystemPartitionSize: "512MiB"
efiSystemPartitionName: "EFI"
userSwapChoices:
    - none
    - small
    - suspend
    - file
initialSwapChoice: none
defaultFileSystemType: "ext4"
availableFileSystemTypes:
    - ext4
    - btrfs
    - xfs
allowManualPartitioning: true
enableLuksAutomatedPartitioning: true
drawNestedPartitions: false
alwaysShowPartitionLabels: true
initialPartitioningChoice: none
GENERATED_CALAMARES_PARTITION

write_file "config/includes.chroot/etc/calamares/modules/bootloader.conf" "0644" <<'GENERATED_CALAMARES_BOOTLOADER'
# Bootloader module configuration, based on calamares-settings-debian.
# efiBootLoader stays "grub", not "sb-shim": in calamares 3.2.61 the
# sb-shim path never runs grub-install and passes a filesystem path
# to efibootmgr as the loader, which is broken. Debian's grub-install
# installs the signed shim and signed GRUB itself when shim-signed
# and grub-efi-amd64-signed are present, which boot.list.chroot
# guarantees. installEFIFallback stays false so an existing
# EFI/Boot/bootx64.efi fallback is never overwritten.
---
efiBootLoader: "grub"
kernel: "/vmlinuz-linux"
img: "/initramfs-linux.img"
fallback: "/initramfs-linux-fallback.img"
timeout: "10"
grubInstall: "grub-install"
grubMkconfig: "grub-mkconfig"
grubCfg: "/boot/grub/grub.cfg"
grubProbe: "grub-probe"
efiBootMgr: "efibootmgr"
installEFIFallback: false
GENERATED_CALAMARES_BOOTLOADER

write_file "config/includes.chroot/etc/calamares/modules/grubcfg.conf" "0644" <<'GENERATED_CALAMARES_GRUBCFG'
# grubcfg edits /etc/default/grub in place (overwrite: false), which
# preserves the single GRUB_DISABLE_OS_PROBER=false line written by
# the build hook. This was verified by reading the packaged
# grubcfg/main.py: it only rewrites GRUB_CMDLINE_LINUX_DEFAULT,
# GRUB_DISTRIBUTOR and GRUB_SAVEDEFAULT lines.
---
overwrite: false
keepDistributor: false
prefer_grub_d: false
kernel_params: [ "quiet" ]
GENERATED_CALAMARES_GRUBCFG

write_file "config/includes.chroot/etc/calamares/modules/packages.conf" "0644" <<'GENERATED_CALAMARES_PACKAGES'
# Remove live-only packages from the installed system. The apt
# backend purges these and runs autoremove; packages named in the
# build package lists are marked manual, so autoremove cannot take
# os-prober or the GRUB packages with it. update_db is false so
# removal works fully offline.
---
backend: apt
update_db: false
update_system: false
skip_if_no_internet: false
operations:
  - remove:
      - 'live-boot'
      - 'live-config'
      - 'live-config-systemd'
      - 'user-setup'
      - 'calamares'
      - 'calamares-settings-debian'
GENERATED_CALAMARES_PACKAGES

write_file "config/includes.chroot/etc/calamares/modules/welcome.conf" "0644" <<'GENERATED_CALAMARES_WELCOME'
# Welcome/requirements. Storage and RAM floors reflect the real
# installed size of this image, not Debian's minimal defaults.
---
showSupportUrl: true
showKnownIssuesUrl: true
showReleaseNotesUrl: true
requirements:
    requiredStorage: 20
    requiredRam: 2.0
    check:
        - storage
        - ram
        - power
        - root
    required:
        - storage
        - ram
        - root
GENERATED_CALAMARES_WELCOME

write_file "config/includes.chroot/etc/calamares/modules/users.conf" "0644" <<'GENERATED_CALAMARES_USERS'
# User creation. Groups trimmed to ones this image actually uses;
# root password stays unset, sudo is the admin path.
---
userGroup: users
defaultGroups:
    - cdrom
    - sudo
    - audio
    - dip
    - video
    - plugdev
    - netdev
    - bluetooth
autologinGroup: autologin
sudoersGroup: sudo
setRootPassword: false
GENERATED_CALAMARES_USERS

write_file "config/includes.chroot/etc/calamares/modules/displaymanager.conf" "0644" <<'GENERATED_CALAMARES_DM'
# Only LightDM is installed; say so explicitly instead of probing
# for display managers that are not in the image.
---
displaymanagers:
  - lightdm
basicSetup: false
sysconfigSetup: false
GENERATED_CALAMARES_DM

write_file "config/includes.chroot/etc/calamares/modules/finished.conf" "0644" <<'GENERATED_CALAMARES_FINISHED'
# Restart is offered but not pre-checked, so the user consciously
# removes the install media before rebooting into the new system.
---
restartNowEnabled: true
restartNowChecked: false
restartNowCommand: "systemctl -i reboot"
GENERATED_CALAMARES_FINISHED

write_file "config/includes.chroot/usr/sbin/bootloader-config" "0755" <<'GENERATED_BOOTLOADER_CONFIG'
#!/bin/bash
# Replacement for calamares-settings-debian's bootloader-config.
#
# The Debian original apt-installs grub-pc on BIOS systems (which
# needs network or install-media packages and conflicts with the
# grub-efi-amd64 already in the image) and runs update-grub before
# the grubcfg and bootloader modules. This image already contains
# every GRUB package both firmware modes need, and Calamares'
# bootloader module runs grub-install and grub-mkconfig itself.
# This script therefore installs nothing and only verifies the
# invariants the dual-boot setup depends on, failing the install
# loudly if they do not hold.
set -euo pipefail

log() {
    printf '[bootloader-config] %s\n' "$*"
}

die() {
    printf '[bootloader-config] ERROR: %s\n' "$*" >&2
    exit 1
}

target_root="$(mount | awk '$3 ~ /calamares/ && $5 == "proc" {print $3}' | sed -e 's#/proc$##' | head -n 1)"
[[ -n "$target_root" && -d "$target_root/etc" ]] \
    || die "could not locate the Calamares target root mount"

if [[ -d /sys/firmware/efi/efivars ]]; then
    log "UEFI install; GRUB EFI packages must already be in the target"
    for path in usr/sbin/grub-install usr/sbin/grub-mkconfig usr/sbin/efibootmgr \
                usr/lib/shim/shimx64.efi.signed \
                usr/lib/grub/x86_64-efi-signed/grubx64.efi.signed; do
        [[ -e "$target_root/$path" ]] || die "missing $path in target; Secure Boot install would fail"
    done
else
    log "BIOS install; GRUB PC modules must already be in the target"
    for path in usr/sbin/grub-install usr/sbin/grub-mkconfig \
                usr/lib/grub/i386-pc/modinfo.sh; do
        [[ -e "$target_root/$path" ]] || die "missing $path in target; BIOS GRUB install would fail"
    done
fi

[[ -x "$target_root/usr/bin/os-prober" ]] \
    || die "os-prober missing in target; Windows would not be detected"

grub_default_file="$target_root/etc/default/grub"
[[ -f "$grub_default_file" ]] || die "$grub_default_file missing in target"
active_count="$(grep -cE '^GRUB_DISABLE_OS_PROBER=false$' "$grub_default_file" || true)"
[[ "$active_count" == "1" ]] \
    || die "expected exactly 1 active GRUB_DISABLE_OS_PROBER=false line in $grub_default_file, found $active_count"
log "os-prober re-enable line verified in target /etc/default/grub"

# LUKS root: keep the initramfs permissions snippet the Debian
# original set. cryptsetup-initramfs is already in the image.
if mount | grep -q "^/dev/mapper/luks.* on $target_root "; then
    mkdir -p "$target_root/etc/initramfs-tools/conf.d"
    printf 'UMASK=0077\n' > "$target_root/etc/initramfs-tools/conf.d/initramfs-permissions"
    log "LUKS root detected; initramfs permissions snippet written"
fi

log "bootloader preconditions verified; grub-install runs in the bootloader module"
GENERATED_BOOTLOADER_CONFIG

write_file "config/includes.chroot/usr/sbin/sources-media" "0755" <<'GENERATED_SOURCES_MEDIA'
#!/bin/bash
# Replacement for calamares-settings-debian's sources-media.
#
# The Debian original bind-mounts the install medium as a trusted
# apt repository and runs apt-get update in the target. This image
# carries no package pool on the medium and needs no packages at
# install time, so adding a trusted=yes file repository would only
# add risk and an offline failure mode. This script is a deliberate
# no-op apart from removing a stale base.list if one exists.
set -euo pipefail

log() {
    printf '[sources-media] %s\n' "$*"
}

if [[ "${1:-}" == "-u" ]]; then
    log "nothing to unmount; install medium was never added as an apt source"
    exit 0
fi

target_root="$(mount | awk '$3 ~ /calamares/ && $5 == "proc" {print $3}' | sed -e 's#/proc$##' | head -n 1)"
if [[ -n "$target_root" && -f "$target_root/etc/apt/sources.list.d/base.list" ]]; then
    rm -f "$target_root/etc/apt/sources.list.d/base.list"
    log "removed stale base.list from target"
fi
log "install medium not added as an apt source; install needs no packages"
GENERATED_SOURCES_MEDIA

write_file "config/includes.chroot/usr/sbin/sources-final" "0755" <<'GENERATED_SOURCES_FINAL'
#!/bin/bash
# Replacement for calamares-settings-debian's sources-final.
#
# The Debian original writes sources with only main and
# non-free-firmware plus backports. That would silently cut off
# contrib and non-free updates for winetricks, microcode and
# firmware in this distribution. This version writes exactly the
# suites and areas the image was built with, and no backports.
set -euo pipefail

log() {
    printf '[sources-final] %s\n' "$*"
}

die() {
    printf '[sources-final] ERROR: %s\n' "$*" >&2
    exit 1
}

target_root="$(mount | awk '$3 ~ /calamares/ && $5 == "proc" {print $3}' | sed -e 's#/proc$##' | head -n 1)"
[[ -n "$target_root" && -d "$target_root/etc/apt" ]] \
    || die "could not locate the Calamares target root mount"

cat > "$target_root/etc/apt/sources.list" <<'SOURCES_LIST'
deb http://deb.debian.org/debian bookworm main contrib non-free non-free-firmware
deb http://deb.debian.org/debian bookworm-updates main contrib non-free non-free-firmware
deb http://deb.debian.org/debian-security bookworm-security main contrib non-free non-free-firmware
SOURCES_LIST

log "wrote target /etc/apt/sources.list with main contrib non-free non-free-firmware"
GENERATED_SOURCES_FINAL

write_file "scripts/verify-phase2.sh" "0755" <<'GENERATED_VERIFY_PHASE2'
#!/bin/bash
# Phase 2 checks: shellcheck every script and hook, verify every
# package list against bookworm candidates, unit-test the GRUB and
# zram hooks against temporary files, and assert the Calamares
# safety configuration. The chroot-stage gate itself is lb build;
# this script is the fast pre-flight that runs before it.
set -euo pipefail

log() {
    printf '[verify-phase2] %s\n' "$*"
}

die() {
    printf '[verify-phase2] ERROR: %s\n' "$*" >&2
    exit 1
}

project_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"

command -v shellcheck >/dev/null 2>&1 || die "shellcheck not found; run scripts/prepare-host.sh on Debian 12 first"

scripts=(
    generate.sh
    auto/config
    auto/build
    auto/clean
    scripts/prepare-host.sh
    scripts/check-packages.sh
    scripts/verify-phase1.sh
    scripts/verify-phase2.sh
    config/hooks/normal/0100-grub-os-prober.hook.chroot
    config/hooks/normal/0200-zram.hook.chroot
    config/hooks/normal/0300-waydroid-repo.hook.chroot
    config/hooks/normal/0400-flatpak-remote.hook.chroot
    config/hooks/normal/0500-services.hook.chroot
    config/hooks/normal/0600-live-session-check.hook.chroot
    config/includes.chroot/usr/sbin/bootloader-config
    config/includes.chroot/usr/sbin/sources-media
    config/includes.chroot/usr/sbin/sources-final
)

for script in "${scripts[@]}"; do
    [[ -f "$script" ]] || die "missing script: $script"
    [[ -x "$script" ]] || die "script is not executable: $script"
    bash -n "$script"
done
shellcheck "${scripts[@]}"
log "bash -n and shellcheck OK: ${#scripts[@]} scripts"

# No stubs or placeholders anywhere in the generated source tree.
if grep -RInE 'TO''DO|FIX''ME|add logic'' here' auto config scripts docs README.md distro.conf; then
    die "placeholder text found in the generated tree (see above)"
fi
log "no placeholder text in generated tree"

# Package lists: every name must have a bookworm candidate, and the
# whole set must resolve together without Recommends.
./scripts/check-packages.sh --no-update
log "package lists verified against bookworm candidates"

# Required live-session packages must be named in our own package
# lists. The live.list.chroot that lb config generates is excluded
# on purpose: relying on it (and on live-config's Recommends, which
# --apt-recommends false disables) is how user-setup went missing,
# leaving the live session with no user and no LightDM autologin.
# 0600-live-session-check.hook.chroot repeats this check against
# the installed chroot during lb build.
required_live_packages=(
    live-boot
    live-config
    live-config-systemd
    systemd-sysv
    user-setup
    sudo
    lightdm
)
for package in "${required_live_packages[@]}"; do
    found=0
    for list_file in config/package-lists/*.list.chroot; do
        if [[ "$list_file" == "config/package-lists/live.list.chroot" ]]; then
            continue
        fi
        if grep -qx -- "$package" "$list_file"; then
            found=1
            break
        fi
    done
    [[ "$found" == "1" ]] \
        || die "required live-session package '$package' is not named in any project package list (the generated live.list.chroot does not count)"
    log "OK required live-session package named explicitly: $package"
done

# Boot parameters: live-config needs boot=live and components, and
# nothing may switch autologin off.
grep -q -- '--bootappend-live "boot=live components"' auto/config \
    || die "auto/config must pass --bootappend-live \"boot=live components\" or live-config will not create the live user"
if grep -qE 'noautologin|nox11autologin|nottyautologin' auto/config; then
    die "auto/config disables live autologin; remove the no*autologin boot parameter"
fi
log "boot parameters enable live-config components with autologin"

# GRUB hook unit test: messy input must become exactly one active line.
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT
cat > "$tmp_dir/grub" <<'GRUB_TEST_INPUT'
GRUB_DEFAULT=0
#GRUB_DISABLE_OS_PROBER=false
GRUB_DISABLE_OS_PROBER=true
GRUB_TIMEOUT=5
GRUB_TEST_INPUT
GRUB_DEFAULT_FILE="$tmp_dir/grub" ./config/hooks/normal/0100-grub-os-prober.hook.chroot
[[ "$(grep -cE '^GRUB_DISABLE_OS_PROBER=false$' "$tmp_dir/grub")" == "1" ]] \
    || die "GRUB hook test failed: active line count is not 1"
[[ "$(grep -cE 'GRUB_DISABLE_OS_PROBER' "$tmp_dir/grub")" == "1" ]] \
    || die "GRUB hook test failed: stale os-prober lines remain"
grep -qx 'GRUB_TIMEOUT=5' "$tmp_dir/grub" || die "GRUB hook test failed: unrelated lines were lost"
# Idempotence: a second run changes nothing.
cp "$tmp_dir/grub" "$tmp_dir/grub.first"
GRUB_DEFAULT_FILE="$tmp_dir/grub" ./config/hooks/normal/0100-grub-os-prober.hook.chroot
cmp "$tmp_dir/grub" "$tmp_dir/grub.first" || die "GRUB hook is not idempotent"
log "GRUB os-prober hook unit test passed"

# zram hook unit test.
ZRAM_DEFAULT_FILE="$tmp_dir/zramswap" ZRAM_SKIP_ENABLE=1 \
    ./config/hooks/normal/0200-zram.hook.chroot
grep -qx 'ALGO=lz4' "$tmp_dir/zramswap" || die "zram hook test failed: ALGO missing"
grep -qx 'PERCENT=50' "$tmp_dir/zramswap" || die "zram hook test failed: PERCENT missing"
log "zram hook unit test passed"

# Calamares safety assertions.
assert_contains() {
    local file="$1"
    local pattern="$2"
    grep -qE -- "$pattern" "$file" || die "expected pattern '$pattern' in $file"
    log "OK $file matches $pattern"
}

assert_contains config/includes.chroot/etc/calamares/settings.conf '^prompt-install: true$'
assert_contains config/includes.chroot/etc/calamares/settings.conf '^disable-cancel-during-exec: true$'
assert_contains config/includes.chroot/etc/calamares/modules/partition.conf '^initialPartitioningChoice: none$'
assert_contains config/includes.chroot/etc/calamares/modules/partition.conf '^allowManualPartitioning: true$'
assert_contains config/includes.chroot/etc/calamares/modules/partition.conf '^efiSystemPartition: "/boot/efi"$'
assert_contains config/includes.chroot/etc/calamares/modules/bootloader.conf '^efiBootLoader: "grub"$'
assert_contains config/includes.chroot/etc/calamares/modules/bootloader.conf '^installEFIFallback: false$'
assert_contains config/includes.chroot/etc/calamares/modules/packages.conf '^update_db: false$'
assert_contains config/includes.chroot/etc/calamares/modules/packages.conf "'user-setup'"

# The replacement bootloader-config must never apt-install anything:
# offline BIOS installs depend on the image already containing GRUB.
if grep -qE 'apt-get.*install' config/includes.chroot/usr/sbin/bootloader-config; then
    die "bootloader-config replacement must not apt-install packages"
fi
log "bootloader-config replacement installs nothing at install time"

# Final apt sources must keep contrib and non-free.
assert_contains config/includes.chroot/usr/sbin/sources-final 'bookworm main contrib non-free non-free-firmware'
assert_contains config/includes.chroot/etc/apt/sources.list 'bookworm-security main contrib non-free non-free-firmware'

# Waydroid hook must pin the key fingerprint and use signed-by.
assert_contains config/hooks/normal/0300-waydroid-repo.hook.chroot 'signed-by='
assert_contains config/hooks/normal/0300-waydroid-repo.hook.chroot 'expected_fingerprint='
if grep -qE '(^|[[:space:]])apt-key[[:space:]]|curl[^|]*\|[[:space:]]*(sudo[[:space:]]+)?bash' config/hooks/normal/0300-waydroid-repo.hook.chroot; then
    die "Waydroid hook must not use apt-key or curl-pipe-shell"
fi
log "Waydroid hook uses signed-by with a pinned fingerprint"

# Kernel binder support, when a built chroot is available to check.
kernel_config=""
for candidate in chroot/boot/config-*; do
    if [[ -f "$candidate" ]]; then
        kernel_config="$candidate"
    fi
done
if [[ -n "$kernel_config" ]]; then
    grep -qx 'CONFIG_ANDROID_BINDER_IPC=m' "$kernel_config" \
        || die "binder module not enabled in $kernel_config"
    log "binder module enabled in $kernel_config (binderfs is not set in bookworm; binder_linux is loaded via modules-load.d)"
else
    log "UNVERIFIED: no built chroot kernel config present; binder check runs after lb build"
fi

log "PHASE 2 PRE-FLIGHT: PASS"
GENERATED_VERIFY_PHASE2

write_file "docs/PHASE2.md" "0644" <<'GENERATED_PHASE2_DOC'
# Phase 2: packages, hooks, Calamares configuration

## Scope

Delivered: all package lists, six chroot hooks, Calamares
configuration overrides with audited replacement scripts, zram and
firmware setup, `scripts/verify-phase2.sh`, and the GitHub Actions
workflow (delivered as the second hand-added file,
`.github/workflows/build.yml`; the generator deliberately does not
write it, so the repository contains exactly two hand-added files:
`generate.sh` and the workflow).

Not delivered yet: XFCE panel layout, Waydroid first-run launcher,
Bottles first-boot install, .exe/.msi handlers, full README, ISO
boot/install tests. Those are Phase 3. Nothing here has been
boot-tested or install-tested.

## Build environment change

The user has no local VM and builds with GitHub Actions: a
privileged `debian:bookworm` container, `bash generate.sh`, build,
upload ISO and SHA256 as artifacts, with a Run workflow button
(`workflow_dispatch`). Two consequences are handled explicitly:

- GitHub-hosted runners guarantee only 14 GB of disk in the
  documentation, whatever a given runner happens to have. The
  workflow frees preinstalled toolchains on the host before starting
  the container, prints `df -h`, and lowers the prepare-host
  free-space threshold via `CUSTOMOS_MIN_FREE_GIB` (default remains
  40 GiB). If the runner still cannot hold the build, it fails with
  the df output visible; a public repository, a larger runner, or a
  self-hosted runner are the remedies. Peak disk use is UNVERIFIED
  until the first workflow run.
- The workflow is UNVERIFIED until it has run on GitHub. It is
  written against the documented workflow syntax
  (`workflow_dispatch`, `actions/checkout`, `actions/upload-artifact`)
  and runs the same scripts verified locally in a bookworm chroot.

## Calamares audit (calamares 3.2.61-1+b1,
## calamares-settings-debian 12.0.9-1+deb12u2)

Every module in Debian's exec sequence and every script the
settings package ships was read. Findings and actions:

1. `bootloader-config` (Debian script) apt-installs `grub-pc` on
   BIOS systems. That needs network or media packages at install
   time and conflicts with the `grub-efi-amd64` already in the
   image, so an offline BIOS dual-boot install would fail. It also
   runs `update-grub` before the grubcfg/bootloader modules.
   Replaced with a verify-only script: no apt installs, checks the
   GRUB/shim/os-prober files for the firmware mode, and fails the
   install if the target does not contain exactly one active
   `GRUB_DISABLE_OS_PROBER=false` line. Calamares' bootloader module
   runs `grub-install` and `grub-mkconfig` itself.
2. `sources-final` (Debian script) writes apt sources with only
   main + non-free-firmware and adds backports, silently cutting
   off contrib/non-free updates. Replaced with a script writing
   bookworm, bookworm-updates and bookworm-security with
   `main contrib non-free non-free-firmware`, no backports.
3. `sources-media` (Debian script) bind-mounts the install medium
   as a `trusted=yes` apt repository and runs `apt-get update` in
   the target. This image has no package pool on the medium and
   needs no install-time packages. Replaced with a no-op that only
   removes a stale `base.list`.
4. `dpkg-unsafe-io` / undo: kept as Debian ships them
   (force-unsafe-io during install, removed and synced after).
5. `grubcfg` module: read `main.py`. With `overwrite: false` it
   edits `/etc/default/grub` in place and only rewrites
   `GRUB_CMDLINE_LINUX_DEFAULT`, `GRUB_DISTRIBUTOR` and
   `GRUB_SAVEDEFAULT` lines, so the os-prober line survives.
   Pinned with an explicit `grubcfg.conf`.
6. `bootloader` module: read `main.py`. The `sb-shim` path never
   runs `grub-install` and passes a filesystem path to
   `efibootmgr -l`, which is broken in 3.2.61. Kept Debian's
   `efiBootLoader: "grub"`: Debian's `grub-install` installs the
   signed shim and signed GRUB itself when `shim-signed` and
   `grub-efi-amd64-signed` are present (verified in the
   grub2-common binary's secure-boot handling and package
   contents). `installEFIFallback: false` so an existing
   `EFI/Boot/bootx64.efi` is never overwritten.
7. `packages` module: apt backend purges listed packages and runs
   autoremove. Extended Debian's removal list with `calamares`
   itself, set `update_db: false` so removal works offline.
   Packages named in the build lists are marked manual, so
   autoremove cannot remove os-prober or GRUB.
8. `partition` module: keys verified against the packaged module
   binary (`efiSystemPartition`, `initialPartitioningChoice`,
   `allowManualPartitioning`, `userSwapChoices`, and friends).
   `initialPartitioningChoice: none` preselects nothing.
9. `settings.conf`: `prompt-install` changed false to true and
   `disable-cancel-during-exec` false to true. Sequence otherwise
   Debian's.
10. `welcome`, `users`, `displaymanager`, `finished`: storage/RAM
    floors raised to match this image, groups trimmed to ones the
    image uses, display manager pinned to lightdm, restart not
    pre-checked.
11. Remaining exec modules (mount, unpackfs, machineid, fstab,
    locale, keyboard, localecfg, networkcfg, hwclock,
    services-systemd, luksbootkeyfile, plymouthcfg, initramfscfg,
    initramfs, umount) use Debian defaults. `services-systemd`
    with no configuration is a no-op; services are enabled by the
    build hook instead. Plymouth is not installed, so
    `plymouthcfg` has nothing to configure. The fstab module only
    writes partitions chosen in the partition module, so Windows
    partitions are never added automatically.
12. The live desktop icon and `install-debian` wrapper use sudo,
    pkexec and xhost; `sudo`, `polkitd`, `pkexec` and a polkit
    agent (`policykit-1-gnome`) are in the base package list.
    Branding still says Debian in Phase 2; Phase 3 replaces it.

## When "Install alongside" does not appear

Calamares only offers alongside when it can shrink an existing
system to make room. Expect it to be missing or disabled when:

- the disk has no existing operating system partition to shrink, or
  no partition table Calamares can read;
- on UEFI, no EFI System Partition exists anywhere on the system
  (the module explicitly disables alongside and replace then);
- the Windows partition is BitLocker-encrypted, hibernated, or
  dirty from Fast Startup, so it cannot be shrunk safely;
- there is too little free or shrinkable space for the required
  storage floor;
- the disk is MBR and already has four primary partitions, leaving
  no slot for a new partition;
- the installer was booted in a different firmware mode than
  Windows, so the ESP/partition layout does not match the boot mode.

Manual partitioning remains available in those cases, and erase
always requires an explicit choice because nothing is preselected.
UEFI alongside and manual installs reuse the existing ESP at
`/boot/efi` without formatting it; GRUB installs into its own
`EFI/<bootloader-id>` directory and leaves `EFI/Microsoft` intact.
That behaviour is UNVERIFIED until the Phase 3 dual-boot tests
compare ESP contents before and after on a real Windows install.

## Dual-boot hazards, documented for the README checklist

- Back up data first. Save the BitLocker recovery key, suspend
  BitLocker, disable Fast Startup, shut Windows down fully, and
  boot the installer in the same firmware mode as Windows.
- Never force-mount a hibernated or unclean NTFS volume read-write;
  nothing in this project does, and nothing runs ntfsfix
  automatically or adds Windows partitions to fstab.
- A missing or very small ESP (Windows often creates 100 MiB) can
  leave too little room for shim + GRUB alongside Microsoft's
  files; manual partitioning may need to grow it or create a
  second ESP, which some firmware handles poorly. Phase 3 tests
  must cover the small-ESP case.
- MBR disks: four primary partitions maximum. If Windows already
  uses all four, alongside cannot create a partition; converting
  to GPT or deleting a partition is a manual, destructive decision
  the installer will not make for you.

## Waydroid and kernel findings

- Repository key fingerprint, fetched from
  https://repo.waydro.id/waydroid.gpg and pinned in the hook:
  `7CE0 331F 71E0 A238 BB10 02D7 0E40 6D18 1DCE E19C`.
  The hook fails the build on any fingerprint mismatch, download
  error, apt error or install error, and prints the fingerprint.
- `waydroid` candidate in the bookworm repository at audit time:
  1.6.3, depending on lxc, python3-gbinder, pipewire-pulse or
  pulseaudio, iptables and polkitd, all satisfied by the lists.
- Bookworm kernel (linux-image-6.1.0-59-amd64 config):
  `CONFIG_ANDROID_BINDER_IPC=m` with `binder_linux.ko`,
  `CONFIG_ANDROID_BINDERFS` not set, `CONFIG_PSI=y`,
  `CONFIG_USER_NS=y`. Binder is therefore available as a module;
  `/etc/modules-load.d/customos-waydroid.conf` loads it at boot.
  Whether Waydroid runs correctly on this kernel is UNVERIFIED
  until the Phase 3 first-run test.
- `waydroid-container.service` is disabled in the image (the
  package postinst enables it; the hook disables it again). The
  Phase 3 first-run setup enables and starts it after
  `waydroid init -s GAPPS`, so the live session never starts a
  container that has no Android image.

## Live session user and autologin (fixed after first boot test)

The first built ISO booted to the LightDM login screen with no
autologin, and `user` / `live` was rejected. Cause: `user-setup`
was not in the image. It is only a Recommends of `live-config`,
`auto/config` sets `--apt-recommends false`, and no package list
named it; the generated `live.list.chroot` only covers
live-boot, live-config, live-config-systemd and systemd-sysv.
live-config's `0030-user-setup` component checks for
`/var/lib/dpkg/info/user-setup.list` and exits silently without
it, so the live user was never created and autologin had no
account to log in. Boot parameters were already correct
(`boot=live components`) and nothing disabled autologin.

Fix: `config/package-lists/live-session.list.chroot` names
live-boot, live-config, live-config-systemd, systemd-sysv,
user-setup and sudo explicitly; Calamares removes user-setup
from the installed system with the other live-only packages.
Two build checks now guard it: `verify-phase2.sh` fails if a
required live-session package is not named in a project package
list (the generated live.list.chroot does not count) or if the
boot parameters lose `boot=live components` / gain a
no-autologin flag, and
`0600-live-session-check.hook.chroot` fails `lb build` if a
required package is missing from the finished chroot.
UNVERIFIED until the rebuilt ISO is boot-tested in VirtualBox.

## zram and firmware

- `ALGO=lz4`, `PERCENT=50`, `PRIORITY=100` in
  `/etc/default/zramswap`; `zramswap.service` enabled by hook.
  lz4 is the fastest algorithm zram-tools documents and the
  bookworm kernel builds `CONFIG_CRYPTO_LZ4=m`.
- Firmware list names every package explicitly because
  `firmware-linux-nonfree` only depends on
  `firmware-misc-nonfree` and `firmware-amd-graphics`, and
  microcode is only a Recommends.

## UNVERIFIED at Phase 2

- The GitHub Actions workflow has never run. First run verifies
  runner disk, container privileges and artifact upload.
- Calamares behaviour on real disks: alongside availability, ESP
  reuse, Windows still booting, GRUB listing Windows. Phase 3
  dual-boot tests with a real Windows install; a dummy NTFS
  partition does not count.
- Waydroid actually running on the bookworm kernel, Flatpak remote
  use after install, and every installed-system behaviour.
- Wi-Fi, Bluetooth and real GPU hardware: NOT TESTED, manual
  checklist in Phase 3.
GENERATED_PHASE2_DOC


# ---------------------------------------------------------------------------
# Phase 3: XFCE layout, Waydroid and Wine/Bottles scripts, desktop
# entries, Calamares branding, build/test scripts, final README.
# ---------------------------------------------------------------------------

# Read the single DISTRO_NAME definition so generated branding and
# desktop entries follow a rename after regeneration.
# shellcheck source=/dev/null
. "$target_dir/distro.conf"
[[ -n "${DISTRO_NAME:-}" ]] || die "DISTRO_NAME is empty in distro.conf"
if [[ ! "$DISTRO_NAME" =~ ^[A-Za-z][A-Za-z0-9_-]*$ ]]; then
    die "DISTRO_NAME must match ^[A-Za-z][A-Za-z0-9_-]*\$ (got: $DISTRO_NAME)"
fi

write_file "config/includes.chroot/etc/skel/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml" "0644" <<'GENERATED_PANEL_XML'
<?xml version="1.0" encoding="UTF-8"?>
<!-- Windows-like single bottom panel: Whisker Menu, pinned launchers,
     window buttons, tray (network/bluetooth/battery icons), volume,
     clock, show desktop. Plugin names verified against the bookworm
     packages' panel plugin desktop files. Battery indication comes
     from the xfce4-power-manager tray icon inside systray; bookworm
     xfce4-power-manager ships no panel plugin of its own. -->
<channel name="xfce4-panel" version="1.0">
  <property name="configver" type="int" value="2"/>
  <property name="panels" type="array">
    <value type="int" value="1"/>
    <property name="dark-mode" type="bool" value="true"/>
    <property name="panel-1" type="empty">
      <property name="position" type="string" value="p=10;x=0;y=0"/>
      <property name="length" type="uint" value="100"/>
      <property name="position-locked" type="bool" value="true"/>
      <property name="icon-size" type="uint" value="22"/>
      <property name="size" type="uint" value="40"/>
      <property name="plugin-ids" type="array">
        <value type="int" value="1"/>
        <value type="int" value="2"/>
        <value type="int" value="3"/>
        <value type="int" value="4"/>
        <value type="int" value="5"/>
        <value type="int" value="6"/>
        <value type="int" value="7"/>
        <value type="int" value="8"/>
        <value type="int" value="9"/>
        <value type="int" value="10"/>
        <value type="int" value="11"/>
      </property>
    </property>
  </property>
  <property name="plugins" type="empty">
    <property name="plugin-1" type="string" value="whiskermenu"/>
    <property name="plugin-2" type="string" value="launcher">
      <property name="items" type="array">
        <value type="string" value="thunar.desktop"/>
      </property>
    </property>
    <property name="plugin-3" type="string" value="launcher">
      <property name="items" type="array">
        <value type="string" value="firefox-esr.desktop"/>
      </property>
    </property>
    <property name="plugin-4" type="string" value="launcher">
      <property name="items" type="array">
        <value type="string" value="xfce4-terminal.desktop"/>
      </property>
    </property>
    <property name="plugin-5" type="string" value="tasklist">
      <property name="grouping" type="uint" value="1"/>
      <property name="show-labels" type="bool" value="false"/>
    </property>
    <property name="plugin-6" type="string" value="separator">
      <property name="expand" type="bool" value="true"/>
      <property name="style" type="uint" value="0"/>
    </property>
    <property name="plugin-7" type="string" value="systray">
      <property name="square-icons" type="bool" value="true"/>
    </property>
    <property name="plugin-8" type="string" value="pulseaudio">
      <property name="enable-keyboard-shortcuts" type="bool" value="true"/>
      <property name="show-notifications" type="bool" value="true"/>
    </property>
    <property name="plugin-9" type="string" value="notification-plugin"/>
    <property name="plugin-10" type="string" value="clock">
      <property name="mode" type="uint" value="2"/>
      <property name="digital-layout" type="uint" value="3"/>
    </property>
    <property name="plugin-11" type="string" value="showdesktop"/>
  </property>
</channel>
GENERATED_PANEL_XML

write_file "config/includes.chroot/etc/skel/.config/xfce4/xfconf/xfce-perchannel-xml/xsettings.xml" "0644" <<'GENERATED_XSETTINGS_XML'
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xsettings" version="1.0">
  <property name="Net" type="empty">
    <property name="ThemeName" type="string" value="Arc-Dark"/>
    <property name="IconThemeName" type="string" value="Papirus-Dark"/>
  </property>
  <property name="Gtk" type="empty">
    <property name="FontName" type="string" value="DejaVu Sans 10"/>
    <property name="MonospaceFontName" type="string" value="DejaVu Sans Mono 10"/>
  </property>
</channel>
GENERATED_XSETTINGS_XML

write_file "config/includes.chroot/etc/skel/.config/xfce4/xfconf/xfce-perchannel-xml/xfwm4.xml" "0644" <<'GENERATED_XFWM4_XML'
<?xml version="1.0" encoding="UTF-8"?>
<!-- Lightweight compositing only. xfwm4 has no window animations
     worth claiming; none are enabled here. -->
<channel name="xfwm4" version="1.0">
  <property name="general" type="empty">
    <property name="theme" type="string" value="Default"/>
    <property name="use_compositing" type="bool" value="true"/>
    <property name="workspace_count" type="int" value="1"/>
    <property name="snap_to_border" type="bool" value="true"/>
    <property name="snap_to_windows" type="bool" value="true"/>
    <property name="title_font" type="string" value="DejaVu Sans Bold 10"/>
  </property>
</channel>
GENERATED_XFWM4_XML

write_file "config/includes.chroot/etc/skel/.config/mimeapps.list" "0644" <<'GENERATED_MIMEAPPS'
[Default Applications]
application/x-ms-dos-executable=customos-windows-program.desktop
application/x-msi=customos-windows-program.desktop
GENERATED_MIMEAPPS

write_file "config/includes.chroot/etc/skel/.config/autostart/customos-bottles-setup.desktop" "0644" <<'GENERATED_BOTTLES_AUTOSTART'
[Desktop Entry]
Type=Application
Name=Bottles setup
Comment=Install Bottles from Flathub on first login of the installed system
Exec=/usr/local/bin/customos-bottles-setup
Icon=com.usebottles.bottles
Terminal=false
X-GNOME-Autostart-enabled=true
GENERATED_BOTTLES_AUTOSTART

write_file "config/includes.chroot/etc/lightdm/lightdm-gtk-greeter.conf" "0644" <<'GENERATED_GREETER_CONF'
[greeter]
theme-name = Arc-Dark
icon-theme-name = Papirus-Dark
font-name = DejaVu Sans 11
GENERATED_GREETER_CONF

write_file "config/includes.chroot/usr/local/libexec/customos-waydroid-helper" "0755" <<'GENERATED_WAYDROID_HELPER'
#!/bin/bash
# Narrow root helper for Waydroid first-run setup. Run only through
# pkexec; accepts exactly one fixed action, never arbitrary input.
set -euo pipefail

log() {
    printf '[waydroid-helper] %s\n' "$*"
}

die() {
    printf '[waydroid-helper] ERROR: %s\n' "$*" >&2
    exit 1
}

[[ "${EUID}" -eq 0 ]] || die "must run as root (via pkexec)"
[[ $# -eq 1 ]] || die "usage: customos-waydroid-helper <load-module|init|enable-container|android-id>"

case "$1" in
    load-module)
        log "loading binder_linux kernel module"
        modprobe binder_linux
        ;;
    init)
        log "initialising Waydroid with GAPPS images (downloads Android system/vendor images)"
        waydroid init -s GAPPS
        ;;
    enable-container)
        log "enabling and starting waydroid-container.service"
        systemctl enable --now waydroid-container.service
        ;;
    android-id)
        # Method from the official Waydroid documentation for GAPPS
        # certification: read the GSF android_id inside the container.
        waydroid shell -- sh -c 'ANDROID_RUNTIME_ROOT=/apex/com.android.runtime ANDROID_DATA=/data ANDROID_TZDATA_ROOT=/apex/com.android.tzdata ANDROID_I18N_ROOT=/apex/com.android.i18n sqlite3 /data/data/com.google.android.gsf/databases/gservices.db "select value from main where name = '\''android_id'\'';"'
        ;;
    *)
        die "unknown action: $1"
        ;;
esac
GENERATED_WAYDROID_HELPER

write_file "config/includes.chroot/usr/share/polkit-1/actions/org.customos.waydroid.policy" "0644" <<'GENERATED_POLKIT_POLICY'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE policyconfig PUBLIC
 "-//freedesktop//DTD PolicyKit Policy Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/PolicyKit/1/policyconfig.dtd">
<policyconfig>
  <vendor>CustomOS</vendor>
  <action id="org.customos.waydroid.setup">
    <description>Set up Waydroid (Android apps)</description>
    <message>Authentication is required to set up Waydroid</message>
    <defaults>
      <allow_any>auth_admin</allow_any>
      <allow_inactive>auth_admin</allow_inactive>
      <allow_active>auth_admin_keep</allow_active>
    </defaults>
    <annotate key="org.freedesktop.policykit.exec.path">/usr/local/libexec/customos-waydroid-helper</annotate>
    <annotate key="org.freedesktop.policykit.exec.allow_gui">true</annotate>
  </action>
</policyconfig>
GENERATED_POLKIT_POLICY

write_file "config/includes.chroot/usr/local/bin/customos-waydroid-first-run" "0755" <<'GENERATED_WAYDROID_FIRST_RUN'
#!/bin/bash
# Waydroid first-run setup for the INSTALLED system only. Downloads
# the GAPPS Android images, starts the container and a session
# (inside Weston when the desktop is X11), reads the Google
# Services Framework android_id and walks the user through Google's
# uncertified-device registration. It never automates Google
# sign-in and never bypasses certification. Safely re-runnable;
# completion is marked only after the android_id is retrieved.
set -euo pipefail

log() {
    printf '[waydroid-first-run] %s\n' "$*"
}

state_dir="${XDG_DATA_HOME:-$HOME/.local/share}/customos"
marker_file="$state_dir/waydroid-setup-complete"
helper="/usr/local/libexec/customos-waydroid-helper"
min_free_kib=$((8 * 1024 * 1024))
weston_pid=""

cleanup() {
    if [[ -n "$weston_pid" ]] && kill -0 "$weston_pid" 2>/dev/null; then
        kill "$weston_pid" 2>/dev/null || true # session ended; weston may already be gone
    fi
}
trap cleanup EXIT

fail_gui() {
    log "ERROR: $1"
    zenity --error --title="Waydroid setup" --text="$1" --width=480 || true # dialog failure must not mask the real error
    exit 1
}

# Never run in the live session: the Android image would be lost on
# reboot and the download is several gigabytes.
if grep -qw 'boot=live' /proc/cmdline; then
    fail_gui "Waydroid setup runs on the installed system only. Install the system first, then run this setup from the installed desktop."
fi

if [[ -f "$marker_file" ]]; then
    if ! zenity --question --title="Waydroid setup" \
        --text="Waydroid setup already completed. Run it again?" --width=420; then
        log "already set up; user chose not to re-run"
        exit 0
    fi
fi

# --- Preconditions -------------------------------------------------
log "checking network"
curl -fsI --max-time 20 https://repo.waydro.id >/dev/null \
    || fail_gui "No network connection. Connect to the internet and run Waydroid setup again."

free_kib="$(df -Pk "$HOME" | awk 'NR==2 {print $4}')"
log "free disk space: ${free_kib} KiB"
if (( free_kib < min_free_kib )); then
    fail_gui "At least 8 GiB of free disk space is required for the Android images."
fi

if [[ ! -e /dev/binder ]]; then
    log "binder device missing; loading module via pkexec"
    pkexec "$helper" load-module \
        || fail_gui "Could not load the binder_linux kernel module. Waydroid cannot run without binder."
fi
[[ -e /dev/binder ]] || fail_gui "/dev/binder is still missing after loading binder_linux."

# --- Initialise and start ------------------------------------------
log "initialising Waydroid (GAPPS); this downloads several gigabytes"
if ! pkexec "$helper" init; then
    fail_gui "waydroid init failed. Check the network connection and free disk space, then run setup again."
fi

pkexec "$helper" enable-container \
    || fail_gui "Could not enable waydroid-container.service."

# X11 desktop: Waydroid needs a Wayland compositor, so run a nested
# Weston and point the session at its socket.
if [[ -z "${WAYLAND_DISPLAY:-}" ]]; then
    log "no Wayland display; starting nested Weston"
    weston --socket=customos-weston --width=1280 --height=800 &
    weston_pid=$!
    export WAYLAND_DISPLAY="customos-weston"
    sleep 2
    kill -0 "$weston_pid" 2>/dev/null \
        || fail_gui "Weston failed to start. Waydroid needs a Wayland compositor."
fi

log "starting Waydroid session"
waydroid session start &
session_pid=$!

# Wait for Android to boot far enough that the GSF database exists,
# with a hard timeout. The android_id read doubles as the boot test.
android_id=""
deadline=$((SECONDS + 300))
while (( SECONDS < deadline )); do
    if ! kill -0 "$session_pid" 2>/dev/null; then
        fail_gui "The Waydroid session stopped before Android finished booting."
    fi
    android_id="$(pkexec "$helper" android-id 2>/dev/null | tr -dc '0-9' || true)" # empty until GSF database exists
    if [[ -n "$android_id" ]]; then
        break
    fi
    sleep 10
done
[[ -n "$android_id" ]] \
    || fail_gui "Timed out waiting for Android to boot and create its Google Services Framework ID. Run setup again to retry."

log "retrieved GSF android_id"
printf '%s' "$android_id" | xclip -selection clipboard || true # clipboard is a convenience, not a requirement

mkdir -p -- "$state_dir"
printf 'completed\n' > "$marker_file"

zenity --info --title="Waydroid setup" --width=560 --text="Android is running. One manual step remains before Google Play sign-in works:

Your Google Services Framework Android ID is:

$android_id

It has been copied to the clipboard. The registration page will now open in your browser. Sign in with your Google account there, paste the ID, and register this device.

Registration can take minutes to hours to take effect. Afterwards, restart Waydroid (log out and back in, or run the Waydroid launcher again) and sign in to the Play Store inside Android.

Play Store access depends on Google. Some apps will refuse to run on an uncertified or virtualised device; that cannot be fixed here." \
    || true # user may close the dialog; setup itself succeeded

xdg-open "https://www.google.com/android/uncertified" >/dev/null 2>&1 || true # browser choice is the user's
log "setup complete"
GENERATED_WAYDROID_FIRST_RUN

write_file "config/includes.chroot/usr/local/bin/customos-waydroid" "0755" <<'GENERATED_WAYDROID_LAUNCHER'
#!/bin/bash
# Normal Waydroid launcher for later use. Sends first-time users to
# the setup flow; otherwise starts the session (nested Weston under
# X11) and shows the full Android UI.
set -euo pipefail

log() {
    printf '[waydroid] %s\n' "$*"
}

marker_file="${XDG_DATA_HOME:-$HOME/.local/share}/customos/waydroid-setup-complete"

if grep -qw 'boot=live' /proc/cmdline; then
    zenity --error --title="Waydroid" --width=480 \
        --text="Waydroid runs on the installed system only, not in the live session." || true # dialog only
    exit 1
fi

if [[ ! -f "$marker_file" ]]; then
    log "first run; starting setup"
    exec /usr/local/bin/customos-waydroid-first-run
fi

if [[ -z "${WAYLAND_DISPLAY:-}" ]]; then
    log "no Wayland display; starting nested Weston"
    weston --socket=customos-weston --width=1280 --height=800 &
    weston_pid=$!
    export WAYLAND_DISPLAY="customos-weston"
    sleep 2
    kill -0 "$weston_pid" 2>/dev/null || {
        zenity --error --title="Waydroid" --width=480 \
            --text="Weston failed to start. Waydroid needs a Wayland compositor." || true # dialog only
        exit 1
    }
fi

waydroid session start &
sleep 3
exec waydroid show-full-ui
GENERATED_WAYDROID_LAUNCHER

write_file "config/includes.chroot/usr/local/bin/customos-bottles-setup" "0755" <<'GENERATED_BOTTLES_SETUP'
#!/bin/bash
# Install Bottles from Flathub on first login of the INSTALLED
# system. Never runs in the live session and never runs at ISO
# build time. Retries across logins until it succeeds; the autostart
# entry stays in place and this script exits immediately once the
# completion marker exists. Offline logins fail visibly and retry
# next login. Flatpak downloads are resumable, so an interrupted
# install continues where it stopped.
set -euo pipefail

log() {
    printf '[bottles-setup] %s\n' "$*"
}

state_dir="${XDG_DATA_HOME:-$HOME/.local/share}/customos"
marker_file="$state_dir/bottles-setup-complete"

if grep -qw 'boot=live' /proc/cmdline; then
    log "live session; Bottles installs on the installed system only"
    exit 0
fi

if [[ -f "$marker_file" ]]; then
    log "Bottles already installed"
    exit 0
fi

if flatpak info --user com.usebottles.bottles >/dev/null 2>&1; then
    mkdir -p -- "$state_dir"
    printf 'completed\n' > "$marker_file"
    log "Bottles already present; marked complete"
    exit 0
fi

# Wait briefly for a network connection; first login often races
# NetworkManager. Give up visibly after about two minutes.
online=0
for _ in 1 2 3 4 5 6; do
    if curl -fsI --max-time 10 https://dl.flathub.org >/dev/null 2>&1; then
        online=1
        break
    fi
    log "waiting for network"
    sleep 20
done

if [[ "$online" -ne 1 ]]; then
    zenity --warning --title="Bottles setup" --width=480 \
        --text="Bottles could not be installed because there is no network connection. It will be retried automatically at your next login." \
        || true # dialog only; retry happens via autostart
    exit 1
fi

log "adding Flathub user remote if needed"
flatpak remote-add --user --if-not-exists flathub \
    https://dl.flathub.org/repo/flathub.flatpakrepo

log "installing Bottles from Flathub"
if ! flatpak install --user --noninteractive --assumeyes flathub com.usebottles.bottles; then
    zenity --error --title="Bottles setup" --width=480 \
        --text="Installing Bottles from Flathub failed. It will be retried automatically at your next login." \
        || true # dialog only; retry happens via autostart
    exit 1
fi

# Bottles needs access to the user's files to run installers stored
# in the home directory.
flatpak override --user --filesystem=home com.usebottles.bottles

mkdir -p -- "$state_dir"
printf 'completed\n' > "$marker_file"
log "Bottles installed"
zenity --info --title="Bottles setup" --width=420 \
    --text="Bottles is installed. You can now open .exe and .msi files, or launch Bottles from the menu." \
    || true # dialog only
GENERATED_BOTTLES_SETUP

write_file "config/includes.chroot/usr/local/bin/customos-run-windows-program" "0755" <<'GENERATED_EXE_WRAPPER'
#!/bin/bash
# Handler for .exe and .msi files. Always asks for confirmation
# before running a Windows executable. Uses Bottles (verified CLI:
# bottles-cli run -b <bottle> -e <path>) when Bottles is installed,
# creating a default bottle on first use, and falls back to system
# Wine otherwise. Not every Windows program works under Wine or
# Bottles; failures are reported, not hidden.
set -euo pipefail

log() {
    printf '[windows-program] %s\n' "$*"
}

program="${1:-}"
if [[ -z "$program" || ! -f "$program" ]]; then
    zenity --error --title="Windows program" --width=420 \
        --text="No Windows program file was given, or the file does not exist." || true # dialog only
    exit 1
fi
program="$(readlink -f -- "$program")"
base_name="$(basename -- "$program")"

if ! zenity --question --title="Run Windows program?" --width=520 \
    --text="Run \"$base_name\"?

Only run Windows programs from sources you trust. A Windows program can access your files while it runs."; then
    log "user cancelled"
    exit 0
fi

if flatpak info --user com.usebottles.bottles >/dev/null 2>&1; then
    log "running with Bottles"
    flatpak override --user --filesystem=home com.usebottles.bottles
    bottles_cli() {
        flatpak run --command=bottles-cli com.usebottles.bottles "$@"
    }
    if ! bottles_cli list bottles 2>/dev/null | grep -q 'CustomOS'; then
        log "creating default bottle"
        bottles_cli new --bottle-name CustomOS --environment application
    fi
    exec flatpak run --command=bottles-cli com.usebottles.bottles \
        run -b CustomOS -e "$program"
fi

log "Bottles not installed yet; falling back to system Wine"
case "${program,,}" in
    *.msi)
        exec wine msiexec /i "$program"
        ;;
    *)
        exec wine "$program"
        ;;
esac
GENERATED_EXE_WRAPPER

write_file "config/includes.chroot/usr/share/applications/customos-waydroid.desktop" "0644" <<GENERATED_WAYDROID_DESKTOP
[Desktop Entry]
Type=Application
Name=Android apps (Waydroid)
Comment=Run Android apps; first launch runs the one-time setup
Exec=/usr/local/bin/customos-waydroid
Icon=waydroid
Terminal=false
Categories=System;Emulator;
GENERATED_WAYDROID_DESKTOP

write_file "config/includes.chroot/usr/share/applications/customos-waydroid-setup.desktop" "0644" <<GENERATED_WAYDROID_SETUP_DESKTOP
[Desktop Entry]
Type=Application
Name=Set up Android apps (Waydroid)
Comment=One-time Waydroid setup on the installed system
Exec=/usr/local/bin/customos-waydroid-first-run
Icon=waydroid
Terminal=false
Categories=System;Settings;
GENERATED_WAYDROID_SETUP_DESKTOP

write_file "config/includes.chroot/usr/share/applications/customos-windows-program.desktop" "0644" <<'GENERATED_EXE_DESKTOP'
[Desktop Entry]
Type=Application
Name=Run Windows program
Comment=Run a .exe or .msi file with Bottles or Wine, after confirmation
Exec=/usr/local/bin/customos-run-windows-program %f
Icon=wine
Terminal=false
NoDisplay=true
MimeType=application/x-ms-dos-executable;application/x-msi;
Categories=System;Emulator;
GENERATED_EXE_DESKTOP

# Calamares branding. Values expand from the single DISTRO_NAME
# definition in distro.conf at generation time.
write_file "config/includes.chroot/etc/calamares/branding/customos/branding.desc" "0644" <<GENERATED_BRANDING
componentName:   customos
welcomeStyleCalamares: true
welcomeExpandingLogo: true
windowExpanding: normal
windowSize: 800px,520px
windowPlacement: center

strings:
    productName:         ${DISTRO_NAME}
    shortProductName:    ${DISTRO_NAME}
    version:             12 (bookworm)
    shortVersion:        12
    versionedName:       ${DISTRO_NAME} 12 (bookworm)
    shortVersionedName:  ${DISTRO_NAME} 12
    bootloaderEntryName: ${DISTRO_NAME}
    productUrl:          https://www.debian.org
    supportUrl:          https://www.debian.org/support
    knownIssuesUrl:      https://bugs.debian.org
    releaseNotesUrl:     https://www.debian.org/releases/bookworm/releasenotes

images:
    productLogo:         "logo.png"
    productIcon:         "logo.png"
    productWelcome:      "logo.png"

style:
   sidebarBackground:    "#263238"
   sidebarText:          "#FFFFFF"
   sidebarTextSelect:    "#4d7079"
GENERATED_BRANDING

mkdir -p -- "$target_dir/config/includes.chroot/etc/calamares/branding/customos"
printf '%s' 'iVBORw0KGgoAAAANSUhEUgAAAQAAAAEACAYAAABccqhmAAAG4ElEQVR4nO3bO4tdVRjH4TW5fAIRbyAIMsHGS0SMiIEUItoJ2gT8BDYBwcrvIBaKFjZ2EUEREUwTUCwsRLARLew0IEEMKNGkiMUE42TmzJzLPmev/f6fp0uKsDnvu36zdoaztX3y1I0GRDoy9gMA4xEACCYAEEwAIJgAQDABgGACAMEEAIIJAAQTAAgmABBMACCYAEAwAYBgAgDBBACCCQAEEwAIJgAQTAAgmABAMAGAYAIAwQQAggkABBMACCYAEEwAIJgAQDABgGACAMEEAIIJAAQTAAgmABBMACCYAEAwAYBgAgDBBACCCQAEEwAIJgAQTAAgmABAMAGAYAIAwY6N/QCs14nTZ1b+N3788uIAT0KPtrZPnrox9kOwmiEO+bLEYdoEYILGPPCHEYRpEYAJ6PnAH0YQ+iYAnZryoZ9FDPojAB2peOhnEYM+CEAHkg7+7YRgXAIwouSDfzshGIcAjMDBn00INksANsjBn58QbIYAbICDvzwhWC8BWCMHfzhCsB6+DLQmDv+wfJ7r4QYwMIu6fm4Dw3EDGJDDvxk+5+G4AQzAQo7HbWA1bgArcvjH5fNfjQCswPL1wRyW5xVgCRauX14JFuMGsCCHv2/msxgBWIDlmgZzmp8AzMlSTYt5zUcA5mCZpsncDicAh7BE02Z+BxOAA1ieGsxxNgGYwdLUYp77E4B9WJaazHUvAbiNJanNfHcTgP+xHBnM+RYBuMlSZDHvHQIAwQSg+WmQytwFwBKES59/dADSh8+O5D2IDgCkiw1AcvXZK3UfIgOQOmwOlrgXkQEAdsQFILHyzC9tP6ICkDZclpO0J1EBAHaLCUBS1Vldyr7EBADYKyIAKTVnWAl7ExEAYH/lA5BQcdan+v6UDwAwW+kAVK83m1F5j0oHADhY2QBUrjabV3WfygYAOFzJAFStNeOquFclAwDMRwAgWLkAVLym0Y9q+1UuAMD8BACClQpAtesZfaq0Z6UCACxGACCYAECwMgGo9F5G/6rsW5kAAIsTAAgmABCsRACqvI8xLRX27tjYD8D6PPfUE+35p59sV//+p129dq298+En7fIfV8Z+LDoiAEU9euLBdvrkI+31t95r165fb48/tN3OnX2pvfHO+2M/Gh0p8QrAXi+eeaZ98NkX7dr166211r794ad26fLv7ejRoyM/GT1xAyjq/rvvaj//cmnX37394ccjPQ29cgMo6siRrbEfgQkQgKJ+/e1ye+C+e/7789bWVjt39uURn4geTT4AFX4Vsw6ff/1Ne+WFZ9vxYztvec889nA7fsz7/9Cmvn/+D6Cor777vt175x3tzddebVf+/Ktd+fOv9u5Hn479WHRGAAo7f+FiO3/h4tiPQccm/woALE8AIJgAQDABgGACAMEEAIIJAAQTAAgmABBMACCYAEAwAYBgAgDBBACCTT4AP37p666MZ+r7N/kAAMsTAAgmABBMACCYAEAwAYBgJQIw9V/FME0V9q5EAIDlCAAEEwAIViYAFd7HmI4q+1YmAMDiBACCCQAEKxWAKu9l9K3SnpUKALAYAYBg5QJQ6XpGf6rtV7kAAPMTAAhWMgDVrmn0oeJelQwAMJ+yAahYa8ZTdZ/KBgA4XOkAVK02m1V5j0oHADhY+QBUrjfrV31/ygcAmC0iANUrznok7E1EAID9xQQgoeYMJ2VfYgIA7BUVgJSqs5qkPYkKQGtZw2VxafsRFwDglsgApFWe+STuRWQAWsscNrOl7kNsAIDwAKRWn92S9yA6AK1lDx/zjw9Aa5YglbkLAEQTgJv8NMhi3jsE4H8sRQZzvkUAbmM5ajPf3QRgH5akJnPdSwBmsCy1mOf+BOAAlqYGc5xNAA5heabN/A4mAHOwRNNkbocTgDlZpmkxr/kIwAIs1TSY0/wEYEGWq2/ms5it7ZOnboz9EFN14vSZsR+Bmxz85bgBrMDS9cEclicAK7J84/L5r8YrwIC8EmyOgz8MN4ABWcrN8DkPxw1gTdwGhufgD88NYE0s67B8nuvhBrABbgPLc/DXSwA2SAjm5+BvhgCMQAhmc/A3SwBGJAS3OPjjEIAOJIfAwR+XAHQkKQQOfh8EoFMVY+DQ90cAJmDKMXDo+yYAE9RzEBz4aRGAAsYMggM/bQJQ3BBxcMjrEgAI5stAEEwAIJgAQDABgGACAMEEAIIJAAQTAAgmABBMACCYAEAwAYBgAgDBBACCCQAEEwAIJgAQTAAgmABAMAGAYAIAwQQAggkABBMACCYAEEwAIJgAQDABgGACAMEEAIIJAAQTAAgmABBMACCYAEAwAYBgAgDBBACCCQAEEwAIJgAQTAAgmABAMAGAYAIAwQQAgv0LAiWK0tVMUuQAAAAASUVORK5CYII=' | base64 -d \
    > "$target_dir/config/includes.chroot/etc/calamares/branding/customos/logo.png"
chmod 0644 "$target_dir/config/includes.chroot/etc/calamares/branding/customos/logo.png"
log "wrote config/includes.chroot/etc/calamares/branding/customos/logo.png (mode 0644)"

write_file "scripts/build-iso.sh" "0755" <<'GENERATED_BUILD_ISO'
#!/bin/bash
# Final ISO build with logging. Runs each live-build stage
# explicitly so a failure names the stage that failed:
# bootstrap, chroot, binary. Produces the ISO and its SHA256.
set -euo pipefail

log() {
    printf '[build-iso] %s\n' "$*"
}

die() {
    printf '[build-iso] ERROR: %s\n' "$*" >&2
    exit 1
}

project_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"

[[ "${EUID}" -eq 0 ]] || die "must run as root (live-build needs it)"
command -v lb >/dev/null 2>&1 || die "lb not found; run scripts/prepare-host.sh first"

run_stage() {
    local stage="$1"
    shift
    log "stage: $stage"
    if ! "$@" 2>&1 | sed -E 's#(https?://)[^/@[:space:]]+@#\1[redacted]@#g' | tee -a build.log; then
        die "live-build stage FAILED: $stage (see build.log)"
    fi
    log "stage OK: $stage"
}

: > build.log
run_stage "config" lb config
run_stage "bootstrap" lb bootstrap
run_stage "chroot" lb chroot
run_stage "binary" lb binary

shopt -s nullglob
isos=(./*.iso)
shopt -u nullglob
[[ "${#isos[@]}" -eq 1 ]] || die "expected exactly one ISO, found ${#isos[@]}"

sha256sum "${isos[0]}" > "${isos[0]}.sha256"
log "built ${isos[0]}"
cat "${isos[0]}.sha256"
ls -lh "${isos[0]}"
GENERATED_BUILD_ISO

write_file "scripts/test-iso.sh" "0755" <<'GENERATED_TEST_ISO'
#!/bin/bash
# Inspect a built ISO: hybrid boot records for BIOS and UEFI, and
# SHA256 integrity. This proves the image structure only; it does
# not prove the ISO boots. Boot tests are scripts/test-qemu.sh.
set -euo pipefail

log() {
    printf '[test-iso] %s\n' "$*"
}

die() {
    printf '[test-iso] ERROR: %s\n' "$*" >&2
    exit 1
}

iso="${1:-}"
[[ -n "$iso" && -f "$iso" ]] || die "usage: scripts/test-iso.sh <image.iso>"
command -v xorriso >/dev/null 2>&1 || die "xorriso not found; run scripts/prepare-host.sh"

log "file type:"
file "$iso"

log "El Torito boot records:"
report="$(xorriso -indev "$iso" -report_el_torito plain 2>&1)"
printf '%s\n' "$report"

grep -qi 'BIOS' <<<"$report" || die "no BIOS boot record found"
grep -qi 'UEFI' <<<"$report" || die "no UEFI boot record found"
log "BIOS and UEFI boot records present"

if [[ -f "$iso.sha256" ]]; then
    log "verifying SHA256"
    sha256sum --check "$iso.sha256"
else
    log "no $iso.sha256 beside the ISO; checksum not verified"
fi

log "ISO STRUCTURE: PASS (boot behaviour NOT TESTED by this script)"
GENERATED_TEST_ISO

write_file "scripts/test-qemu.sh" "0755" <<'GENERATED_TEST_QEMU'
#!/bin/bash
# QEMU boot/install tests: SeaBIOS, OVMF, OVMF with Secure Boot.
# These are interactive: the script starts QEMU with a disposable
# disk and the operator performs the install and checks the
# checklist printed at the end. If QEMU or OVMF firmware is absent
# the result is NOT TESTED, never PASS.
set -euo pipefail

log() {
    printf '[test-qemu] %s\n' "$*"
}

die() {
    printf '[test-qemu] ERROR: %s\n' "$*" >&2
    exit 1
}

iso="${1:-}"
mode="${2:-}"
[[ -n "$iso" && -f "$iso" ]] || die "usage: scripts/test-qemu.sh <image.iso> <bios|uefi|secureboot>"

if ! command -v qemu-system-x86_64 >/dev/null 2>&1; then
    log "NOT TESTED: qemu-system-x86_64 is not installed on this host"
    exit 2
fi

work_dir="$(mktemp -d)"
disk="$work_dir/test-disk.qcow2"
qemu-img create -f qcow2 "$disk" 40G >/dev/null
log "disposable disk: $disk"

common=(
    -machine q35
    -cpu host
    -enable-kvm
    -m 4096
    -smp 2
    -drive "file=$disk,format=qcow2,if=virtio"
    -cdrom "$iso"
    -boot order=d
)

case "$mode" in
    bios)
        log "SeaBIOS live boot + install test"
        qemu-system-x86_64 "${common[@]}"
        ;;
    uefi|secureboot)
        ovmf_code=""
        ovmf_vars=""
        for candidate in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd; do
            [[ -f "$candidate" ]] && ovmf_code="$candidate" && break
        done
        for candidate in /usr/share/OVMF/OVMF_VARS_4M.fd /usr/share/OVMF/OVMF_VARS.fd; do
            [[ -f "$candidate" ]] && ovmf_vars="$candidate" && break
        done
        if [[ -z "$ovmf_code" || -z "$ovmf_vars" ]]; then
            log "NOT TESTED: OVMF firmware not found under /usr/share/OVMF"
            exit 2
        fi
        vars_copy="$work_dir/OVMF_VARS.fd"
        cp -- "$ovmf_vars" "$vars_copy"
        if [[ "$mode" == "secureboot" ]]; then
            log "OVMF Secure Boot test: enable Secure Boot in the firmware setup if it is not already on, and confirm the signed shim boots"
        else
            log "OVMF UEFI live boot + install test"
        fi
        qemu-system-x86_64 "${common[@]}" \
            -drive "if=pflash,format=raw,readonly=on,file=$ovmf_code" \
            -drive "if=pflash,format=raw,file=$vars_copy"
        ;;
    *)
        die "mode must be bios, uefi or secureboot"
        ;;
esac

cat <<'CHECKLIST'
Manual checklist for this run (record PASS/FAIL per item):
[ ] Live desktop appears; bottom panel, Whisker Menu, clock correct
[ ] Installer starts; no partitioning choice is preselected
[ ] Install completes on the disposable disk
[ ] Installed system boots without the ISO attached
[ ] zram active:  zramctl  and  swapon --show
[ ] Flathub remote present:  flatpak remotes
[ ] Bottles installed after first login (needs network)
[ ] Waydroid setup launcher present; first run needs network
[ ] Double-clicking a test .exe asks for confirmation first
Dual-boot items need a real Windows install on a disposable disk;
a dummy NTFS partition does not count as a Windows test.
CHECKLIST
GENERATED_TEST_QEMU

write_file "scripts/verify-phase3.sh" "0755" <<'GENERATED_VERIFY_PHASE3'
#!/bin/bash
# Phase 3 pre-flight: shellcheck every script, validate the XFCE
# and polkit XML, assert the safety properties of the Waydroid,
# Bottles and .exe-handler scripts, and check branding. This does
# not boot or install anything; those tests are test-iso.sh and
# test-qemu.sh against a built ISO.
set -euo pipefail

log() {
    printf '[verify-phase3] %s\n' "$*"
}

die() {
    printf '[verify-phase3] ERROR: %s\n' "$*" >&2
    exit 1
}

project_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$project_root"

command -v shellcheck >/dev/null 2>&1 || die "shellcheck not found; run scripts/prepare-host.sh"

scripts=()
while IFS= read -r script_path; do
    scripts+=("$script_path")
done <<EOF_SCRIPTS
$(find auto scripts config/hooks config/includes.chroot/usr/local/bin \
    config/includes.chroot/usr/local/libexec config/includes.chroot/usr/sbin \
    -type f \( -name '*.sh' -o -name '*.hook.chroot' -o -perm -u+x \) 2>/dev/null | sort -u)
EOF_SCRIPTS
# The generator itself is checked separately; it is not in the tree
# when generating elsewhere.
scripts+=("generate.sh")
for script in "${scripts[@]}"; do
    [[ -f "$script" ]] || continue
    bash -n "$script" || die "bash -n failed: $script"
    shellcheck "$script" || die "shellcheck failed: $script"
done
log "bash -n and shellcheck OK: ${#scripts[@]} scripts"

# XML well-formedness, using python3 when present.
if command -v python3 >/dev/null 2>&1; then
    python3 - <<'PYEOF'
import glob
import sys
import xml.etree.ElementTree as ET

files = glob.glob("config/includes.chroot/etc/skel/.config/xfce4/**/*.xml", recursive=True)
files += glob.glob("config/includes.chroot/usr/share/polkit-1/actions/*.policy")
if not files:
    sys.exit("no XML files found")
for path in files:
    ET.parse(path)
    print(f"[verify-phase3] XML OK: {path}")
PYEOF
else
    log "UNVERIFIED: python3 absent, XML not parsed"
fi

panel="config/includes.chroot/etc/skel/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml"
grep -q 'value="whiskermenu"' "$panel" || die "panel has no Whisker Menu"
grep -q 'value="tasklist"' "$panel" || die "panel has no window buttons"
grep -q 'value="showdesktop"' "$panel" || die "panel has no show-desktop"
log "panel layout assertions passed"

waydroid_first="config/includes.chroot/usr/local/bin/customos-waydroid-first-run"
grep -q "boot=live" "$waydroid_first" || die "Waydroid first-run does not refuse the live session"
grep -q "google.com/android/uncertified" "$waydroid_first" || die "Waydroid first-run lacks the uncertified registration page"
grep -q "pkexec" "$waydroid_first" || die "Waydroid first-run does not use the pkexec helper"
if grep -qE '(^|[;&|])[[:space:]]*waydroid init' "$waydroid_first"; then
    die "Waydroid init must run only through the root helper"
fi
log "Waydroid first-run assertions passed"

bottles_setup="config/includes.chroot/usr/local/bin/customos-bottles-setup"
grep -q "boot=live" "$bottles_setup" || die "Bottles setup does not skip the live session"
grep -q "com.usebottles.bottles" "$bottles_setup" || die "Bottles setup lacks the Flathub app id"
log "Bottles setup assertions passed"

exe_wrapper="config/includes.chroot/usr/local/bin/customos-run-windows-program"
grep -q "zenity --question" "$exe_wrapper" || die ".exe handler does not ask for confirmation"
grep -q "bottles-cli" "$exe_wrapper" || die ".exe handler lacks the Bottles CLI path"
log ".exe handler assertions passed"

grep -q '^branding: customos$' config/includes.chroot/etc/calamares/settings.conf \
    || die "Calamares settings do not use the customos branding"
[[ -f config/includes.chroot/etc/calamares/branding/customos/branding.desc ]] \
    || die "branding.desc missing"
[[ -f config/includes.chroot/etc/calamares/branding/customos/logo.png ]] \
    || die "branding logo missing"
log "Calamares branding assertions passed"

# Bottles must never be installed at build time.
if grep -rq 'flatpak install' config/hooks/; then
    die "a build hook runs flatpak install; Bottles is first-login only"
fi
log "no flatpak install in build hooks"

log "PHASE 3 PRE-FLIGHT: PASS"
log "UNVERIFIED until a built ISO is tested: boot (BIOS/UEFI/Secure Boot), install, dual boot with real Windows, panel rendering, Waydroid runtime, Bottles install, .exe handling, Wi-Fi, Bluetooth, real GPU"
GENERATED_VERIFY_PHASE3

write_file "docs/PHASE3.md" "0644" <<'GENERATED_PHASE3_DOC'
# Phase 3: desktop, Android, Windows software, build and tests

## What this phase adds

- XFCE bottom panel (Whisker Menu, pinned Thunar/Firefox/terminal,
  window buttons, tray, volume, notifications, clock, show
  desktop) as xfconf XML in `/etc/skel`, so the live user and the
  installed user both get it. Arc-Dark GTK theme, Papirus-Dark
  icons, LightDM greeter themed to match, xfwm4 compositing on,
  one workspace, no claimed animations.
- Waydroid first-run setup and normal launcher, installed-system
  only, with a narrow pkexec helper (four fixed actions) and a
  polkit policy. Under X11 the session runs inside nested Weston.
- Bottles installed from Flathub at first login of the installed
  system, retrying across logins, with visible offline handling.
  Never installed at ISO build time.
- `.exe`/`.msi` handler with confirmation, Bottles CLI first,
  system Wine fallback.
- Calamares branding generated from the single `DISTRO_NAME`.
- `scripts/build-iso.sh` runs `lb config`, `lb bootstrap`,
  `lb chroot` and `lb binary` as named stages and fails naming the
  stage; SHA256 is generated beside the ISO.
- `scripts/test-iso.sh` checks BIOS+UEFI boot records and the
  checksum. `scripts/test-qemu.sh` runs SeaBIOS / OVMF / OVMF
  Secure Boot sessions with a manual checklist and reports
  NOT TESTED when QEMU or OVMF is absent.

## Honest limits

- The panel XML plugin names were verified against the bookworm
  packages, but the panel has not been rendered. First live boot
  is the test.
- Battery indication relies on the xfce4-power-manager tray icon;
  bookworm ships no power-manager panel plugin.
- Waydroid on the bookworm kernel (binder module, no binderfs),
  GAPPS certification, and Play Store access are UNVERIFIED until
  first run on installed hardware or a VM. Software rendering is
  the fallback on unsupported GPUs and in VMs; expect it to be
  slow.
- Bottles CLI syntax (`bottles-cli run -b <bottle> -e <path>`,
  `new --bottle-name <name> --environment application`) follows
  current Bottles documentation; the installed Bottles version is
  whatever Flathub serves at first login, so re-check
  `flatpak run --command=bottles-cli com.usebottles.bottles --help`
  if the handler misbehaves.
- Not every Windows program works under Wine/Bottles, and some
  Android apps refuse uncertified or virtualised devices.

## Acceptance tests still owed

ISO boot records, QEMU SeaBIOS/OVMF/Secure Boot live boot and
install, dual boot beside a real Windows install (alongside and
manual, ESP compared before/after, Windows still boots, GRUB
lists Windows), installed-system checks (zram, panel, Flathub,
Bottles, Waydroid first run, .exe handler), and the manual
Wi-Fi/Bluetooth/real-GPU checklist. Until those run, they are
NOT TESTED, and the GitHub Actions build is their prerequisite.
GENERATED_PHASE3_DOC

# Copy the generator itself into the target tree when generating
# somewhere other than the directory this script lives in.
if [[ ! "$0" -ef "$target_dir/generate.sh" ]]; then
    install -m 0755 -- "$0" "$target_dir/generate.sh"
    log "wrote generate.sh (mode 0755)"
fi

log "Phase 3 tree generated in $target_dir"
log "next: sudo ./scripts/prepare-host.sh && sudo ./scripts/verify-phase1.sh && sudo ./scripts/verify-phase2.sh && sudo ./scripts/verify-phase3.sh && sudo ./scripts/build-iso.sh (on Debian 12)"
