# rtx-p2p

**Unlock PCIe peer-to-peer DMA on consumer GeForce RTX 50-series (Blackwell) GPUs via GSP firmware registry keys — stock NVIDIA driver, zero kernel patches.**

---

## Overview

Instead of rebuilding patched `open-gpu-kernel-modules` forks on every kernel or driver update, `rtx-p2p` configures a single `/etc/modprobe.d/nvidia-p2p.conf` drop-in using an undocumented GSP firmware registry key (`RMDisableFeatureDisablement=1`) plus standard RM P2P keys when required by your driver version, chipset, or SKU.

- **Zero driver / kernel patches** — works with stock NVIDIA open-kernel or proprietary drivers
- **Reversible** — remove one file in `/etc/modprobe.d/` to return to stock behavior
- **Verified up to 8× RTX 5090** — PCIe Gen5 x16 wire-rate D2D peer transfers (~56.5 GB/s unidirectional via `p2p-bandwidth.py` vs ~21–28 GB/s host-staged, ~2.0–2.7× uni; ~111–112.5 GB/s bidirectional / 2× copy aggregate reported in [Issue #6](https://github.com/kacper-daftcode/rtx-p2p/issues/6))

## Quick Start

Choose the profile that matches your GPU, driver version, and PCIe topology:

### 1. Minimal profile (2 keys) — RTX 5090 on driver `590.x` (whitelisted topology / PCIe switch)

```conf
options nvidia NVreg_RegistryDwords="RMDisableFeatureDisablement=1;EnableResizableBar=1"
```

```bash
sudo ./scripts/enable-p2p.sh
./scripts/verify-p2p.sh
```

### 2. Force PCIe BAR1 profile (5 keys) — Driver `595.x+`, `CNS` chipsets, dual-socket (`NODE`/`SYS`), or ReBAR off

Required when `nvidia-smi topo -p2p r` still reports **`CNS`** (`Chipset not supported`) with the 2-key profile — verified on 8× RTX 5090 running driver **`595.99.02`** across dual-socket `NODE` + `SYS` topologies (even with UEFI Resizable BAR disabled / 256 MiB BAR1; [Issue #6](https://github.com/kacper-daftcode/rtx-p2p/issues/6)):

```conf
options nvidia NVreg_RegistryDwords="RMDisableFeatureDisablement=1;EnableResizableBar=1;RMForceP2PType=1;RMPcieP2PType=1;ForceP2P=0x11"
```

```bash
sudo ./scripts/enable-p2p.sh --force
./scripts/verify-p2p.sh
```

### 3. Static BAR1 profile (6 keys, experimental) — RTX 5060 Ti (`GB206`), RTX 5080 (`GB203`) with `GNS`/`CNS`, driver `595.x` / `610.x`

Required when `nvidia-smi topo -p2p r` reports **`GNS`** (`GPU not supported`) or the driver falls back to the legacy mailbox path — verified on dual RTX 5060 Ti (`595.91.07` and `610.43.03`, passing `simpleIPC`, `simpleP2P`, and direct BAR1 UVA verification) and dual RTX 5080 ([PR #2](https://github.com/kacper-daftcode/rtx-p2p/pull/2), [`docs/RTX5060.md`](docs/RTX5060.md)):

```conf
options nvidia NVreg_RegistryDwords="RMDisableFeatureDisablement=1;EnableResizableBar=1;ForceP2P=0x11;RMPcieP2PType=1;RMForceP2PType=1;RMForceStaticBar1=1"
```

```bash
# Recommended: install without live reload, rebuild initramfs if needed, and reboot headless
sudo ./scripts/enable-p2p.sh --rtx5060 --no-reload --update-initramfs
sudo reboot
./scripts/verify-p2p.sh
```

> **Headless-at-boot note (`RMForceStaticBar1=1`):** On tested RTX 5060 Ti and RTX 5080 systems using the 6-key static-BAR1 profile, GPUs had to boot with display cables disconnected so peer mappings were established during driver init. One dual-RTX 5080 user confirmed displays could be reconnected *after* OS boot while keeping P2P active.

### Safe install, verification & rollback

```bash
# Preview changes without touching /etc/modprobe.d or GPUs
./scripts/enable-p2p.sh --force --dry-run

# Verify loaded params, BAR1 sizes, nvidia-smi topo -p2p r/w, and cudaDeviceCanAccessPeer
./scripts/verify-p2p.sh

# Measure D2D peer bandwidth and validate transferred bytes (supports cupy or PyTorch)
./scripts/p2p-bandwidth.py --verify

# Revert to stock NVIDIA driver defaults
sudo ./scripts/disable-p2p.sh
```

> **Warning:** Running `enable-p2p.sh` or `disable-p2p.sh` without `--no-reload` terminates every process holding `/dev/nvidia*` in order to reload kernel modules. Pass `--no-reload` (and `--update-initramfs` if your distro loads `nvidia` in initramfs) on systems with active workloads or display managers, then reboot.

---

## Driver Version Differences

| Driver Branch | Recommended Profile | Notes |
|---|---|---|
| **`575.x` / `580.x`** | Untested (try `--minimal`, fall back to `--force`) | Not yet verified by maintainers; GSP firmware registry parsing may differ from `590.x+`. Reports welcome! |
| **`590.x`** (tested: `590.48.01`) | `--minimal` (2 keys) on whitelisted RTX 5090; `--force` (5 keys) if `CNS` | On whitelisted RTX 5090 topologies, 2 keys suffice. Consumer chipsets (e.g., AMD B850 `PHB` in [Issue #5](https://github.com/kacper-daftcode/rtx-p2p/issues/5)) can still return `CNS` without the force keys. |
| **`595.x`** (tested: `595.91.07`, `595.99.02`) | **`--force` (5 keys)** on `GB202`; **`--rtx5060` (6 keys)** on `GB206` | On 8× RTX 5090 (`595.99.02`), the 2-key drop-in returned `CNS` on all 56 pairs; `--force` enabled all 56 pairs (`OK`, PCIe Gen5 x16 wire rate: ~56.5 GB/s uni / ~112.5 GB/s bidi in [Issue #6](https://github.com/kacper-daftcode/rtx-p2p/issues/6)), even with ReBAR disabled. On dual RTX 5060 Ti (`595.91.07`, open-kernel, Zen 3 X570 `PHB` Gen4 x8/x8), `--rtx5060` enabled direct BAR1 P2P at Gen4 x8 wire rate (14.32 GB/s uni DMA, 18.28 GB/s bidi DMA, 1.14 µs one-way RTT, `bad=0`, `0` NVRM/Xid errors; see [`docs/RTX5060.md`](docs/RTX5060.md)). |
| **`610.x`** (tested: `610.43.03`) | **`--rtx5060` (6 keys)** on `GB206` | Tested on dual RTX 5060 Ti (`10de:2d04`) open-kernel driver; passes `simpleIPC` and `simpleP2P` ([PR #2](https://github.com/kacper-daftcode/rtx-p2p/pull/2)). |

All keys are passed as a single semicolon-separated string to `NVreg_RegistryDwords`:

```conf
options nvidia NVreg_RegistryDwords="Key1=Val1;Key2=Val2;..."
```

Verify the kernel module actually parsed your string after reload/reboot:

```bash
grep -iE 'Registry|ResizableBar' /proc/driver/nvidia/params
nvidia-smi topo -p2p r
nvidia-smi topo -p2p w
```

An `OK` in `nvidia-smi topo -p2p r/w` only proves capability reporting — always also verify `cudaDeviceCanAccessPeer` (`./scripts/verify-p2p.sh`) and real data transfer (`./scripts/p2p-bandwidth.py --verify` or CUDA `simpleP2P`).

---

## Hardware & Driver Compatibility Matrix

### Blackwell GeForce RTX 50-Series (`SM120`)

| GPU | Die | Status | Confirmed Driver(s) | Profile Needed | Notes & Source |
|---|---|---|---|---|---|
| **RTX 5090** | `GB202` | **Verified** | `590.48.01`, `595.99.02` | `--minimal` (`590.x` whitelisted) / `--force` (`595.x`, `NODE`/`SYS`, ReBAR off) | 8× RTX 5090 dual-socket confirmed at PCIe Gen5 x16 wire rate (~56.5 GB/s uni; ~112.5 GB/s bidi / 2× copy aggregate in [Issue #6](https://github.com/kacper-daftcode/rtx-p2p/issues/6)) |
| **RTX 5080** | `GB203` | **Community-confirmed** | `590.48.01` (`CNS` w/ 2 keys), newer driver w/ 6 keys | `--force` or `--rtx5060` (6 keys) | 2-key profile gave `CNS` on B850 ([Issue #5](https://github.com/kacper-daftcode/rtx-p2p/issues/5)); 6-key headless-at-boot profile confirmed working on dual 5080 ([PR #2](https://github.com/kacper-daftcode/rtx-p2p/pull/2)) |
| **RTX 5060 Ti** | `GB206` | **Community-confirmed** | `595.91.07` (open), `610.43.03` (open) | `--rtx5060` (6 keys, headless) | `10de:2d04`: confirmed on Ryzen 7 3800XT (`610.43.03`, `simpleIPC` & `simpleP2P`, [PR #2](https://github.com/kacper-daftcode/rtx-p2p/pull/2)) and Ryzen 9 5900XT / X570 (`595.91.07`, Gen4 x8/x8 `PHB`: 14.32 GB/s uni / 18.28 GB/s bidi DMA, 13.20 / 17.4–18.5 GB/s UVA BAR1, 2.28 µs RTT, `bad=0`; [`docs/RTX5060.md`](docs/RTX5060.md)) |
| **RTX 5070 Ti** | `GB203` | **Untested** | — | Likely `--force` or `--rtx5060` | Same `GB203` die family as RTX 5080; community test reports welcome |
| **RTX 5070** | `GB205` | **Untested** | — | Try `--force`, then `--rtx5060` | Community test reports welcome |
| **RTX 5060** | `GB206` | **Untested** | — | Likely `--rtx5060` | Same `GB206` die family as RTX 5060 Ti; community test reports welcome |

### Older Architectures

| GPU | Architecture | Status | Notes |
|---|---|---|---|
| **RTX 4090 / 40-series** | Ada Lovelace (`AD102` / `SM89`) | **Untested / Not supported here** | Different GSP firmware image & kernel RM HAL path; use patched `open-gpu-kernel-modules` forks (see [FAQ](#faq)). |

### Platform & BIOS Requirements

- **Multiple GPUs on the same host** (open-kernel or proprietary NVIDIA driver).
- **Resizable BAR (ReBAR) & Above 4G Decoding:** Strongly recommended in motherboard UEFI/BIOS so BAR1 expands to full VRAM. Note that on driver `595.99.02` with `--force`, small-BAR1 windowing (256 MiB BAR1, ReBAR off) still achieved full P2P bandwidth on 8× RTX 5090.
- **IOMMU:** On AMD systems, set `amd_iommu=on iommu=pt` in GRUB (`intel_iommu=on iommu=pt` on Intel, or disable IOMMU in BIOS if not needed for VFIO). Strict IOMMU translation without `iommu=pt` commonly breaks or stalls direct PCIe P2P DMA.
- **PCIe Topology (`PIX`/`PXB` vs `PHB`/`NODE`/`SYS`):**
  - GPUs behind a PCIe switch (`PIX`/`PXB`) achieve lowest latency and rarely need chipset overrides.
  - GPUs traversing a CPU root complex (`PHB`/`NODE`) or dual-socket interconnect (`SYS`) often need `--force` (to override `CNS`), PCIe ACS disabled, and `NCCL_P2P_LEVEL=SYS` for NCCL collectives.

Have a hardware/driver test result to share? Open an issue with the output of `./scripts/verify-p2p.sh` and `./scripts/p2p-bandwidth.py --verify`.

---

## Troubleshooting (NCCL / All-Reduce / ACS / IOMMU)

### 1. Decoding `nvidia-smi topo -p2p r` / `w`

| Code | Meaning | Fix |
|---|---|---|
| **`OK`** | P2P capability enabled | Run `./scripts/verify-p2p.sh` and `./scripts/p2p-bandwidth.py --verify` to confirm real transfers. |
| **`CNS`** | Chipset not supported | Re-apply with `sudo ./scripts/enable-p2p.sh --force` (adds `RMForceP2PType=1;RMPcieP2PType=1;ForceP2P=0x11`). Also check `iommu=pt` and PCIe ACS. |
| **`GNS`** | GPU not supported | Re-apply with `sudo ./scripts/enable-p2p.sh --rtx5060 --no-reload --update-initramfs` and reboot headless (adds `RMForceStaticBar1=1`). |
| **`TNS`** | Topology not supported | Check PCIe ACS in BIOS/Linux, IOMMU passthrough (`iommu=pt`), and `--force`. |
| **`NS`** | Not supported | Normal for **atomics** (`nvidia-smi topo -p2p a`) on consumer PCIe; for read/write, check `/proc/driver/nvidia/params` to confirm `RegistryDwords` loaded. |

### 2. NCCL & All-Reduce hangs, errors, or falls back to SHM/host

Even after `nvidia-smi topo -p2p r/w` reports `OK` and `cudaDeviceCanAccessPeer` returns `YES`, NCCL or inference frameworks can still fail or avoid P2P unless configured for consumer PCIe topologies:

1. **Set `NCCL_P2P_LEVEL` to match your `nvidia-smi topo -m` link type:**
   By default, NCCL may avoid PCIe P2P across host bridges (`PHB`), NUMA nodes (`NODE`), or sockets (`SYS`). Explicitly allow it and enable debug logs to verify the chosen transport:

   ```bash
   export NCCL_DEBUG=INFO
   export NCCL_P2P_DISABLE=0
   export NCCL_P2P_LEVEL=SYS        # or PHB / NODE / PXB to match nvidia-smi topo -m
   export NCCL_IB_DISABLE=1         # disable InfiniBand/RoCE probe if not using an RDMA fabric
   ```

   Look for `Channel ... : ... -> ... via P2P/IPC` (or `P2P/CUMEM`) in the `NCCL_DEBUG=INFO` output. If it says `via SHM`, NCCL is staging through host RAM.

2. **vLLM `CustomAllReduce` hangs or crashes:**
   vLLM's custom all-reduce kernel uses CUDA IPC and direct P2P writes that can hang on consumer root complexes or when PCIe atomics (`nvidia-smi topo -p2p a`) are `NS`. Disable custom all-reduce so vLLM uses NCCL P2P all-reduce instead:

   ```bash
   vllm serve <model> --tensor-parallel-size <N> --disable-custom-all-reduce
   ```

3. **Disable PCIe ACS (Access Control Services):**
   When ACS is enabled on PCIe root ports or switches, peer-to-peer TLPs are redirected upstream to the CPU root complex, causing hangs, IOMMU faults, or severe bandwidth collapse.
   - First check BIOS/UEFI for **PCIe ACS Enable** and set it to **Disabled**.
   - Check in Linux: `lspci -vvv | grep -i -E '^[0-9a-f]{2}:|ACSCtl'` — `SrcValid+` / `ReqRedir+` / `CmpltRedir+` indicate ACS is active on a bridge.

4. **Ensure IOMMU is in passthrough mode (or disabled):**
   Check `cat /proc/cmdline`:
   - AMD: `amd_iommu=on iommu=pt`
   - Intel: `intel_iommu=on iommu=pt`

5. **`nvidia_peermem` is NOT required:**
   GPU-to-GPU PCIe P2P uses CUDA peer access (`cudaDeviceEnablePeerAccess`) over BAR1. `nvidia_peermem` is only for GPUDirect RDMA with InfiniBand/RoCE NICs — leaving it unloaded will not prevent GPU-to-GPU P2P.

6. **Settings disappeared after reboot:**
   Some distributions bundle `nvidia.ko` inside the initramfs, so `/etc/modprobe.d/nvidia-p2p.conf` is not read at early boot until initramfs is rebuilt. Run:

   ```bash
   sudo ./scripts/enable-p2p.sh --profile <minimal|force|rtx5060> --no-reload --update-initramfs
   ```

---

## FAQ

### Does a similar tweak work for the RTX 4090 (Ada Lovelace / `AD102`)?

**Not tested or confirmed here.** All firmware reverse engineering in this repository targets the **Blackwell (`GB20x`)** GSP firmware image (`gsp_elf_9.bin`). Ada Lovelace (`AD102` / RTX 4090) uses a separate GSP firmware branch and a different open-kernel RM HAL path where BAR1 P2P enablement has historically been gated in the kernel module itself.

- **Proven solution for RTX 4090 today:** patched `open-gpu-kernel-modules` forks such as [tinygrad/open-gpu-kernel-modules](https://github.com/tinygrad/open-gpu-kernel-modules) or [aikitoria/open-gpu-kernel-modules](https://github.com/aikitoria/open-gpu-kernel-modules).
- **Want to experiment?** Because `rtx-p2p` only writes a reversible modprobe drop-in, RTX 4090 owners on `590.x`/`595.x+` drivers can safely test `--force` or `--rtx5060` and roll back with `disable-p2p.sh`. If anyone verifies results (working or not) on an RTX 4090, please share `./scripts/verify-p2p.sh` output in [Issue #3](https://github.com/kacper-daftcode/rtx-p2p/issues/3)!

### Why does `nvidia-smi topo -p2p a` (atomics) still show `NS`?

PCIe atomic operations require hardware support along the entire PCIe path (root complex and any intermediate switches). Most consumer motherboards do not support PCIe atomics, so `NS` is expected and does **not** affect CUDA `cudaMemcpyPeer`, PyTorch D2D copies, or NCCL P2P all-reduce.

---

## Why It Works & Firmware Notes

`RMDisableFeatureDisablement` is an undocumented registry key that exists **only inside the GSP firmware binary** — not in `nvrm_registry.h` or `open-gpu-kernel-modules`. When set, it:

1. Bypasses the GSP feature-gate function (`FUN_01418060`) on consumer GeForce SKUs.
2. Disables nine `ebreak` firmware crash guards, including the peer-mapping guard (`0x0156fe12`) and an HSHUB MMIO write guard (`0x01a39e12`).

Discovered via Ghidra + Capstone RISC-V 64 reverse engineering of `gsp_elf_9.bin` (driver `590.48.01`). Full technical write-ups:

- [`docs/RMDISABLEFEATUREDISABLEMENT.md`](docs/RMDISABLEFEATUREDISABLEMENT.md) — feature gate, 13 call sites, and nine `ebreak` guards
- [`docs/IS_GEFORCE.md`](docs/IS_GEFORCE.md) — `is_geforce` platform detection pipeline
- [`docs/REGISTRY_KEYS.md`](docs/REGISTRY_KEYS.md) — full registry key reference (core, force-path, and speculative keys)
- [`docs/RTX5060.md`](docs/RTX5060.md) — `GB206` / RTX 5060 Ti & `GB203` / RTX 5080 static-BAR1 investigation

## Repository Layout

```text
modprobe.d/
  nvidia-p2p.conf          Minimal 2-key profile (RTX 5090 / 590.x whitelisted)
  nvidia-p2p-force.conf    5-key force PCIe BAR1 profile (595.x+, CNS, dual-socket, ReBAR off)
  nvidia-p2p-rtx5060.conf  6-key static-BAR1 profile (RTX 5060 Ti / GB206, RTX 5080 headless)
scripts/
  enable-p2p.sh            Install profile (supports --force, --rtx5060, --no-reload, --dry-run)
  disable-p2p.sh           Remove drop-in and restore stock defaults
  verify-p2p.sh            Inspect params, BAR1, topology, P2P r/w/a, cudaDeviceCanAccessPeer
  p2p-bandwidth.py         D2D peer bandwidth & data-integrity probe (cupy or PyTorch)
docs/                      GSP firmware reverse-engineering & hardware investigation notes
```

## Related Projects

Part of the [**Blackwells Matter**](https://blackwellsmatter.com) consumer Blackwell research ecosystem:

- [**blackwellsmatter.com**](https://blackwellsmatter.com) — research, benchmarks, and tooling for unlocking consumer Blackwell (`SM120`) GPUs
- [**cubit**](https://github.com/kacper-daftcode/cubit) — open-source SM120 (Blackwell) SASS assembler for encoding, scheduling, and assembling GPU machine code (including tensor-core instructions)
- [**blackwell-isa**](https://github.com/kacper-daftcode/blackwell-isa) — reverse-engineered instruction set architecture database for NVIDIA SM120 (Blackwell) GPUs
- [**mercury**](https://github.com/kacper-daftcode/mercury) — `LD_PRELOAD` tool unlocking `ptxas`'s 949 internal scheduling knobs

## License

MIT. See [`LICENSE`](LICENSE).

## Disclaimer

Educational reverse-engineering research. No NVIDIA source, firmware, or binary is redistributed here — only observations about its behavior. Use on hardware you own. Flipping undocumented firmware flags can destabilize the GPU; there is no warranty of any kind.
