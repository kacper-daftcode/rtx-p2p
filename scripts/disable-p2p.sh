#!/usr/bin/env bash
# disable-p2p.sh — remove the rtx-p2p modprobe drop-in and reload the driver.

set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "error: must run as root (sudo)" >&2
    exit 1
fi

DST="/etc/modprobe.d/nvidia-p2p.conf"

if [[ -f "${DST}" ]]; then
    echo "[1/3] removing ${DST}"
    rm -f "${DST}"
else
    echo "[1/3] ${DST} not present, skipping"
fi

echo "[2/3] killing processes holding /dev/nvidia*"
fuser -k /dev/nvidia* 2>/dev/null || true
sleep 1

echo "[3/3] unloading + reloading nvidia modules"
for mod in nvidia_drm nvidia_modeset nvidia_uvm nvidia; do
    if lsmod | awk '{print $1}' | grep -qx "${mod}"; then
        rmmod "${mod}" || true
    fi
done
modprobe nvidia
modprobe nvidia_uvm

echo
echo "done. Driver is back to stock defaults."
