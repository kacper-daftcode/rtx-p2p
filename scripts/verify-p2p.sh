#!/usr/bin/env bash
# verify-p2p.sh — diagnostic check that PCIe P2P is actually enabled.
#
# Prints: modprobe drop-in, driver version, kernel IOMMU flags, loaded driver
# registry parameters, GPU BAR1 sizes, nvidia-smi topology and P2P matrices
# (read / write / atomics), and the cudaDeviceCanAccessPeer matrix via cupy,
# PyTorch, or libcudart (ctypes).

set -euo pipefail

usage() {
    cat <<'EOF'
Usage: ./scripts/verify-p2p.sh [-h|--help]

Read-only verification of rtx-p2p status. Does not modify driver settings or
kill processes. Prints:
  - /etc/modprobe.d/nvidia-p2p.conf
  - NVIDIA driver version and kernel IOMMU command-line flags
  - /proc/driver/nvidia/params (RegistryDwords / EnableResizableBar)
  - GPU BAR1 aperture sizes
  - nvidia-smi topo -m and -p2p r / w / a matrices
  - cudaDeviceCanAccessPeer matrix (via cupy, torch, or libcudart ctypes)
EOF
}

while (( $# > 0 )); do
    case "$1" in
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
    echo "Run: sudo ./scripts/enable-p2p.sh   (or --force / --rtx5060)"
fi

print_section "driver version & kernel IOMMU flags"
if [[ -r /proc/driver/nvidia/version ]]; then
    head -n 2 /proc/driver/nvidia/version
else
    echo "/proc/driver/nvidia/version not present"
fi
if [[ -r /proc/cmdline ]]; then
    IOMMU_FLAGS="$(grep -oE '([a-z_]*iommu[^ ]*|pci=[^ ]*)' /proc/cmdline || true)"
    if [[ -n "${IOMMU_FLAGS}" ]]; then
        echo "Kernel PCI/IOMMU flags: ${IOMMU_FLAGS//$'\n'/ }"
    else
        echo "Kernel PCI/IOMMU flags: (none set in /proc/cmdline)"
    fi
fi

print_section "loaded driver parameters"
if [[ -r /proc/driver/nvidia/params ]]; then
    grep -iE 'Registry|ResizableBar' /proc/driver/nvidia/params || echo "(no matching params)"
else
    echo "/proc/driver/nvidia/params not present — driver not loaded?"
    exit 1
fi

print_section "GPU BAR1 sizes"
if command -v nvidia-smi >/dev/null 2>&1; then
    nvidia-smi -q | awk '
        /^[[:space:]]*Product Name[[:space:]]*:/ {
            sub(/^[[:space:]]*/, "", $0)
            print $0
            in_bar1 = 0
        }
        /^[[:space:]]*BAR1 Memory Usage/ {
            in_bar1 = 1
            next
        }
        in_bar1 && /^[[:space:]]*Total[[:space:]]*:/ {
            sub(/^[[:space:]]*Total/, "  BAR1 Total", $0)
            print $0
            in_bar1 = 0
        }
    ' || true
else
    echo "nvidia-smi not found"
fi

P2P_READ_OUT=""
P2P_WRITE_OUT=""
print_section "nvidia-smi topology"
if command -v nvidia-smi >/dev/null 2>&1; then
    nvidia-smi topo -m || true
    echo
    echo "-- P2P read --"
    P2P_READ_OUT="$(nvidia-smi topo -p2p r 2>&1 || true)"
    printf '%s\n' "${P2P_READ_OUT}"
    echo
    echo "-- P2P write --"
    P2P_WRITE_OUT="$(nvidia-smi topo -p2p w 2>&1 || true)"
    printf '%s\n' "${P2P_WRITE_OUT}"
    echo
    echo "-- P2P atomics (NS is normal on consumer PCIe) --"
    nvidia-smi topo -p2p a || true
fi

print_section "cudaDeviceCanAccessPeer matrix"
if command -v python3 >/dev/null 2>&1; then
    python3 - <<'PY'
import ctypes
import ctypes.util


def print_matrix(n: int, check_fn, backend: str) -> None:
    print(f"(backend: {backend})")
    if n < 2:
        print(f"only {n} GPU(s) visible -- need at least 2 for P2P")
        return
    print("     " + " ".join(f"GPU{j:>1d}" for j in range(n)))
    for i in range(n):
        row = [f"GPU{i:>1d}"]
        for j in range(n):
            if i == j:
                row.append("  - ")
            else:
                ok = bool(check_fn(i, j))
                row.append(" YES" if ok else " NO ")
        print(" ".join(row))


def run() -> None:
    try:
        import cupy as cp  # type: ignore

        n = cp.cuda.runtime.getDeviceCount()
        print_matrix(n, cp.cuda.runtime.deviceCanAccessPeer, "cupy")
        return
    except Exception:
        pass

    try:
        import torch  # type: ignore

        if torch.cuda.is_available():
            n = torch.cuda.device_count()
            print_matrix(n, torch.cuda.can_device_access_peer, "torch")
            return
    except Exception:
        pass

    candidates = [
        ctypes.util.find_library("cudart"),
        "libcudart.so",
        "libcudart.so.13",
        "libcudart.so.12",
        "/usr/local/cuda/lib64/libcudart.so",
    ]
    for lib_name in candidates:
        if not lib_name:
            continue
        try:
            cudart = ctypes.CDLL(lib_name)
            count = ctypes.c_int(0)
            if cudart.cudaGetDeviceCount(ctypes.byref(count)) != 0:
                continue

            def _can_access(a: int, b: int) -> int:
                can = ctypes.c_int(0)
                rc = cudart.cudaDeviceCanAccessPeer(ctypes.byref(can), a, b)
                return can.value if rc == 0 else 0

            print_matrix(count.value, _can_access, f"ctypes/{lib_name}")
            return
        except OSError:
            continue

    print("cupy, torch, and libcudart.so not available — skipping")
    print("install cupy or torch, or build cuda-samples simpleP2P to verify CUDA peer access")


run()
PY
else
    echo "python3 not found — skipping CUDA peer access check"
fi

echo
COMBINED_P2P="${P2P_READ_OUT}"$'\n'"${P2P_WRITE_OUT}"
if printf '%s\n' "${COMBINED_P2P}" | grep -qw 'CNS'; then
    echo "Hint: CNS (Chipset not supported) detected."
    echo "      On driver 595.x+ or non-whitelisted chipsets / dual-socket topologies, try:"
    echo "        sudo ./scripts/enable-p2p.sh --force"
elif printf '%s\n' "${COMBINED_P2P}" | grep -qw 'GNS'; then
    echo "Hint: GNS (GPU not supported) detected."
    echo "      On RTX 5060 Ti (GB206) or RTX 5080 (GB203) systems, try the 6-key static-BAR1 profile:"
    echo "        sudo ./scripts/enable-p2p.sh --rtx5060 --no-reload   # then reboot headless"
fi

echo "Done. If every off-diagonal cell shows YES and nvidia-smi topo -p2p r/w is OK,"
echo "P2P is enabled. To measure bandwidth & verify transfers, run: ./scripts/p2p-bandwidth.py"
