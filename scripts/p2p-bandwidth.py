#!/usr/bin/env python3
"""p2p-bandwidth.py -- peer-to-peer DMA bandwidth probe via cupy.

For every ordered pair of GPUs, allocates a buffer on the source, a buffer on
the destination, enables peer access, and measures cuMemcpyPeer throughput.
This is a verification / diagnostic tool, not a benchmark suite -- the output
depends entirely on your PCIe topology and hardware.

Usage:
    ./scripts/p2p-bandwidth.py [--size-mib 1024] [--iters 10]

Requires:
    pip install cupy-cuda12x    # or whichever CUDA your driver matches
"""

from __future__ import annotations

import argparse
import time

import cupy as cp


def probe(size_mib: int, iters: int) -> None:
    n_bytes = size_mib * 1024 * 1024
    n_dev = cp.cuda.runtime.getDeviceCount()
    if n_dev < 2:
        print(f"only {n_dev} GPU(s) visible -- need at least 2 for P2P")
        return

    print(f"peers: {n_dev}   buffer: {size_mib} MiB   iters per pair: {iters}")
    print()

    bufs = []
    for d in range(n_dev):
        with cp.cuda.Device(d):
            bufs.append(cp.empty(n_bytes, dtype=cp.uint8))

    for src in range(n_dev):
        for dst in range(n_dev):
            if src == dst:
                continue

            with cp.cuda.Device(src):
                try:
                    cp.cuda.runtime.deviceEnablePeerAccess(dst)
                except cp.cuda.runtime.CUDARuntimeError:
                    pass

            with cp.cuda.Device(src):
                for _ in range(3):
                    cp.cuda.runtime.memcpyPeer(
                        bufs[dst].data.ptr, dst,
                        bufs[src].data.ptr, src,
                        n_bytes,
                    )
                cp.cuda.Device(src).synchronize()

                t0 = time.perf_counter()
                for _ in range(iters):
                    cp.cuda.runtime.memcpyPeer(
                        bufs[dst].data.ptr, dst,
                        bufs[src].data.ptr, src,
                        n_bytes,
                    )
                cp.cuda.Device(src).synchronize()
                dt = time.perf_counter() - t0

            gbps = (n_bytes * iters) / dt / 1e9
            print(f"  GPU{src} -> GPU{dst}: {gbps:6.2f} GB/s")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--size-mib", type=int, default=1024,
                    help="transfer size per iteration in MiB (default 1024)")
    ap.add_argument("--iters", type=int, default=10,
                    help="iterations per pair (default 10)")
    args = ap.parse_args()
    probe(args.size_mib, args.iters)


if __name__ == "__main__":
    main()
