#!/usr/bin/env bash
# enable-p2p.sh — install modprobe drop-in and reload the NVIDIA driver.
#
# WARNING: this kills every process holding /dev/nvidia*. Do not run while
# workloads you care about are using the GPU.

set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "error: must run as root (sudo)" >&2
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

SRC="${REPO_ROOT}/modprobe.d/nvidia-p2p.conf"
DST="/etc/modprobe.d/nvidia-p2p.conf"

if [[ ! -f "${SRC}" ]]; then
    echo "error: ${SRC} not found" >&2
    exit 1
fi

echo "[1/4] installing ${DST}"
install -m 0644 "${SRC}" "${DST}"
cat "${DST}"

echo
echo "[2/4] killing processes holding /dev/nvidia*"
fuser -k /dev/nvidia* 2>/dev/null || true
sleep 1

echo "[3/4] unloading current nvidia modules"
for mod in nvidia_drm nvidia_modeset nvidia_uvm nvidia; do
    if lsmod | awk '{print $1}' | grep -qx "${mod}"; then
        rmmod "${mod}" || {
            echo "error: could not unload ${mod}. Reboot and re-run verify-p2p.sh." >&2
            exit 1
        }
    fi
done

echo "[4/4] reloading nvidia + nvidia_uvm"
modprobe nvidia
modprobe nvidia_uvm

echo
echo "done. Current registry parameters:"
if [[ -f /proc/driver/nvidia/params ]]; then
    grep -i 'Registry' /proc/driver/nvidia/params || true
fi

echo
echo "Next: ./scripts/verify-p2p.sh"
