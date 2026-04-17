#!/usr/bin/env bash
# verify-p2p.sh — quick sanity check that P2P is actually enabled.
#
# Prints: current registry dwords, BAR1 size, nvidia-smi topology matrix,
# nvidia-smi -p2p r/w, and optionally the cudaDeviceCanAccessPeer matrix if
# python + cupy are available.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

print_section() {
    echo
    echo "========================================================================"
    echo "== $1"
    echo "========================================================================"
}

print_section "modprobe drop-in"
if [[ -f /etc/modprobe.d/nvidia-p2p.conf ]]; then
    cat /etc/modprobe.d/nvidia-p2p.conf
else
    echo "NOT installed (/etc/modprobe.d/nvidia-p2p.conf missing)"
    echo "Run: sudo ./scripts/enable-p2p.sh"
fi

print_section "loaded driver parameters"
if [[ -f /proc/driver/nvidia/params ]]; then
    grep -iE 'Registry|ResizableBar' /proc/driver/nvidia/params || echo "(no matching params)"
else
    echo "/proc/driver/nvidia/params not present — driver not loaded?"
    exit 1
fi

print_section "GPU BAR1 sizes"
if command -v nvidia-smi >/dev/null 2>&1; then
    nvidia-smi -q | awk '/Product Name|BAR1 Memory Usage/{flag=1} flag{print} /^$/{flag=0}' \
        | grep -E 'Product Name|Total' || true
else
    echo "nvidia-smi not found"
fi

print_section "nvidia-smi topology"
if command -v nvidia-smi >/dev/null 2>&1; then
    nvidia-smi topo -m || true
    echo
    echo "-- P2P read --"
    nvidia-smi topo -p2p r || true
    echo
    echo "-- P2P write --"
    nvidia-smi topo -p2p w || true
fi

print_section "cudaDeviceCanAccessPeer matrix (via cupy)"
if command -v python3 >/dev/null 2>&1 && python3 -c 'import cupy' >/dev/null 2>&1; then
    python3 - <<'PY'
import cupy as cp
n = cp.cuda.runtime.getDeviceCount()
print(f"    " + " ".join(f"GPU{j}" for j in range(n)))
for i in range(n):
    row = [f"GPU{i}"]
    for j in range(n):
        if i == j:
            row.append("  - ")
        else:
            ok = cp.cuda.runtime.deviceCanAccessPeer(i, j)
            row.append(" YES" if ok else " NO ")
    print(" ".join(row))
PY
else
    echo "python3 + cupy not available — skipping"
    echo "install with: pip install cupy-cuda12x   (or matching cuda version)"
fi

echo
echo "Done. If every off-diagonal cell shows YES and nvidia-smi topo -p2p r is OK,"
echo "P2P is enabled. To measure bandwidth, run: ./scripts/p2p-bandwidth.py"
