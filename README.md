# rtx-p2p

**Unlock PCIe peer-to-peer on GeForce RTX 5090 with a single undocumented GSP firmware registry key — stock NVIDIA driver, zero kernel patches.**

---

## What

Two `modprobe` options that enable PCIe P2P DMA between consumer GeForce cards, replacing the community approach of patching `open-gpu-kernel-modules` (aikitoria / geohot fork):

```
options nvidia NVreg_RegistryDwords="RMDisableFeatureDisablement=1;EnableResizableBar=1"
```

- No kernel module rebuild
- Works with the stock NVIDIA driver
- One `modprobe` drop-in + a driver reload

## Why it works

`RMDisableFeatureDisablement` is a registry key that exists **only inside the GSP firmware binary** — not in any public NVIDIA source tree, not in `nvrm_registry.h`, not in any driver fork. When set, it bypasses the GSP-side GeForce SKU feature gate and a cluster of firmware crash guards (`ebreak` traps) that would otherwise halt the GSP firmware when a consumer GPU touches professional-tier code paths. P2P setup is one of those paths.

`EnableResizableBar=1` resizes BAR1 from 256 MB to the full VRAM — BAR1 is the P2P data aperture.

Together, those two flags are sufficient on the tested RTX 5090 / GB202 system.
They are not sufficient on the tested RTX 5060 Ti / GB206 system. Full
reverse‑engineering write-up:
[`docs/RMDISABLEFEATUREDISABLEMENT.md`](docs/RMDISABLEFEATUREDISABLEMENT.md).

## RTX 5060 Ti / GB206

Driver 610.43.03 contains explicit GB206 BAR1 P2P support, but physical RM/GSP
reports its default PCIe read/write capability as `GPU_NOT_SUPPORTED`. Forcing
only the capability bits can leave the driver on the legacy GM200 mailbox path,
which fails with an invalid or unaligned remote write-mailbox address.

The experimental GB206 configuration must also select BAR1 explicitly:
The following parameters were tested together on NVIDIA driver 610.43.03:

```conf
options nvidia NVreg_RegistryDwords="RMDisableFeatureDisablement=1;EnableResizableBar=1;ForceP2P=0x11;RMPcieP2PType=1;RMForceP2PType=1;RMForceStaticBar1=1"
```

- `ForceP2P=0x11` overrides the cached GB206 GSP read/write denial.
- `RMPcieP2PType=1` selects `P2P_CONNECTIVITY_PCIE_BAR1`, causing the existing
  GH100/Blackwell dispatcher to use `kbusCreateP2PMappingForBar1P2P_GH100`
  instead of `kbusCreateP2PMappingForMailbox_GM200`.
- `RMForceP2PType=1` pins connection selection to PCIe P2P.
- `RMForceStaticBar1=1` forces the internal static BAR1 mapping required by
  BAR1 is the GPU PCIe Base Address Register 1 aperture: a host-visible virtual
  address window into GPU VRAM. P2P BAR1 mapping lets one GPU access the other
  GPU’s framebuffer directly over PCIe. Without this selection, the driver can
  fall back to a mailbox path, where small control messages are exchanged
  through a remote write mailbox instead of mapping the peer framebuffer.
  GB206 BAR1 P2P. This can exhaust BAR1; keep the rollback configuration.

The repository keeps the default RTX 5090 profile in `modprobe.d/nvidia-p2p.conf`
and the RTX 5060 profile in `modprobe.d/nvidia-p2p-rtx5060.conf`. The enable
script installs only the selected profile as `/etc/modprobe.d/nvidia-p2p.conf`.
The tested RTX 5060 pair must be headless: disconnect display cables and do not
attach either card to a monitor. If either card is driving a display, the two
GPUs are not mapped as peers and the CUDA tests will not validate P2P transfers.
Note also that this is very experimental and has been tested only on the 610.43.03 
Nvidia open source driver.

Install, reboot, and verify with:

```bash
sudo ./scripts/enable-p2p.sh --rtx5060
sudo reboot
./scripts/verify-p2p.sh
```

Build the functional tests from NVIDIA’s [cuda-samples](https://github.com/NVIDIA/cuda-samples.git) project. 
The verification uses `simpleIPC` and `simpleP2P`: `simpleIPC` checks CUDA inter-process communication
and `simpleP2P` performs peer-access/data validation. Set `CUDA_SAMPLES_BUILD` if the samples are built elsewhere.

See [`RTX5060.md`](RTX5060.md) for the investigation, success criteria, and
rollback procedure. An `OK` result from `nvidia-smi topo -p2p` advertises a
capability; a successful `simpleP2P` data-validation run is still required to
prove that peer mapping and transfers work.

## Quick start

```bash
sudo ./scripts/enable-p2p.sh
./scripts/verify-p2p.sh
```

`enable-p2p.sh` writes `modprobe.d/nvidia-p2p.conf` into `/etc/modprobe.d/`, kills anything holding `/dev/nvidia*`, and reloads the kernel module. `verify-p2p.sh` prints BAR1 size, `nvidia-smi topo -p2p`, and the `cudaDeviceCanAccessPeer` matrix.

To revert:

```bash
sudo ./scripts/disable-p2p.sh
```

## Prerequisites

- NVIDIA proprietary or open-kernel driver, 590.x or later (tested on 590.48.01)
- Consumer Blackwell GPU (tested on RTX 5090 / GB202)
- For RTX 5060 Ti / GB206: cards must be headless and disconnected from displays; otherwise peer mappings are not established
- Re-Size BAR enabled in motherboard UEFI / BIOS
- On AMD systems, IOMMU in passthrough mode: add `amd_iommu=on iommu=pt` to the GRUB kernel command line
- Multiple GPUs on the same host for P2P to be meaningful

## Repository layout

```
modprobe.d/     Default RTX 5090 and separate RTX 5060 modprobe profiles
scripts/        enable / disable / verify helpers, cupy peer-bandwidth probe
docs/           GSP firmware reverse-engineering notes
```

## How this was found

Ghidra + Capstone RISC-V reverse engineering of the GSP firmware (`gsp_elf_9.bin`, extracted from driver 590.48.01). The GSP runs a RISC-V 64 core inside the GPU and parses `NVreg_RegistryDwords` via a giant registry parser function (`FUN_0101d664`, ~12 KB of code, ~850 keys). Cross-referencing the keys with feature-gate checks and `ebreak` trap sites identified `RMDisableFeatureDisablement` as the single flag that bypasses the SKU gate *and* the init-time crash guards.

See [`docs/RMDISABLEFEATUREDISABLEMENT.md`](docs/RMDISABLEFEATUREDISABLEMENT.md), [`docs/IS_GEFORCE.md`](docs/IS_GEFORCE.md), and [`docs/REGISTRY_KEYS.md`](docs/REGISTRY_KEYS.md).

## Related registry keys

| Key | Effect |
|---|---|
| `RMForceP2PType=1` | Force PCIe P2P path (skip NVLink/C2C detection) |
| `RMPcieP2PType=1` | Select the static-BAR1 PCIe P2P path |
| `ForceP2P=0x11` | Force P2P capability recognition (read/write bits); does not select the mapping path |
| `RMForceStaticBar1=1` | Avoid mailbox fallback and force static BAR1 peer mapping (address-space exhaustion risk) |
| `NvLinkPeerThroughL2=1` | Route peer traffic through local L2 (undocumented, untested) |
| `RmEnableLocalizedMemory=1` | NUMA-aware peer memory (undocumented, untested) |
| `RmCeExposeAllLce=1` | Expose all copy engines to user space |

The first three force-path keys are redundant on the tested RTX 5090 / GB202
configuration. They and `RMForceStaticBar1=1` are required by the experimental
RTX 5060 Ti / GB206 path described above: `ForceP2P` overrides the cached
capability denial, `RMPcieP2PType` prevents mailbox fallback, and static BAR1
provides the peer aperture. The final three keys are speculative and documented in [`docs/REGISTRY_KEYS.md`](docs/REGISTRY_KEYS.md)
for reference.

## License

MIT. See [`LICENSE`](LICENSE).

## Disclaimer

Educational reverse-engineering research. No NVIDIA source, firmware, or binary is redistributed here — only observations about its behaviour. Use on hardware you own. Flipping undocumented firmware flags can destabilise the GPU; there is no warranty of any kind.
