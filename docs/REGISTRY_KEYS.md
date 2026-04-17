# NVIDIA registry keys relevant to PCIe P2P

Reference table of `NVreg_RegistryDwords` entries that interact with P2P
setup, BAR1 sizing, copy engines and peer-memory handling on Blackwell.
Only the first two are required for P2P on GeForce; the rest are included
for context and future experiments.

---

## Required for P2P

| Key | Config offset | Effect |
|---|---|---|
| `RMDisableFeatureDisablement=1` | `0x53ca` | Bypasses the GSP feature-gate (`FUN_01418060`) and nine firmware `ebreak` crash guards, including the peer-mapping path and HSHUB MMIO writes. Undocumented, firmware-only. |
| `EnableResizableBar=1`          | — | Resizes BAR1 from 256 MB to full VRAM. BAR1 is the P2P data aperture. |

---

## Redundant but commonly cited

Forcing-paths that the driver already takes once the two required keys are
set.  No harm in adding them; not required.

| Key | Effect |
|---|---|
| `RMForceP2PType=1` | Force PCIe P2P path (skip NVLink / C2C detection). |
| `RMPcieP2PType=1`  | Force BAR1-mailbox PCIe P2P mode. |
| `ForceP2P=0x11`    | Force-set P2P read (bit 0) and write (bit 4) enables. |
| `RMBar1ApertureSizeMB=32768` | Redundant when `EnableResizableBar=1` is set; explicit BAR1 aperture size. |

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

```
options nvidia NVreg_RegistryDwords="RMDisableFeatureDisablement=1;EnableResizableBar=1"
```

Add further keys with another `;`.  For the speculative / test configurations
you might try:

```
# P2P + L2-peer-cache experiment (untested)
options nvidia NVreg_RegistryDwords="RMDisableFeatureDisablement=1;EnableResizableBar=1;NvLinkPeerThroughL2=1;RmEnableLocalizedMemory=1;RmCeExposeAllLce=1"
```

Values may be written as decimal or hex (`0x11`, `42`, `1`).  The firmware
parser collapses any non-zero value of `RMDisableFeatureDisablement` to `1`
via a `snez` instruction before storing it.

---

## Verification

After reloading the driver:

```bash
cat /proc/driver/nvidia/params | grep -i Registry
nvidia-smi -q | grep -A3 BAR1
nvidia-smi topo -p2p r
```

`scripts/verify-p2p.sh` wraps these checks and adds a `cudaDeviceCanAccessPeer`
matrix via cupy.
