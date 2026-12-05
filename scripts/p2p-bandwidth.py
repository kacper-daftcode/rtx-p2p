#!/usr/bin/env python3
"""p2p-bandwidth.py -- peer-to-peer DMA bandwidth & integrity probe (cupy or PyTorch).

For every ordered pair of GPUs, allocates a buffer on the source and destination,
checks cudaDeviceCanAccessPeer, enables peer access when supported, measures
peer copy throughput, and optionally validates transferred bytes.

This is a verification / diagnostic tool, not a full benchmark suite -- measured
bandwidth depends on your PCIe generation, lane width, switch/root-complex
topology, and IOMMU/ACS configuration.

Usage:
    ./scripts/p2p-bandwidth.py [--size-mib 1024] [--iters 10] [--backend auto|cupy|torch] [--verify]

Requires either:
    pip install cupy-cuda12x    # or matching CUDA version
    # or PyTorch with CUDA support
"""

from __future__ import annotations

import argparse
import sys
import time


def _select_backend(requested: str) -> str:
    if requested in ("cupy", "torch"):
        return requested
    try:
        import cupy  # noqa: F401
        return "cupy"
    except ImportError:
        pass
    try:
        import torch  # noqa: F401
        return "torch"
    except ImportError:
        pass
    print(
        "error: neither cupy nor torch is installed.\n"
        "Install one of:\n"
        "  pip install cupy-cuda12x   # or matching CUDA version\n"
        "  pip install torch",
        file=sys.stderr,
    )
    sys.exit(1)


def _probe_cupy(size_mib: int, iters: int, verify: bool) -> None:
    import cupy as cp

    n_bytes = size_mib * 1024 * 1024
    n_dev = cp.cuda.runtime.getDeviceCount()
    if n_dev < 2:
        print(f"only {n_dev} GPU(s) visible -- need at least 2 for P2P")
        return

    print(f"backend: cupy   peers: {n_dev}   buffer: {size_mib} MiB   iters: {iters}")
    print()

    bufs = []
    for d in range(n_dev):
        with cp.cuda.Device(d):
            bufs.append(cp.empty(n_bytes, dtype=cp.uint8))

    for src in range(n_dev):
        for dst in range(n_dev):
            if src == dst:
                continue

            can_p2p = bool(cp.cuda.runtime.deviceCanAccessPeer(src, dst))
            peer_enabled = False
            if can_p2p:
                with cp.cuda.Device(src):
                    try:
                        cp.cuda.runtime.deviceEnablePeerAccess(dst)
                        peer_enabled = True
                    except cp.cuda.runtime.CUDARuntimeError as exc:
                        # cudaErrorPeerAccessAlreadyEnabled == 704
                        if getattr(exc, "status", None) == 704:
                            peer_enabled = True

            with cp.cuda.Device(src):
                if verify:
                    pattern = (0xA0 + src * 16 + dst) & 0xFF
                    bufs[src].fill(pattern)
                    with cp.cuda.Device(dst):
                        bufs[dst].fill(0)
                        cp.cuda.Device(dst).synchronize()
                    cp.cuda.Device(src).synchronize()

                for _ in range(3):
                    cp.cuda.runtime.memcpyPeer(
                        bufs[dst].data.ptr,
                        dst,
                        bufs[src].data.ptr,
                        src,
                        n_bytes,
                    )
                cp.cuda.Device(src).synchronize()

                t0 = time.perf_counter()
                for _ in range(iters):
                    cp.cuda.runtime.memcpyPeer(
                        bufs[dst].data.ptr,
                        dst,
                        bufs[src].data.ptr,
                        src,
                        n_bytes,
                    )
                cp.cuda.Device(src).synchronize()
                dt = time.perf_counter() - t0

            gbps = (n_bytes * iters) / dt / 1e9
            mode = "P2P" if peer_enabled else "HOST-STAGED"
            status = ""
            if verify:
                with cp.cuda.Device(dst):
                    ok = bool(cp.all(bufs[dst] == pattern).item())
                status = "  [verify: OK]" if ok else "  [verify: MISMATCH]"
            print(f"  GPU{src} -> GPU{dst}: {gbps:6.2f} GB/s  ({mode}){status}")


def _probe_torch(size_mib: int, iters: int, verify: bool) -> None:
    import torch

    if not torch.cuda.is_available():
        print("error: torch.cuda is not available", file=sys.stderr)
        sys.exit(1)

    n_bytes = size_mib * 1024 * 1024
    n_dev = torch.cuda.device_count()
    if n_dev < 2:
        print(f"only {n_dev} GPU(s) visible -- need at least 2 for P2P")
        return

    print(f"backend: torch  peers: {n_dev}   buffer: {size_mib} MiB   iters: {iters}")
    print()

    bufs = [torch.empty(n_bytes, dtype=torch.uint8, device=f"cuda:{d}") for d in range(n_dev)]

    for src in range(n_dev):
        for dst in range(n_dev):
            if src == dst:
                continue

            can_p2p = bool(torch.cuda.can_device_access_peer(src, dst))
            pattern = (0xA0 + src * 16 + dst) & 0xFF
            if verify:
                bufs[src].fill_(pattern)
                bufs[dst].zero_()
                torch.cuda.synchronize(src)
                torch.cuda.synchronize(dst)

            for _ in range(3):
                bufs[dst].copy_(bufs[src], non_blocking=False)
            torch.cuda.synchronize(src)
            torch.cuda.synchronize(dst)

            t0 = time.perf_counter()
            for _ in range(iters):
                bufs[dst].copy_(bufs[src], non_blocking=False)
            torch.cuda.synchronize(src)
            torch.cuda.synchronize(dst)
            dt = time.perf_counter() - t0

            gbps = (n_bytes * iters) / dt / 1e9
            mode = "P2P" if can_p2p else "HOST-STAGED"
            status = ""
            if verify:
                ok = bool((bufs[dst] == pattern).all().item())
                status = "  [verify: OK]" if ok else "  [verify: MISMATCH]"
            print(f"  GPU{src} -> GPU{dst}: {gbps:6.2f} GB/s  ({mode}){status}")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument(
        "--size-mib",
        type=int,
        default=1024,
        help="transfer size per iteration in MiB (default: 1024)",
    )
    ap.add_argument(
        "--iters",
        type=int,
        default=10,
        help="timed iterations per ordered GPU pair (default: 10)",
    )
    ap.add_argument(
        "--backend",
        choices=("auto", "cupy", "torch"),
        default="auto",
        help="CUDA backend to use (default: auto)",
    )
    ap.add_argument(
        "--verify",
        action="store_true",
        help="validate transferred byte pattern after copy (detects silent corruption)",
    )
    args = ap.parse_args()

    if args.size_mib <= 0:
        ap.error("--size-mib must be positive")
    if args.iters <= 0:
        ap.error("--iters must be positive")

    backend = _select_backend(args.backend)
    if backend == "cupy":
        _probe_cupy(args.size_mib, args.iters, args.verify)
    else:
        _probe_torch(args.size_mib, args.iters, args.verify)


if __name__ == "__main__":
    main()
