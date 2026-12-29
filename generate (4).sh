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
DISTRO_NAME="GamerzOS"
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
# --apt-recommends is false so the KDE desktop is assembled only from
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
# GAMERZ_MIN_FREE_GIB may lower the threshold for constrained CI
# runners (the GitHub Actions workflow does this after freeing disk
# space and printing df output). Lowering it does not reduce the
# space the build actually needs; it only moves the failure later.
min_free_gib="${GAMERZ_MIN_FREE_GIB:-40}"
[[ "$min_free_gib" =~ ^[0-9]+$ ]] || die "GAMERZ_MIN_FREE_GIB must be a whole number of GiB (got: $min_free_gib)"
if (( min_free_gib < 40 )); then
    log "WARNING: free-space threshold lowered to $min_free_gib GiB by GAMERZ_MIN_FREE_GIB (default is 40 GiB)"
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
# (user creation, sudo, SDDM autologin) when told to. Losing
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
# Gamerz OS live-build project

A Debian 12 (bookworm) amd64 live/install ISO built with Debian's
live-build, designed for dual-booting alongside Windows 10/11. The
live ISO boots Legacy BIOS via syslinux and UEFI (including Secure
Boot) via GRUB with Debian's signed shim; the installed system
always uses GRUB for dual boot.

**Status: Phase 3 of 3, build and boot tests still owed.** This
tree contains the full package lists, chroot hooks, Calamares
configuration, KDE Plasma Windows 11-style taskbar, Gamerz OS
branding, Waydroid first-run setup, Bottles first-login install,
.exe/.msi handlers, Roblox via Sober (unofficial, installed
system only), CapCut web shortcut and automated checks. No ISO from it has been boot-tested or install-tested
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
   (default GamerzOS), restricted to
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
gamerz-live-build/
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
      desktop.list.chroot      [2] KDE Plasma, SDDM, themes, essentials
      windows.list.chroot      [2] Wine, winetricks, flatpak
      waydroid-deps.list.chroot [2] weston and Waydroid dependencies
    hooks/normal/
      0100-grub-os-prober.hook.chroot   [2] one GRUB_DISABLE_OS_PROBER line
      0200-zram.hook.chroot             [2] zram config + service enable
      0300-waydroid-repo.hook.chroot    [2] signed-by repo, install waydroid
      0400-flatpak-remote.hook.chroot   [2] Flathub system remote
      0500-services.hook.chroot         [2] enable NM/Bluetooth/SDDM
      0600-live-session-check.hook.chroot [2] fail if live packages missing
    includes.chroot/
      etc/calamares/           [2] Calamares overrides (audited)
      etc/skel/                [3] KDE taskbar and desktop defaults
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
| KDE Plasma + SDDM from individual packages, no task package | desktop list; `--apt-recommends false` from Phase 1 | 2 |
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
# SDDM autologin had no account to log in. sudo is also only a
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
firmware-libertas
firmware-ti-connectivity
firmware-zd1211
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
# KDE Plasma (bookworm Plasma 5.27) with SDDM, assembled from
# individual packages for a 4 GB RAM machine. No task-kde-desktop,
# no LibreOffice, no games, no indexers (baloo is not listed).
# Windows 11-style layout is applied in Phase 3 via /etc/skel and a
# first-login panel script. One Settings app: systemsettings.
# Discover is the software centre, with the Flathub backend.
xserver-xorg
xinit
sddm
sddm-theme-breeze
plasma-desktop
plasma-workspace
kwin-x11
systemsettings
dolphin
dolphin-plugins
kio-extras
konsole
kate
ark
gwenview
kde-spectacle
plasma-discover
plasma-discover-backend-flatpak
plasma-nm
plasma-pa
bluedevil
powerdevil
kscreen
polkit-kde-agent-1
breeze
breeze-icon-theme
papirus-icon-theme
kde-config-gtk-style
xdg-desktop-portal-kde
kwalletmanager
kinfocenter
plasma-systemmonitor
plasma-widgets-addons
accountsservice
libpam-kwallet5
fonts-inter
chromium
zenity
xclip
mesa-utils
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
# the nested Wayland compositor used under the X11 Plasma session.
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

write_file "config/hooks/normal/0350-google-chrome.hook.chroot" "0755" <<'GENERATED_HOOK_CHROME'
#!/bin/bash
# Install Google Chrome (google-chrome-stable) from Google's own
# signed APT repository, alongside Chromium. The signing key
# fingerprint is pinned: if the downloaded key does not match,
# the build fails loudly instead of trusting a different key.
# No curl-pipe-shell, no apt-key. Chrome is proprietary Google
# software; it is included at the project owner's request.
set -euo pipefail

log() {
    printf '[hook:google-chrome] %s\n' "$*"
}

die() {
    printf '[hook:google-chrome] ERROR: %s\n' "$*" >&2
    exit 1
}

key_url="https://dl.google.com/linux/linux_signing_key.pub"
keyring_file="/usr/share/keyrings/google-chrome.gpg"
sources_file="/etc/apt/sources.list.d/google-chrome.sources"
expected_fingerprint="EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796"

command -v curl >/dev/null 2>&1 || die "curl not found; base.list.chroot must install it before hooks run"
command -v gpg >/dev/null 2>&1 || die "gpg not found; base.list.chroot must install gnupg before hooks run"

tmp_key="$(mktemp)"
tmp_keyring="$(mktemp)"
trap 'rm -f "$tmp_key" "$tmp_keyring"' EXIT

log "downloading Google repository key from $key_url"
curl -fsSL "$key_url" -o "$tmp_key" || die "failed to download $key_url"

fingerprint="$(gpg --batch --show-keys --with-colons "$tmp_key" | awk -F: '$1 == "fpr" {print $10; exit}')"
[[ -n "$fingerprint" ]] || die "could not read a fingerprint from the downloaded key"
log "Google repository key fingerprint: $fingerprint"
[[ "$fingerprint" == "$expected_fingerprint" ]] \
    || die "key fingerprint mismatch: expected $expected_fingerprint, got $fingerprint; refusing to trust this key"

gpg --batch --yes --dearmor -o "$tmp_keyring" "$tmp_key" \
    || die "failed to dearmor the Google repository key"
install -m 0644 "$tmp_keyring" "$keyring_file"
cat > "$sources_file" <<EOF_SOURCES
Types: deb
URIs: https://dl.google.com/linux/chrome-stable/deb/
Suites: stable
Components: main
Architectures: amd64
Signed-By: $keyring_file
EOF_SOURCES
log "wrote $sources_file"

log "running apt-get update"
if ! update_output="$(apt-get update 2>&1)"; then
    printf '%s\n' "$update_output" >&2
    die "apt-get update failed after adding the Google Chrome repository"
fi
printf '%s\n' "$update_output"
if grep -qE '^(Err:|E:)' <<< "$update_output"; then
    die "apt-get update reported errors (see above)"
fi

log "installing google-chrome-stable"
DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends google-chrome-stable \
    || die "failed to install google-chrome-stable from Google's repository"

command -v google-chrome >/dev/null 2>&1 || die "google-chrome command not found after installation"
log "Google Chrome installed"
GENERATED_HOOK_CHROME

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

for service in sddm.service NetworkManager.service bluetooth.service; do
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
# the live user is never created, and SDDM stops at the login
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
    sddm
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

write_file "config/includes.chroot/etc/modules-load.d/gamerz-waydroid.conf" "0644" <<'GENERATED_MODULES_LOAD'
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
branding: gamerz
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
# Only SDDM is installed; say so explicitly instead of probing
# for display managers that are not in the image.
---
displaymanagers:
  - sddm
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
    config/hooks/normal/0350-google-chrome.hook.chroot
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
# leaving the live session with no user and no SDDM autologin.
# 0600-live-session-check.hook.chroot repeats this check against
# the installed chroot during lb build.
required_live_packages=(
    live-boot
    live-config
    live-config-systemd
    systemd-sysv
    user-setup
    sudo
    sddm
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
assert_contains config/hooks/normal/0350-google-chrome.hook.chroot 'Signed-By:'
assert_contains config/hooks/normal/0350-google-chrome.hook.chroot 'expected_fingerprint='
assert_contains config/hooks/normal/0350-google-chrome.hook.chroot 'google-chrome-stable'
log "Google Chrome hook uses signed-by with a pinned fingerprint"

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

Not delivered yet: KDE taskbar layout, Waydroid first-run launcher,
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
  free-space threshold via `GAMERZ_MIN_FREE_GIB` (default remains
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
    image uses, display manager pinned to sddm, restart not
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
    pkexec and xhost; `sudo`, `polkitd`, `pkexec` and the KDE polkit
    agent (`polkit-kde-agent-1`) are in the package lists.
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
  `/etc/modules-load.d/gamerz-waydroid.conf` loads it at boot.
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
# Phase 3: KDE layout, Waydroid and Wine/Bottles scripts, desktop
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

write_file "config/includes.chroot/etc/skel/.config/kdeglobals" "0644" <<'GENERATED_KDEGLOBALS'
[General]
ColorScheme=BreezeDark
font=Inter,10,-1,5,50,0,0,0,0,0
fixed=DejaVu Sans Mono,10,-1,5,50,0,0,0,0,0
[Icons]
Theme=Papirus-Dark
[KDE]
AnimationDurationFactor=0.7
SingleClick=false
widgetStyle=Breeze
GENERATED_KDEGLOBALS

write_file "config/includes.chroot/etc/skel/.config/kwinrc" "0644" <<'GENERATED_KWINRC'
# Smooth, fast animations with light blur only. Heavy effects are
# off by default for 4 GB RAM machines. The "Animations on/off"
# menu entry toggles compositing; the first-login script also
# turns blur off when only software rendering is available.
[Compositing]
Enabled=true
Backend=OpenGL
GLCore=true
[Plugins]
blurEnabled=true
contrastEnabled=false
kwin4_effect_translucencyEnabled=false
magiclampEnabled=false
wobblywindowsEnabled=false
diminactiveEnabled=false
kwin4_effect_fadingpopupsEnabled=true
slidingpopupsEnabled=true
slideEnabled=true
[Effect-Blur]
BlurStrength=5
NoiseStrength=0
GENERATED_KWINRC

write_file "config/includes.chroot/etc/skel/.config/dolphinrc" "0644" <<'GENERATED_DOLPHINRC'
[General]
ShowFullPath=false
[MainWindow]
MenuBar=Disabled
GENERATED_DOLPHINRC

write_file "config/includes.chroot/etc/skel/.config/autostart/gamerz-first-login.desktop" "0644" <<'GENERATED_FIRST_LOGIN_AUTOSTART'
[Desktop Entry]
Type=Application
Name=Gamerz OS first-login setup
Comment=Builds the centred Windows 11-style taskbar once
Exec=/usr/local/bin/gamerz-first-login
Icon=gamerz-os
Terminal=false
X-GNOME-Autostart-enabled=true
GENERATED_FIRST_LOGIN_AUTOSTART

write_file "config/includes.chroot/usr/local/bin/gamerz-first-login" "0755" <<'GENERATED_FIRST_LOGIN'
#!/bin/bash
# First-login setup, runs once per user (live user and installed
# user both get it from /etc/skel): centred Windows 11-style
# taskbar with searchable Start menu (Kickoff), pinned apps,
# system tray, brightness and clock; Gamerz OS wallpaper; light
# blur only, and blur/animations reduced automatically when only
# software rendering is available.
set -euo pipefail

log() {
    printf '[gamerz-first-login] %s\n' "$*"
}

state_dir="${XDG_DATA_HOME:-$HOME/.local/share}/gamerz"
marker_file="$state_dir/first-login-done"
if [[ -f "$marker_file" ]]; then
    log "already done"
    exit 0
fi

# Give plasmashell a moment to be ready for scripting.
sleep 3

# Software rendering check: llvmpipe/swrast means no GPU
# acceleration, so drop blur to keep the desktop smooth.
renderer=""
if command -v glxinfo >/dev/null 2>&1; then
    renderer="$(glxinfo -B 2>/dev/null | grep -i 'OpenGL renderer' || true)"
fi
log "OpenGL renderer: ${renderer:-unknown}"
case "${renderer,,}" in
    *llvmpipe*|*swrast*|*software*)
        log "software rendering detected; disabling blur"
        kwriteconfig5 --file kwinrc --group Plugins --key blurEnabled false || true
        qdbus org.kde.KWin /KWin reconfigure >/dev/null 2>&1 || true
        ;;
esac

panel_js='
var oldPanels = panels();
for (var i = 0; i < oldPanels.length; i++) { oldPanels[i].remove(); }
var panel = new Panel;
panel.location = "bottom";
panel.height = 52;
panel.addWidget("org.kde.plasma.panelspacer");
var kickoff = panel.addWidget("org.kde.plasma.kickoff");
kickoff.currentConfigGroup = ["General"];
kickoff.writeConfig("icon", "/usr/share/pixmaps/gamerz-os.png");
var tasks = panel.addWidget("org.kde.plasma.icontasks");
tasks.currentConfigGroup = ["General"];
tasks.writeConfig("launchers", "applications:org.kde.dolphin.desktop,applications:google-chrome.desktop,applications:chromium.desktop,applications:org.kde.konsole.desktop,applications:org.kde.discover.desktop,applications:systemsettings.desktop");
panel.addWidget("org.kde.plasma.panelspacer");
panel.addWidget("org.kde.plasma.systemtray");
panel.addWidget("org.kde.plasma.brightness");
panel.addWidget("org.kde.plasma.digitalclock");
panel.addWidget("org.kde.plasma.showdesktop");
var allDesktops = desktops();
for (var j = 0; j < allDesktops.length; j++) {
    var d = allDesktops[j];
    d.wallpaperPlugin = "org.kde.image";
    d.currentConfigGroup = ["Wallpaper", "org.kde.image", "General"];
    d.writeConfig("Image", "file:///usr/share/wallpapers/GamerzOS/contents/images/1920x1080.jpg");
}
'

if qdbus org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "$panel_js" >/dev/null 2>&1; then
    mkdir -p -- "$state_dir"
    printf 'completed\n' > "$marker_file"
    log "taskbar and wallpaper configured"
else
    log "plasmashell scripting failed; will retry at next login"
    exit 1
fi
GENERATED_FIRST_LOGIN

write_file "config/includes.chroot/usr/local/bin/gamerz-animations" "0755" <<'GENERATED_ANIMATIONS'
#!/bin/bash
# Easy on/off switch for KWin animations and effects.
set -euo pipefail

current="$(kreadconfig5 --file kwinrc --group Compositing --key Enabled --default true)"
if [[ "$current" == "true" ]]; then
    kwriteconfig5 --file kwinrc --group Compositing --key Enabled false
    message="Animations and effects are now OFF. Open this again to turn them back on."
else
    kwriteconfig5 --file kwinrc --group Compositing --key Enabled true
    message="Animations and effects are now ON."
fi
qdbus org.kde.KWin /KWin reconfigure >/dev/null 2>&1 || true
zenity --info --title="Gamerz OS animations" --width=420 --text="$message" || true
GENERATED_ANIMATIONS

write_file "config/includes.chroot/etc/sddm.conf.d/gamerz.conf" "0644" <<'GENERATED_SDDM_CONF'
[Theme]
Current=breeze
CursorTheme=breeze_cursors
[General]
Numlock=on
GENERATED_SDDM_CONF

write_file "config/includes.chroot/usr/share/sddm/themes/breeze/theme.conf.user" "0644" <<'GENERATED_SDDM_THEME_USER'
[General]
background=/usr/share/wallpapers/GamerzOS/contents/images/1920x1080.jpg
GENERATED_SDDM_THEME_USER

write_file "config/includes.chroot/etc/default/grub.d/99-gamerz.cfg" "0644" <<'GENERATED_GRUB_BRANDING'
# Gamerz OS boot branding for the installed system. This does not
# touch GRUB_DISABLE_OS_PROBER, which the build hook owns.
GRUB_DISTRIBUTOR="Gamerz OS"
GRUB_BACKGROUND="/usr/share/wallpapers/GamerzOS/contents/images/1920x1080.jpg"
GENERATED_GRUB_BRANDING

write_file "config/includes.chroot/usr/share/wallpapers/GamerzOS/metadata.desktop" "0644" <<'GENERATED_WALLPAPER_METADATA'
[Desktop Entry]
Name=Gamerz OS
X-KDE-PluginInfo-Name=GamerzOS
X-KDE-PluginInfo-Author=Gamerz OS
X-KDE-PluginInfo-License=GPL
GENERATED_WALLPAPER_METADATA

# Branding images. The logo is the project owner's own Gamerz OS
# logo (name corrected to GAMERZ OS); wallpaper and boot splash
# are generated from it. No Microsoft artwork anywhere.
mkdir -p -- "$target_dir/config/includes.chroot/usr/share/pixmaps"
printf '%s' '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' | base64 -d \
    > "$target_dir/config/includes.chroot/usr/share/pixmaps/gamerz-os.png"
chmod 0644 "$target_dir/config/includes.chroot/usr/share/pixmaps/gamerz-os.png"
log "wrote config/includes.chroot/usr/share/pixmaps/gamerz-os.png (mode 0644)"

mkdir -p -- "$target_dir/config/includes.chroot/usr/share/wallpapers/GamerzOS/contents/images"
printf '%s' '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAYEBAUEBAYFBQUGBgYHCQ4JCQgICRINDQoOFRIWFhUSFBQXGiEcFxgfGRQUHScdHyIjJSUlFhwpLCgkKyEkJST/2wBDAQYGBgkICREJCREkGBQYJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCT/wAARCAQ4B4ADASIAAhEBAxEB/8QAHQABAAEEAwEAAAAAAAAAAAAAAAECAwQFBgcICf/EAF4QAQACAQICBwIHBwsSBQQBBQABAgMEEQUGBxIhMUFRYRNxCBQiUoGRoRUjMkKxwdEWN1NicnWSk7PS4RcYJDM2Q0VVVnN0gpSipLLT8ERUg5XCJTQ1Y4S08Wal4//EABoBAQEAAwEBAAAAAAAAAAAAAAABAgMEBQb/xAAvEQEAAgIBBAICAgEDBAMBAAAAAQIDERIEITFBE1EFIhQyYUJxgRUjkaEzUvCx/9oADAMBAAIRAxEAPwDzUA62oAAAAAAAUAAAAAAAAAAAAAAAAAAAAAAAAEgoAAAAAABskAAAAAAAAAAAAAAAAABQAUAAAAAAAAAAAAAAE7GyQAAAAAAAAAFAAAAAAAAAAAAAAAEgbAKAAAAoAAAIAAJ2NgAAAAAAAAAAAAABQAUAAAAAAAAAAAAAAAFAEghKRFAAABABQAAAAAAAAAAAAAATsAAAoAAAAAAAqAAAAAAAAAACdjYAAAAAAAAAAAAAAUAFAAAABOxskAAUAAAAAAAUAAAAAAABGGA4gAAAAAUAAAAAAAAAAAAAAAAAAAAAAANgNkgoAAAAAAJ2NgAAAAAAAAAAAAAAAAABQAUAAAAAAAAAAAAASCE7CQAAAAAAAAAFAAAAAAAAAAAAAAANkqAAAAAAoAAAIAAJ2AAAAAAAAAAAABQAUAAAAAAAAAAAAAAAAAFAE7AbJBFAAAFQAAAAAAAAAAAAAAA2ASAoAAAAAAAqAAAAAAAAAAAACdgAAAAAAAAAAAAUAFAAAAAABOxskAAUAAAAAAAUAAAAAAABAAGGA4gAAAUAAAAAAAAAAAAAAAAAAAAAAATsCNkgoAAAAAAJ2AAAAAAAAAAAAAAAAAABQAUAAAAAAAAAAAAATsBskAAAAAAAAAAFAAAAAAAAAAAAAAA2TsKAAAAAAoAAAIAnYEbJAAAAAAAAAAAABQAUAAAAAAAAAAAAAAAAAFAE7AbJBFAAAFQAAAAAAAAAAAAAAA2A2SAoAAAAAAAqAAAAAAAAAAAJ2BGyQAAAAAAAAAAAAUAFAAAAAEgCQUAAAAAAAAAUAAAAAAABAABOwCsIBxoAAAAAAAAAAAAAAAAAAAAAAAABskABQAAAAA2ASAAAAAAAAAAAAAAAACgAAAoAAAAAAAAAAAAAnYDZIAAAAAAAAKAAAAAAAAAAAAAAAACQUAAAAABQAAAQBOwGwAAAAAAAAAAAACgAoAAAAAAAAAAAAAAAAAKCTZIISCKAAAKgAAAAAAAAAAAAAACQNgBQAAAAAABUAAAAAAAAAAATsBsAAAAAAAAAAAAAoAKAAAAAJ2A2SAoAAAAAAAAAoAAAAAAACAGwCQFAAYQDjQAAAAAAAAAAAAAAAAAAAAAANjZKgAAAAAACdgNgAAAAAAAAAAAAAAAAFABQAAAAAAAAAAAAAAEpBCQAAAAAAAAUAAAAAAAAAAAAAAANgNkgoAAACgAAAgAACQAAAAAAAAAAAAAFABQAAAAAAAAAAAAAAAUAAE7GyUAAUAAAVAAAAAAAAAAAAAAANkgACgAAAAAACoAAAAAAAAAAAkAAAAAAAAAAAAABQAUAAAAASBskBQAAAAAABQAAAAAAAAAEATsCNkgKAAAAwgHGgAAAAAAAAAAAAAAAAAAAAnYFAAAAAAAEgAAAAAAAAAAAAAAAAAKACgAAAAAAAAAAAAAAnY2SAAAAAAAAAAoAAAAAAAAAAAAAAAnYEbJBQAAAFAAABAAA2TsAAAAAAAAAAAAAAKACgAAAAAAAAAAAAAAAoAAJ2EooAAAIAKAAAAAAAAAAAAAABsnYAAFAAAAAAAFQAAAAAAAAAANk7AAAAAAAAAAAAAACgAoAAAAJNkgACgAAAAAACgAAAAAAAIAAAkAAUAAAAABhAONAAAAAAAAAAAAAAAAADYBIKAAAAAABsnYAAAAAAAAAAAAAAAAAAUAFAAAAAAAAAAAAAABOwkAAAAAAAAABQAAAAAAAAAAAAAADZIACgAAAKAAACAACdgAAAAAAAAAAAAUAAAFAAAAAAAAAAAAAAABQBOwCQRQAABUAAAAAAAAAAAAAAAAEgKAAAAAAAAAKgAAAAAAAAAAnYAAAAAAAAAAAAFAAABQAAAATsbJAAFAAAAAAAFAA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' | base64 -d \
    > "$target_dir/config/includes.chroot/usr/share/wallpapers/GamerzOS/contents/images/1920x1080.jpg"
chmod 0644 "$target_dir/config/includes.chroot/usr/share/wallpapers/GamerzOS/contents/images/1920x1080.jpg"
log "wrote Gamerz OS wallpaper (mode 0644)"

mkdir -p -- "$target_dir/config/bootloaders/syslinux"
printf '%s' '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1xlr9u/GLFgw54ILzvzFLx7s7x+c4E7FcbJ06YJ///xHe3q68q+/+OLm3/u9v+nvHxz5u/Zh2TjnBgaGGu91z6wJl7H4sajRx8lfn0Ih2rp155/8yaf+8z+/ffHF57761WedeOKKRYvmjVfPuPzy1V/68vfuvPPB8e+RqlxNfe7RnNWFkR+xh+hsmpNypeh78BLfDMw2b97mHOc5QfPnz124cH5v7/os9TGG1q179vs/+BmAIOL5553Z09M93rckiTv5pGNfefZp+RcffPDxwcHhhQvnZUnznXc9+K53XZGNOUWRvfyyi++6a+1kflUURdd+7ye///u/0YBSAPDkk8/dcss9+4e+MLEQB4Ifg574CNVqbXBwGBHb28v5D/fM7vrA7/7qsqOWvOe9H4njZEzlL+e4VCr+67/+fw3yF/39Q7/3+3+zfv1LI2vI+7ZsRKCBsQwAy45aMoEXhXO8ZMn8hibF0FBl27ZdDWmxtcZau379hief/OYXvvC/PT1dRx+99NRTjzvvvDMuvPDMOXO6G0osr73olbfddn/rpGXTKfFV9J0IgFsRfZVyNSXoCwDGmOeef2n7jl0LF9S1Ccvl4qsvfMWjjz6VVXELhegHP/zZd6/9iQgbY35y05dedc7p431RHCdvetNrG9Kmc8894/57r81QRwRG+/e88Y2v/uSnrurvDypLCICAY5YprTXPPbfxRzfc+hvvbPRduPrqH+3e3Vca22FwMqssCHGMBcCTulk/uuG2P/qjv29rK82f3/Orv/Km973vHfnNzRvecOH/+eCvffJT/z36DEXEOfdXf/WHr7t4RO+cmT/yF5+59dZ7R17S/Vk5jz32TMMrJ5987Lx5s3fuHNvMKkncmWee1JDIbtz48vbtDQCcsaatr5Ts2dN/332P3XPPI1dd9d3ly5d8+tN/9trXjtADX7HiiLEup6LvTEHfGUm5GqOcNvL9lptDVfSdQvT1qe3WrTvXrHmo4fXf+s23zpnTnTeusdamOk0TqUExS1d351ve8tqG18vl0pw53bNnd/l/enq6urtnNSDw8mVLzz/vTG/vg3tbOUT4jW/8oGEwd9euPd/73s2jp1oPwrNv0iuwUqlu375r27adDz/81If+9JP//JkvNXzg937v1487btnokeJKpfrb733b77z/HQ2vf/7fv/mVr1x3ILlvVmN44MHHG6rQixbNu/jic8d0X2CWjo62K6+8uOH1NWse6esbyPZSfgi7oaFLRIVCVC4Xi8XCM8+89MlP/ncDh6BQiEatolacQ51u6Nuc49Tj/yqalsAASrma4Ao3DfpmCdbVV1/f8ABduXLFx/76/wJAbd/UHDGOk7PPOnXlCSv278dceeUlhDSZKxxF9v77H7vnnhFbh+uvv+W55zemGdvUPPsQ0UswFgpRsVj4l3/56iOPPJX/QHf3rN95/y83+BhWKtWLLz734x///YZNyY033v63f/uFKLKTEUWZOKw169dvvOOOBxpe/6M/etfSpQsaMFhEhoaG3/3uy84448SG1XLddT/PTiZJePXqcy688CxmHh6uJokbTa0ykalUqg3KX/0DQ26EH5QSng/1A7C1NCYn+T00LdMytfWdEfsbmAzlaq/Xr1gs3vzTu269dU3D6+/5rbd98b/+bsXRR1arteHhSqoGVRnfuRb9g/uKK1633559F73mlcuWLZmMZSwiViq1r319hMzyN77xg/z48n5EoxJWpdYghjUBG3zMAkNfX/+/ffZrDa//8i+/YeUJR2dJcK0WH3/c8s/+20fa2kZ0W++///Hf+d2/7usbqNbi9AQaz6dSqU5eSds594X//N9kJPYfc8yRX/zix1esODK7y0NDFRH57d9+60c/+oGGI9x667133bU27W1jHCfnnXfGtdf+6//+76ff+c43LVkyn1nqq6VSHRqulEvF9773yobe+TPPvHgI0jLVmDzET+MZV9vf20esUq4OC/q2ZHVhkpcYoVaLP/IX//z9674wb15P/r23v+31F68+9/bb733gwce3bt3BIj2zu0495fixEtyg17Fo0bxLL7kg/8a2bTv/6mOfrQxXR9OOarX4LW9Z/fa3vT57paen65LXnf+F//yWnQTZuFQq/PjG23/zN//cM5MHB4ceevjJ1JxA9u+yTqyEBQDX/+jW//32jR5OJvPIL5WKP/rR7Q+ufSIvxzFrVsf73vf2P/6Tf4wi6zU7P//5v2xwTPI562f++c+jQgQBYsf4tmqt9vGP/8fmzVsnMVYLxWLh9tvv/8qXv//e916Zf/3888/48Y//64Ybblu7dt3QUGXJkgUXX3zO6Gnm3t7+j3/8P1KGeTiZOI6NodWrz1m9+pydO3sfe+zZxx9/5oUXNu/ZM2CtOeqoRa973bmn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CQBYKVdTv0lXylVzoa9qTLbYMlbKVROh72G7wlYpV4q+zVBdUPQ9kPNRypWib6ug7/RaxnbaJL6glCtF30P0+FPKlaJvy6CvUq5m0jK2ir4tg75KuVL0bQL01aZvEy3jFqNcjT6IbRr0VcqVoq+mZdMVfZVypdUFRd8xDmKnGn1VY1LTsiZAX6VctdgyVo3JJkLfKbzCVtH38D+Ltemr6Dvt0Vdr+62Gvkq5moJlbA8RerRoWqboO2PQVzUmNS1rAvRVjcmZvYztVCS+ir6alh2qx59SrpoLfVVjstXQt7WqC3aGoq9qTLYc+irlStG3GdBXm76KviMBWNH3kO9nlXKl6Nsq6KtNX0XfJkDfw3QyVilXTZT4KvpqdeFQPZGUctU6aVkTo+90W8Z2BiW+ir6tWF1QytWBnI9SrhR9WwV9Z+Qytq2Hvtr0bR70VcqVom8ToK9SrloTfScEYG36KvpO4fmoxmTLoa9SrppoGSvl6oAAWNH3kKOv1vZbC32VcqXo2yrLWClXBwTASrk6gOMo5aq50Fc1JltsGWvTt4nQd/ovY6voe3gTX1DKlaLvlKKvVhcUfZsAfZtkGdspWXwzLy1T9J0x6KtNX0XfJkBf1ZhsiWVsFX1nGvpq01fRtwnQVzUmm2gZK+XqgABYKVeHHH2VctVa6Ksak62Hvkq5UvTddwCOsR80DjBEL4FePQ0NDY19C9JLoKGhoaGhoQCsoaGhoaGhAKyhoaGhoaGhAKyhoaGhoaEArKGhoaGhoaEArKGhoaGhoQCsoaGhoaGhoQCsoaGhoaGhAKyhoaGhoaGhAKyhoaGhoaEArKGhoaGhoQCsoaGhoaGhoQCsoaGhoaGhAKyhoaGhoaGhAKyhoaGhoaEArKGhoaGhoaEArKGhoaGhoQCsoaGhoaGhoQCsoaGhoaGhAKyhoaGhoaEArKGhoaGhoaEArKGhoaGhoQCsoaGhoaGhoQCsoaGhoaGhAKyhoaGhoaGhAKyhoaGhoaEArKGhoaGhoaEArKGhoaGhoQCsoaGhoaGhAKyhoaGhoaGhAKyhoaGhoaEArKGhoaGhoaEArKGhoaGhoQCsoaGhoaGhoQCsoaGhoaGhAKyhoaGhoaGhAKyhoaGhoaEArKGhoaGhoQCsoaGhoaGhoQCsoaGhoaGhAKyhoaGhoaGhAKyhoaGhoaEArKGhoaGhoaEArKGhoaGhoQCsoaGhoaGhoQCsoaGhoaGhAKyhoaGhoaEArKGhoaGhoaEArKGhoaGhoQCsoaGhoaGhoQCsoaGhoaGhAKyhoaGhoaGhAKyhoaGhoaEArKGhoaGhoaEArKGhoaGhoQCsoaGhoaGhAKyhoaGhoaGhAKyhoaGhoaEArKGhoaGhoXEw4/8H6X3mbg0bA0YAAAAASUVORK5CYII=' | base64 -d \
    > "$target_dir/config/bootloaders/syslinux/splash.png"
chmod 0644 "$target_dir/config/bootloaders/syslinux/splash.png"
log "wrote config/bootloaders/syslinux/splash.png (mode 0644)"


write_file "config/includes.chroot/etc/skel/.config/mimeapps.list" "0644" <<'GENERATED_MIMEAPPS'
[Default Applications]
application/x-ms-dos-executable=gamerz-windows-program.desktop
application/x-msi=gamerz-windows-program.desktop
GENERATED_MIMEAPPS

write_file "config/includes.chroot/etc/skel/.config/autostart/gamerz-bottles-setup.desktop" "0644" <<'GENERATED_BOTTLES_AUTOSTART'
[Desktop Entry]
Type=Application
Name=Bottles setup
Comment=Install Bottles from Flathub on first login of the installed system
Exec=/usr/local/bin/gamerz-bottles-setup
Icon=com.usebottles.bottles
Terminal=false
X-GNOME-Autostart-enabled=true
GENERATED_BOTTLES_AUTOSTART

write_file "config/includes.chroot/usr/local/libexec/gamerz-waydroid-helper" "0755" <<'GENERATED_WAYDROID_HELPER'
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
[[ $# -eq 1 ]] || die "usage: gamerz-waydroid-helper <load-module|init|enable-container|android-id>"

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

write_file "config/includes.chroot/usr/share/polkit-1/actions/org.gamerz.waydroid.policy" "0644" <<'GENERATED_POLKIT_POLICY'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE policyconfig PUBLIC
 "-//freedesktop//DTD PolicyKit Policy Configuration 1.0//EN"
 "http://www.freedesktop.org/standards/PolicyKit/1/policyconfig.dtd">
<policyconfig>
  <vendor>GamerzOS</vendor>
  <action id="org.gamerz.waydroid.setup">
    <description>Set up Waydroid (Android apps)</description>
    <message>Authentication is required to set up Waydroid</message>
    <defaults>
      <allow_any>auth_admin</allow_any>
      <allow_inactive>auth_admin</allow_inactive>
      <allow_active>auth_admin_keep</allow_active>
    </defaults>
    <annotate key="org.freedesktop.policykit.exec.path">/usr/local/libexec/gamerz-waydroid-helper</annotate>
    <annotate key="org.freedesktop.policykit.exec.allow_gui">true</annotate>
  </action>
</policyconfig>
GENERATED_POLKIT_POLICY

write_file "config/includes.chroot/usr/local/bin/gamerz-waydroid-first-run" "0755" <<'GENERATED_WAYDROID_FIRST_RUN'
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

state_dir="${XDG_DATA_HOME:-$HOME/.local/share}/gamerz"
marker_file="$state_dir/waydroid-setup-complete"
helper="/usr/local/libexec/gamerz-waydroid-helper"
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
    weston --socket=gamerz-weston --width=1280 --height=800 &
    weston_pid=$!
    export WAYLAND_DISPLAY="gamerz-weston"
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

write_file "config/includes.chroot/usr/local/bin/gamerz-waydroid" "0755" <<'GENERATED_WAYDROID_LAUNCHER'
#!/bin/bash
# Normal Waydroid launcher for later use. Sends first-time users to
# the setup flow; otherwise starts the session (nested Weston under
# X11) and shows the full Android UI.
set -euo pipefail

log() {
    printf '[waydroid] %s\n' "$*"
}

marker_file="${XDG_DATA_HOME:-$HOME/.local/share}/gamerz/waydroid-setup-complete"

if grep -qw 'boot=live' /proc/cmdline; then
    zenity --error --title="Waydroid" --width=480 \
        --text="Waydroid runs on the installed system only, not in the live session." || true # dialog only
    exit 1
fi

if [[ ! -f "$marker_file" ]]; then
    log "first run; starting setup"
    exec /usr/local/bin/gamerz-waydroid-first-run
fi

if [[ -z "${WAYLAND_DISPLAY:-}" ]]; then
    log "no Wayland display; starting nested Weston"
    weston --socket=gamerz-weston --width=1280 --height=800 &
    weston_pid=$!
    export WAYLAND_DISPLAY="gamerz-weston"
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

write_file "config/includes.chroot/usr/local/bin/gamerz-bottles-setup" "0755" <<'GENERATED_BOTTLES_SETUP'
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

state_dir="${XDG_DATA_HOME:-$HOME/.local/share}/gamerz"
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

write_file "config/includes.chroot/usr/local/bin/gamerz-run-windows-program" "0755" <<'GENERATED_EXE_WRAPPER'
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

run_with_error() {
    local description="$1"
    shift
    local log_file
    log_file="$(mktemp)"
    log "running with $description: $*"
    local status=0
    "$@" >"$log_file" 2>&1 || status=$?
    if [[ "$status" -eq 0 ]]; then
        rm -f "$log_file"
        exit 0
    fi
    local tail_text
    tail_text="$(tail -n 15 "$log_file")"
    rm -f "$log_file"
    zenity --error --title="Windows program did not run" --width=560 \
        --text="\"$base_name\" could not run with $description (exit code $status).

Not every Windows program works on Linux. Last messages:

$tail_text" || true
    exit "$status"
}

# Live session: Bottles is never installed there, so this uses
# system Wine. Installed system: Bottles when present, else Wine.
if flatpak info --user com.usebottles.bottles >/dev/null 2>&1; then
    flatpak override --user --filesystem=home com.usebottles.bottles
    bottles_cli() {
        flatpak run --command=bottles-cli com.usebottles.bottles "$@"
    }
    if ! bottles_cli list bottles 2>/dev/null | grep -q 'GamerzOS'; then
        log "creating default bottle"
        bottles_cli new --bottle-name GamerzOS --environment application
    fi
    run_with_error "Bottles" flatpak run --command=bottles-cli \
        com.usebottles.bottles run -b GamerzOS -e "$program"
fi

log "Bottles not installed; using system Wine"
case "${program,,}" in
    *.msi)
        run_with_error "Wine" wine msiexec /i "$program"
        ;;
    *)
        run_with_error "Wine" wine "$program"
        ;;
esac
GENERATED_EXE_WRAPPER

write_file "config/includes.chroot/usr/share/applications/gamerz-waydroid.desktop" "0644" <<GENERATED_WAYDROID_DESKTOP
[Desktop Entry]
Type=Application
Name=Android apps (Waydroid)
Comment=Run Android apps; first launch runs the one-time setup
Exec=/usr/local/bin/gamerz-waydroid
Icon=waydroid
Terminal=false
Categories=System;Emulator;
GENERATED_WAYDROID_DESKTOP

write_file "config/includes.chroot/usr/share/applications/gamerz-waydroid-setup.desktop" "0644" <<GENERATED_WAYDROID_SETUP_DESKTOP
[Desktop Entry]
Type=Application
Name=Set up Android apps (Waydroid)
Comment=One-time Waydroid setup on the installed system
Exec=/usr/local/bin/gamerz-waydroid-first-run
Icon=waydroid
Terminal=false
Categories=System;Settings;
GENERATED_WAYDROID_SETUP_DESKTOP

write_file "config/includes.chroot/usr/share/applications/gamerz-windows-program.desktop" "0644" <<'GENERATED_EXE_DESKTOP'
[Desktop Entry]
Type=Application
Name=Run Windows program
Comment=Run a .exe or .msi file with Bottles or Wine, after confirmation
Exec=/usr/local/bin/gamerz-run-windows-program %f
Icon=wine
Terminal=false
NoDisplay=true
MimeType=application/x-ms-dos-executable;application/x-msi;
Categories=System;Emulator;
GENERATED_EXE_DESKTOP

write_file "config/includes.chroot/usr/local/bin/gamerz-install-sober" "0755" <<'GENERATED_SOBER_INSTALLER'
#!/bin/bash
# One-click install of Sober (org.vinegarhq.Sober) from Flathub.
# Sober is an UNOFFICIAL runtime for Roblox, not made by Roblox,
# and it is not Wine. Installed system only: in the live session
# the download would be lost on reboot.
set -euo pipefail

log() {
    printf '[sober-installer] %s\n' "$*"
}

if grep -qw 'boot=live' /proc/cmdline; then
    zenity --error --title="Roblox (Sober)" --width=480 \
        --text="Roblox (Sober) installs on the installed system only, not in the live session. Install Gamerz OS first, then use this shortcut." || true
    exit 1
fi

if flatpak info --user org.vinegarhq.Sober >/dev/null 2>&1; then
    log "Sober already installed; launching"
    exec flatpak run org.vinegarhq.Sober
fi

if ! zenity --question --title="Install Roblox (Sober, unofficial)?" --width=560 \
    --text="Sober is an UNOFFICIAL way to play Roblox on Linux. It is not made by Roblox and may stop working if Roblox changes things.

Requirements: 64-bit x86-64 CPU with SSE4.1 (SSE4.2 recommended), graphics with OpenGL ES 3.0 (Vulkan 1.1 recommended), several GB free disk, internet for the download. 4 GB RAM is the minimum; 8 GB is smoother.

Install Sober from Flathub now?"; then
    log "user cancelled"
    exit 0
fi

flatpak remote-add --user --if-not-exists flathub \
    https://dl.flathub.org/repo/flathub.flatpakrepo
if ! flatpak install --user --noninteractive --assumeyes flathub org.vinegarhq.Sober; then
    zenity --error --title="Roblox (Sober)" --width=480 \
        --text="Installing Sober from Flathub failed. Check your internet connection and free disk space, then try again." || true
    exit 1
fi

zenity --info --title="Roblox (Sober)" --width=480 \
    --text="Sober is installed. It will open now; sign in with your Roblox account inside Sober. Remember: this is unofficial and not supported by Roblox." || true
exec flatpak run org.vinegarhq.Sober
GENERATED_SOBER_INSTALLER

write_file "config/includes.chroot/usr/share/applications/gamerz-roblox-sober.desktop" "0644" <<'GENERATED_SOBER_DESKTOP'
[Desktop Entry]
Type=Application
Name=Roblox (Sober, unofficial)
Comment=Install or open Roblox via Sober, an unofficial runtime (not Wine, not made by Roblox)
Exec=/usr/local/bin/gamerz-install-sober
Icon=gamerz-os
Terminal=false
Categories=Game;
GENERATED_SOBER_DESKTOP

write_file "config/includes.chroot/usr/share/applications/gamerz-capcut-web.desktop" "0644" <<'GENERATED_CAPCUT_DESKTOP'
[Desktop Entry]
Type=Application
Name=CapCut (Web)
Comment=Open CapCut web editor in Google Chrome; needs internet and a CapCut account
Exec=google-chrome --app=https://www.capcut.com/
Icon=google-chrome
Terminal=false
Categories=AudioVideo;Video;
GENERATED_CAPCUT_DESKTOP

write_file "config/includes.chroot/usr/share/applications/gamerz-wine-notepad.desktop" "0644" <<'GENERATED_WINE_NOTEPAD_DESKTOP'
[Desktop Entry]
Type=Application
Name=Wine Notepad (test)
Comment=Test that Wine works by opening Notepad
Exec=wine notepad
Icon=wine
Terminal=false
Categories=Utility;TextEditor;
GENERATED_WINE_NOTEPAD_DESKTOP

write_file "config/includes.chroot/usr/share/applications/gamerz-animations.desktop" "0644" <<'GENERATED_ANIMATIONS_DESKTOP'
[Desktop Entry]
Type=Application
Name=Animations on/off
Comment=Turn KWin animations and effects on or off
Exec=/usr/local/bin/gamerz-animations
Icon=preferences-desktop-effects
Terminal=false
Categories=Settings;
GENERATED_ANIMATIONS_DESKTOP

write_file "config/includes.chroot/etc/skel/Desktop/This-PC.desktop" "0755" <<'GENERATED_THIS_PC_DESKTOP'
[Desktop Entry]
Type=Application
Name=This PC
Comment=Open Dolphin file manager at your drives and places
Exec=dolphin places:/
Icon=computer
Terminal=false
Categories=System;FileManager;
GENERATED_THIS_PC_DESKTOP

write_file "config/includes.chroot/etc/skel/Desktop/Roblox-Sober.desktop" "0755" <<'GENERATED_ROBLOX_SHORTCUT'
[Desktop Entry]
Type=Application
Name=Roblox (Sober, unofficial)
Comment=Install or open Roblox via Sober (unofficial, installed system only)
Exec=/usr/local/bin/gamerz-install-sober
Icon=gamerz-os
Terminal=false
Categories=Game;
GENERATED_ROBLOX_SHORTCUT

write_file "config/includes.chroot/etc/skel/Desktop/CapCut-Web.desktop" "0755" <<'GENERATED_CAPCUT_SHORTCUT'
[Desktop Entry]
Type=Application
Name=CapCut (Web)
Comment=Open CapCut web editor in Google Chrome
Exec=google-chrome --app=https://www.capcut.com/
Icon=google-chrome
Terminal=false
Categories=AudioVideo;Video;
GENERATED_CAPCUT_SHORTCUT

# Calamares branding. Values expand from the single DISTRO_NAME
# definition in distro.conf at generation time.
write_file "config/includes.chroot/etc/calamares/branding/gamerz/branding.desc" "0644" <<GENERATED_BRANDING
componentName:   gamerz
welcomeStyleCalamares: true
welcomeExpandingLogo: true
windowExpanding: normal
windowSize: 800px,520px
windowPlacement: center

strings:
    productName:         Gamerz OS
    shortProductName:    Gamerz OS
    version:             12 (bookworm)
    shortVersion:        12
    versionedName:       Gamerz OS 12 (bookworm)
    shortVersionedName:  Gamerz OS 12
    bootloaderEntryName: Gamerz OS
    productUrl:          https://www.debian.org
    supportUrl:          https://www.debian.org/support
    knownIssuesUrl:      https://bugs.debian.org
    releaseNotesUrl:     https://www.debian.org/releases/bookworm/releasenotes

images:
    productLogo:         "logo.png"
    productIcon:         "logo.png"
    productWelcome:      "logo.png"

style:
   sidebarBackground:    "#111b25"
   sidebarText:          "#FFFFFF"
   sidebarTextSelect:    "#7b5cff"
GENERATED_BRANDING

mkdir -p -- "$target_dir/config/includes.chroot/etc/calamares/branding/gamerz"
printf '%s' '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' | base64 -d \
    > "$target_dir/config/includes.chroot/etc/calamares/branding/gamerz/logo.png"
chmod 0644 "$target_dir/config/includes.chroot/etc/calamares/branding/gamerz/logo.png"
log "wrote config/includes.chroot/etc/calamares/branding/gamerz/logo.png (mode 0644)"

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
[ ] Live desktop appears with no password; centred taskbar, Start menu search, tray and clock correct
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
# Phase 3 pre-flight: shellcheck every script, validate the
# polkit XML, assert the safety properties of the Waydroid,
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

files = glob.glob("config/includes.chroot/usr/share/polkit-1/actions/*.policy")
if not files:
    sys.exit("no XML files found")
for path in files:
    ET.parse(path)
    print(f"[verify-phase3] XML OK: {path}")
PYEOF
else
    log "UNVERIFIED: python3 absent, XML not parsed"
fi

first_login="config/includes.chroot/usr/local/bin/gamerz-first-login"
grep -q 'org.kde.plasma.kickoff' "$first_login" || die "first-login panel has no Kickoff Start menu"
grep -q 'org.kde.plasma.icontasks' "$first_login" || die "first-login panel has no icon task manager"
grep -q 'org.kde.plasma.systemtray' "$first_login" || die "first-login panel has no system tray"
grep -q 'org.kde.plasma.brightness' "$first_login" || die "first-login panel has no brightness control"
grep -q 'gamerz-os.png' "$first_login" || die "Start menu does not use the Gamerz OS logo"
grep -q 'llvmpipe' "$first_login" || die "first-login does not reduce effects on software rendering"
log "KDE taskbar assertions passed"

# KDE, not XFCE, and SDDM, not LightDM.
grep -qx 'plasma-desktop' config/package-lists/desktop.list.chroot \
    || die "desktop list has no plasma-desktop"
grep -qx 'sddm' config/package-lists/desktop.list.chroot \
    || die "desktop list has no sddm"
if grep -qiE '^xfce4-|^lightdm' config/package-lists/desktop.list.chroot; then
    die "desktop list still contains XFCE or LightDM packages"
fi
[[ -f config/includes.chroot/usr/share/pixmaps/gamerz-os.png ]] \
    || die "Gamerz OS logo missing from pixmaps"
[[ -f config/includes.chroot/usr/share/wallpapers/GamerzOS/contents/images/1920x1080.jpg ]] \
    || die "Gamerz OS wallpaper missing"
[[ -f config/bootloaders/syslinux/splash.png ]] \
    || die "boot splash missing"
log "KDE/SDDM/branding assertions passed"

sober="config/includes.chroot/usr/local/bin/gamerz-install-sober"
grep -q 'org.vinegarhq.Sober' "$sober" || die "Sober installer lacks the Flathub app id"
grep -q 'UNOFFICIAL' "$sober" || die "Sober installer does not label it unofficial"
grep -q 'boot=live' "$sober" || die "Sober installer does not refuse the live session"
grep -q 'capcut.com' config/includes.chroot/usr/share/applications/gamerz-capcut-web.desktop \
    || die "CapCut web shortcut missing"
grep -q 'wine notepad' config/includes.chroot/usr/share/applications/gamerz-wine-notepad.desktop \
    || die "Wine Notepad test entry missing"
log "Sober/CapCut/Wine Notepad assertions passed"

waydroid_first="config/includes.chroot/usr/local/bin/gamerz-waydroid-first-run"
grep -q "boot=live" "$waydroid_first" || die "Waydroid first-run does not refuse the live session"
grep -q "google.com/android/uncertified" "$waydroid_first" || die "Waydroid first-run lacks the uncertified registration page"
grep -q "pkexec" "$waydroid_first" || die "Waydroid first-run does not use the pkexec helper"
if grep -qE '(^|[;&|])[[:space:]]*waydroid init' "$waydroid_first"; then
    die "Waydroid init must run only through the root helper"
fi
log "Waydroid first-run assertions passed"

bottles_setup="config/includes.chroot/usr/local/bin/gamerz-bottles-setup"
grep -q "boot=live" "$bottles_setup" || die "Bottles setup does not skip the live session"
grep -q "com.usebottles.bottles" "$bottles_setup" || die "Bottles setup lacks the Flathub app id"
log "Bottles setup assertions passed"

exe_wrapper="config/includes.chroot/usr/local/bin/gamerz-run-windows-program"
grep -q "zenity --question" "$exe_wrapper" || die ".exe handler does not ask for confirmation"
grep -q "bottles-cli" "$exe_wrapper" || die ".exe handler lacks the Bottles CLI path"
log ".exe handler assertions passed"

grep -q '^branding: gamerz$' config/includes.chroot/etc/calamares/settings.conf \
    || die "Calamares settings do not use the gamerz branding"
[[ -f config/includes.chroot/etc/calamares/branding/gamerz/branding.desc ]] \
    || die "branding.desc missing"
[[ -f config/includes.chroot/etc/calamares/branding/gamerz/logo.png ]] \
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

- KDE Plasma with SDDM. A first-login script builds a centred
  Windows 11-style taskbar (searchable Kickoff Start menu with the
  Gamerz OS logo, pinned Dolphin/Chromium/Konsole/Discover/
  Settings, system tray for Wi-Fi/Bluetooth/volume/battery,
  brightness, clock, show desktop) for both the live user and
  the installed user. Breeze Dark theme, Papirus-Dark icons,
  Inter font, double-click to open, This PC desktop shortcut.
  KWin animations are fast with light blur only; heavy effects
  are off, blur turns off automatically on software rendering,
  and an "Animations on/off" menu entry is the easy switch.
- Gamerz OS branding: owner logo, generated wallpaper, SDDM
  login background, syslinux boot splash, GRUB background and
  distributor name, Calamares logo and name. No Microsoft
  artwork.
- Roblox via Sober (org.vinegarhq.Sober), one-click Flathub
  install on the installed system only, labelled unofficial
  with hardware requirements. Not Wine.
- Google Chrome is installed from Google's signed repository
  (fingerprint pinned in the build hook) alongside Chromium;
  CapCut shortcut opens CapCut web in Chrome.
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

- The taskbar is built by a Plasma scripting call at first
  login; it has not been rendered yet. First live boot is the
  test. If scripting fails it retries at the next login and the
  default Plasma panel remains usable.
- Battery, brightness, Wi-Fi, Bluetooth and volume controls
  come from Plasma tray applets with NetworkManager, BlueZ,
  PipeWire and powerdevil; real hardware is NOT TESTED.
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
