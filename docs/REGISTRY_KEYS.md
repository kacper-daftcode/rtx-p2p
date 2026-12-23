# NVIDIA registry keys relevant to PCIe P2P

Reference table of `NVreg_RegistryDwords` entries that interact with P2P
setup, BAR1 sizing, copy engines, and peer-memory handling on Blackwell.

---

## Core keys (required across profiles)

| Key | Config offset | Effect |
|---|---|---|
| `RMDisableFeatureDisablement=1` | `0x53ca` | Bypasses the GSP feature-gate (`FUN_01418060`) and nine firmware `ebreak` crash guards, including the peer-mapping path and HSHUB MMIO writes. Undocumented, firmware-only. |
| `EnableResizableBar=1`          | — | Resizes BAR1 from 256 MiB to full VRAM when UEFI Resizable BAR is enabled. Note: on 595.99.02 with the force profile, 256 MiB small-BAR1 windowing also achieved full P2P bandwidth even with UEFI ReBAR disabled ([Issue #6](https://github.com/kacper-daftcode/rtx-p2p/issues/6)). |

---

## Force-path keys (required on 595.x+, `CNS` topologies, and GB206/GB203 `GNS`)

On the original RTX 5090 / GB202 + driver `590.48.01` test host (whitelisted
topology), the two core keys above were sufficient on their own. Community
testing has shown that the following force keys are **required** in three
common scenarios:

1. **Driver 595.x+ / non-whitelisted chipsets / dual-socket (`CNS`):**
   On 8× RTX 5090 running driver `595.99.02` across `NODE` and `SYS` links
   (no PCIe switches), the 2-key drop-in reported `CNS` for all 56 pairs;
   adding `RMForceP2PType=1;RMPcieP2PType=1;ForceP2P=0x11` enabled all 56
   pairs (`OK`, PCIe Gen5 x16 wire rate: ~56.5 GB/s uni / ~112.5 GB/s bidi or 2× copy aggregate) ([Issue #6](https://github.com/kacper-daftcode/rtx-p2p/issues/6)).
2. **RTX 5060 Ti / GB206 (`GNS`) and RTX 5080 / GB203 (`CNS`/`GNS`):**
   Adding `RMForceStaticBar1=1` alongside the three force keys bypasses the
   cached `GPU_NOT_SUPPORTED` status and prevents fallback to the legacy
   `GM200` mailbox path ([PR #2](https://github.com/kacper-daftcode/rtx-p2p/pull/2), [`docs/RTX5060.md`](RTX5060.md)).

| Key | Effect |
|---|---|
| `RMForceP2PType=1` | Pin P2P transport selection to PCIe (`NV_REG_STR_RM_FORCE_P2P_TYPE_PCIE`, skip NVLink / C2C selection). |
| `RMPcieP2PType=1`  | Select PCIe **BAR1** P2P (`P2P_CONNECTIVITY_PCIE_BAR1`), avoiding legacy mailbox P2P (`2`). |
| `ForceP2P=0x11`    | Force P2P read (`0x01`) and write (`0x10`) capability recognition, overriding `CNS` / `GNS` denials. |
| `RMForceStaticBar1=1` | Force static BAR1 peer mapping (`kbusCreateP2PMappingForBar1P2P_GH100`), avoiding mailbox fallback. Consumes BAR1 address space; boot headless on affected SKUs. |
| `RMBar1ApertureSizeMB=32768` | Explicit BAR1 aperture size (redundant when `EnableResizableBar=1` + UEFI ReBAR are active). |

---

## Speculative / undocumented, not tested for effect

Strings present in the GSP firmware but not in any public NVIDIA source.
No benchmarks or guarantees.

| Key | Noted purpose |
|---|---|
| `NvLinkPeerThroughL2=1`    | Route peer traffic through the local L2 cache. Name is misleading — the firmware string appears in the universal registry parser, not in NVLink-specific code. |
| `RmEnableLocalizedMemory=1` | NUMA-aware peer memory allocation. |
| `RmCeExposeAllLce=1`       | Expose all logical copy engines (LCEs) to user space. |
| `PeerMappingOverride=1`    | Override peer-mapping restrictions during setup. |
| `RMEnableLocalEgmPeerId=1` | Enable Extended GPU Memory peer id. |
| `RMNvLinkUsePeer=1`        | Use the NVLink peer path (no-op without NVLink hardware). |
| `RMNvLinkDisableP2PLoopback=1` | Disable P2P loopback on NVLink. |
| `RmDmaAdjustPeerMmioBF3=1` | DMA peer MMIO adjustment, BlueField-3 related. |

---

## Platform-identity adjacencies

These do not affect P2P on GeForce but are often mentioned next to
`RMDisableFeatureDisablement` because they live in the same registry-parse
block.

| Key | Config offset | Effect |
|---|---|---|
| `RmEmulationQuadro=1`        | `0x4eac` | Sets a Quadro-emulation flag. Has its own set of ~10 `ebreak` guards, separate from `RMDisableFeatureDisablement`. Does not change `is_geforce`. |
| `RmOverrideSelfHostedMode=1` | `0x54d4` | Sets a self-hosted-mode override. Used by DGX-class configurations. |
| `RMPrivSecurity=0`           | `0x53c1` | Disables privilege security (multi-bit field). Not related to P2P; only mentioned here because it is a commonly-adjacent key. |
| `RmAllowPrivSecDisabled=1`   | — | Companion to `RMPrivSecurity=0`. |

---

## How to set multiple keys

`NVreg_RegistryDwords` takes a semicolon-separated list:

```conf
# Profile 1: minimal (RTX 5090 / driver 590.x on whitelisted topology)
options nvidia NVreg_RegistryDwords="RMDisableFeatureDisablement=1;EnableResizableBar=1"

# Profile 2: force PCIe BAR1 (driver 595.x+, CNS topologies, dual-socket, ReBAR off)
options nvidia NVreg_RegistryDwords="RMDisableFeatureDisablement=1;EnableResizableBar=1;RMForceP2PType=1;RMPcieP2PType=1;ForceP2P=0x11"

# Profile 3: experimental static BAR1 (RTX 5060 Ti / GB206, RTX 5080 headless)
options nvidia NVreg_RegistryDwords="RMDisableFeatureDisablement=1;EnableResizableBar=1;ForceP2P=0x11;RMPcieP2PType=1;RMForceP2PType=1;RMForceStaticBar1=1"
```

Values may be written as decimal or hex (`0x11`, `42`, `1`).  The firmware
parser collapses any non-zero value of `RMDisableFeatureDisablement` to `1`
via a `snez` instruction before storing it.

---

## Verification

After reloading the driver (or rebooting):

```bash
grep -iE 'Registry|ResizableBar' /proc/driver/nvidia/params
nvidia-smi -q | grep -A3 'BAR1 Memory Usage'
nvidia-smi topo -p2p r
nvidia-smi topo -p2p w
```

`scripts/verify-p2p.sh` wraps these checks and prints the `cudaDeviceCanAccessPeer`
matrix using `cupy`, PyTorch, or `libcudart.so`.
