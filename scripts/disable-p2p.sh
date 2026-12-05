#!/usr/bin/env bash
# disable-p2p.sh — remove the rtx-p2p modprobe drop-in and optionally reload the NVIDIA driver.

set -euo pipefail

usage() {
    cat <<'EOF'
Usage: sudo ./scripts/disable-p2p.sh [OPTIONS]

Remove /etc/modprobe.d/nvidia-p2p.conf and reload the NVIDIA kernel modules
to return to stock driver defaults.

Options:
  --no-reload         Remove the drop-in without killing GPU processes or reloading modules
                      (reboot to apply)
  --update-initramfs  Rebuild initramfs after removing the drop-in
  --dry-run           Print actions without modifying the system
  -h, --help          Show this help message and exit
EOF
}

NO_RELOAD=0
UPDATE_INITRAMFS=0
DRY_RUN=0

while (( $# > 0 )); do
    case "$1" in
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

DST="/etc/modprobe.d/nvidia-p2p.conf"

is_module_loaded() {
    local mod="$1"
    [[ -r /proc/modules ]] && awk '{print $1}' /proc/modules | grep -qx "${mod}"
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

if (( DRY_RUN == 1 )); then
    if [[ -f "${DST}" ]]; then
        echo "[dry-run] would remove ${DST}"
    else
        echo "[dry-run] ${DST} not present, nothing to remove"
    fi
    if (( UPDATE_INITRAMFS == 1 )); then
        echo "[dry-run] would rebuild initramfs"
    fi
    if (( NO_RELOAD == 1 )); then
        echo "[dry-run] --no-reload set: would skip module reload (reboot required)"
    else
        echo "[dry-run] would kill /dev/nvidia* processes and reload nvidia kernel modules"
    fi
    exit 0
fi

if (( EUID != 0 )); then
    echo "error: must run as root (use sudo)" >&2
    exit 1
fi

TOTAL_STEPS=3
if (( NO_RELOAD == 1 )); then
    TOTAL_STEPS=1
fi
if (( UPDATE_INITRAMFS == 1 )); then
    TOTAL_STEPS=$((TOTAL_STEPS + 1))
fi

STEP=1
if [[ -f "${DST}" ]]; then
    echo "[${STEP}/${TOTAL_STEPS}] removing ${DST}"
    rm -f "${DST}"
else
    echo "[${STEP}/${TOTAL_STEPS}] ${DST} not present, skipping"
fi

if (( UPDATE_INITRAMFS == 1 )); then
    STEP=$((STEP + 1))
    echo "[${STEP}/${TOTAL_STEPS}] rebuilding initramfs"
    rebuild_initramfs
fi

if (( NO_RELOAD == 1 )); then
    echo
    echo "done (--no-reload). Reboot to return the driver to stock defaults."
    exit 0
fi

STEP=$((STEP + 1))
echo "[${STEP}/${TOTAL_STEPS}] killing processes holding /dev/nvidia*"
if command -v fuser >/dev/null 2>&1; then
    fuser -k /dev/nvidia* 2>/dev/null || true
    sleep 1
else
    echo "warning: fuser not found; skipping process termination" >&2
fi

STEP=$((STEP + 1))
echo "[${STEP}/${TOTAL_STEPS}] unloading + reloading nvidia modules"
UNLOAD_FAILED=0
for mod in nvidia_drm nvidia_modeset nvidia_peermem nvidia_uvm nvidia; do
    if is_module_loaded "${mod}"; then
        if ! rmmod "${mod}" 2>/dev/null; then
            echo "warning: could not unload ${mod}" >&2
            UNLOAD_FAILED=1
        fi
    fi
done

if (( UNLOAD_FAILED == 1 )) || is_module_loaded nvidia; then
    echo
    echo "warning: nvidia module remained loaded (likely held by a display server or active workload)." >&2
    echo "The drop-in has been removed; reboot to apply stock defaults." >&2
    exit 1
fi

modprobe nvidia
modprobe nvidia_uvm

echo
echo "done. Driver is back to stock defaults."
