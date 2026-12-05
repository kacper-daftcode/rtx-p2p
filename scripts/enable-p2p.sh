#!/usr/bin/env bash
# enable-p2p.sh — install an rtx-p2p modprobe profile and optionally reload the NVIDIA driver.
#
# WARNING: unless --no-reload or --dry-run is passed, this kills every process
# holding /dev/nvidia*. Do not run live reloads while workloads are using GPUs.

set -euo pipefail

usage() {
    cat <<'EOF'
Usage: sudo ./scripts/enable-p2p.sh [OPTIONS]

Install an rtx-p2p modprobe drop-in to /etc/modprobe.d/nvidia-p2p.conf and
reload the NVIDIA kernel modules (unless --no-reload is set).

Profiles (choose at most one; default: minimal):
  --minimal, --rtx5090       2-key profile: RMDisableFeatureDisablement + EnableResizableBar
                             (default; tested on RTX 5090 / driver 590.x with whitelisted topology)
  --force, --595             5-key profile: adds RMForceP2PType=1;RMPcieP2PType=1;ForceP2P=0x11
                             (recommended for driver 595.x+, CNS topologies, dual-socket, ReBAR off)
  --rtx5060, --static-bar1   6-key experimental profile: adds RMForceStaticBar1=1
                             (tested on RTX 5060 Ti / GB206 on 610.x and dual RTX 5080 headless)
  --profile <name>           Explicit profile selector: minimal | force | rtx5060

Options:
  --no-reload                Write /etc/modprobe.d/nvidia-p2p.conf without killing processes or
                             reloading kernel modules (reboot to apply)
  --update-initramfs         Rebuild initramfs after writing the drop-in (Debian/Ubuntu/RHEL/Fedora)
  --dry-run                  Print actions and target config without modifying the system
  -h, --help                 Show this help message and exit
EOF
}

PROFILE="minimal"
PROFILE_SET=0
NO_RELOAD=0
UPDATE_INITRAMFS=0
DRY_RUN=0

set_profile() {
    local next="$1"
    if (( PROFILE_SET == 1 )) && [[ "${PROFILE}" != "${next}" ]]; then
        echo "error: conflicting profile flags ('${PROFILE}' vs '${next}')" >&2
        exit 2
    fi
    PROFILE="${next}"
    PROFILE_SET=1
}

while (( $# > 0 )); do
    case "$1" in
        --minimal|--rtx5090)
            set_profile "minimal"
            ;;
        --force|--595)
            set_profile "force"
            ;;
        --rtx5060|--static-bar1)
            set_profile "rtx5060"
            ;;
        --profile)
            if (( $# < 2 )); then
                echo "error: --profile requires an argument (minimal | force | rtx5060)" >&2
                exit 2
            fi
            shift
            case "$1" in
                minimal|rtx5090)     set_profile "minimal" ;;
                force|595)           set_profile "force" ;;
                rtx5060|static-bar1) set_profile "rtx5060" ;;
                *)
                    echo "error: unknown profile '$1' (expected: minimal | force | rtx5060)" >&2
                    exit 2
                    ;;
            esac
            ;;
        --no-reload)
            NO_RELOAD=1
            ;;
        --update-initramfs)
            UPDATE_INITRAMFS=1
            ;;
        --dry-run)
            DRY_RUN=1
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "error: unknown option: $1" >&2
            echo "Run '$0 --help' for usage." >&2
            exit 2
            ;;
    esac
    shift
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
DST="/etc/modprobe.d/nvidia-p2p.conf"

case "${PROFILE}" in
    minimal) SRC="${REPO_ROOT}/modprobe.d/nvidia-p2p.conf" ;;
    force)   SRC="${REPO_ROOT}/modprobe.d/nvidia-p2p-force.conf" ;;
    rtx5060) SRC="${REPO_ROOT}/modprobe.d/nvidia-p2p-rtx5060.conf" ;;
esac

if [[ ! -f "${SRC}" ]]; then
    echo "error: profile file not found: ${SRC}" >&2
    exit 1
fi

is_module_loaded() {
    local mod="$1"
    [[ -r /proc/modules ]] && awk '{print $1}' /proc/modules | grep -qx "${mod}"
}

detect_driver_major() {
    if [[ -r /proc/driver/nvidia/version ]]; then
        awk 'match($0, /[0-9]+\.[0-9]+(\.[0-9]+)?/) {
            ver = substr($0, RSTART, RLENGTH)
            split(ver, parts, ".")
            print parts[1]
            exit
        }' /proc/driver/nvidia/version
    fi
}

rebuild_initramfs() {
    if command -v update-initramfs >/dev/null 2>&1; then
        update-initramfs -u
    elif command -v dracut >/dev/null 2>&1; then
        dracut --force
    elif command -v mkinitcpio >/dev/null 2>&1; then
        mkinitcpio -P
    else
        echo "warning: no supported initramfs tool found (update-initramfs / dracut / mkinitcpio)" >&2
    fi
}

DRIVER_MAJOR="$(detect_driver_major || true)"
if [[ "${PROFILE}" == "minimal" && -n "${DRIVER_MAJOR}" && "${DRIVER_MAJOR}" =~ ^[0-9]+$ ]] && (( DRIVER_MAJOR >= 595 )); then
    echo "note: detected NVIDIA driver ${DRIVER_MAJOR}.x with 'minimal' (2-key) profile."
    echo "      On 595.x+ drivers or non-switch topologies, nvidia-smi topo -p2p may report CNS."
    echo "      If that happens, re-run with: sudo $0 --force"
    echo
fi

if (( DRY_RUN == 1 )); then
    echo "[dry-run] profile: ${PROFILE}"
    echo "[dry-run] source:  ${SRC}"
    echo "[dry-run] target:  ${DST}"
    if [[ -f "${DST}" ]] && ! cmp -s "${SRC}" "${DST}"; then
        echo "[dry-run] would back up existing ${DST} to ${DST}.bak.<timestamp>"
    fi
    echo "[dry-run] contents to install:"
    cat "${SRC}"
    if (( UPDATE_INITRAMFS == 1 )); then
        echo "[dry-run] would rebuild initramfs"
    fi
    if (( NO_RELOAD == 1 )); then
        echo "[dry-run] --no-reload set: would skip module reload (reboot required)"
    else
        echo "[dry-run] would kill /dev/nvidia* processes and reload nvidia_drm/nvidia_modeset/nvidia_peermem/nvidia_uvm/nvidia"
    fi
    exit 0
fi

if (( EUID != 0 )); then
    echo "error: must run as root (use sudo)" >&2
    exit 1
fi

TOTAL_STEPS=4
if (( NO_RELOAD == 1 )); then
    TOTAL_STEPS=1
fi
if (( UPDATE_INITRAMFS == 1 )); then
    TOTAL_STEPS=$((TOTAL_STEPS + 1))
fi

STEP=1
echo "[${STEP}/${TOTAL_STEPS}] installing ${DST} (profile: ${PROFILE})"
if [[ -f "${DST}" ]] && ! cmp -s "${SRC}" "${DST}"; then
    BACKUP="${DST}.bak.$(date +%Y%m%d%H%M%S)"
    cp -a "${DST}" "${BACKUP}"
    echo "backed up previous drop-in to ${BACKUP}"
fi
install -m 0644 "${SRC}" "${DST}"
cat "${DST}"

if (( UPDATE_INITRAMFS == 1 )); then
    STEP=$((STEP + 1))
    echo
    echo "[${STEP}/${TOTAL_STEPS}] rebuilding initramfs"
    rebuild_initramfs
fi

if (( NO_RELOAD == 1 )); then
    echo
    echo "done (--no-reload). Reboot to load the new NVIDIA registry parameters."
    if [[ "${PROFILE}" == "rtx5060" ]]; then
        echo "note: static BAR1 (--rtx5060) works best when booting headless (displays disconnected)."
    fi
    echo "After reboot, run: ./scripts/verify-p2p.sh"
    exit 0
fi

STEP=$((STEP + 1))
echo
echo "[${STEP}/${TOTAL_STEPS}] killing processes holding /dev/nvidia*"
if command -v fuser >/dev/null 2>&1; then
    fuser -k /dev/nvidia* 2>/dev/null || true
    sleep 1
else
    echo "warning: fuser not found; skipping process termination" >&2
fi

STEP=$((STEP + 1))
echo "[${STEP}/${TOTAL_STEPS}] unloading current nvidia modules"
for mod in nvidia_drm nvidia_modeset nvidia_peermem nvidia_uvm nvidia; do
    if is_module_loaded "${mod}"; then
        rmmod "${mod}" || {
            echo "error: could not unload ${mod}. Reboot (or rebuild initramfs with --update-initramfs) and re-run ./scripts/verify-p2p.sh." >&2
            exit 1
        }
    fi
done

STEP=$((STEP + 1))
echo "[${STEP}/${TOTAL_STEPS}] reloading nvidia + nvidia_uvm"
modprobe nvidia
modprobe nvidia_uvm

echo
echo "done. Current registry parameters:"
if [[ -r /proc/driver/nvidia/params ]]; then
    grep -iE 'Registry|ResizableBar' /proc/driver/nvidia/params || true
fi

echo
echo "Next: ./scripts/verify-p2p.sh"
if (( UPDATE_INITRAMFS == 0 )); then
    echo "Note: if your distribution loads nvidia in initramfs, run 'sudo $0 --profile ${PROFILE} --no-reload --update-initramfs' so settings persist across reboots."
fi
