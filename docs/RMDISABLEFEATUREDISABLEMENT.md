# `RMDisableFeatureDisablement` — firmware reverse engineering

Binary analysis of GSP firmware `gsp_elf_9.bin` extracted from NVIDIA driver
`590.48.01` (RTX 5090, GB202-A1).  All addresses verified via Capstone RISC-V
disassembly of the ~15 MB ELF.

---

## Summary

`RMDisableFeatureDisablement=1` is a single, undocumented `NVreg_RegistryDwords`
entry that:

1. Bypasses the GSP-side feature gate `FUN_01418060`, a ten-entry table that,
   on consumer SKUs, blocks feature id 5 (IMP display management / HDMI2 /
   multi-display).
2. Disables **nine `ebreak` crash guards** scattered through initialization
   code.  Without the flag, those guards halt the GSP firmware (hardware
   debug trap) the moment a consumer GPU touches a professional-tier path.
3. Indirectly **enables PCIe P2P** — one of the nine guards sits in front of
   a peer-mapping function pointer; another guards an MMIO write path into
   the HSHUB register block used for inter-GPU routing.

The key is **not** in any published NVIDIA source: it is absent from
`nvrm_registry.h`, `open-gpu-kernel-modules`, all community forks, and every
search-indexed location.  It exists only as a string inside the GSP firmware
binary.

---

## Config-struct offsets

The GSP firmware keeps a large configuration struct in BSS.  Relevant fields:

| Offset | Type  | Name                              | Set by                          |
|-------:|-------|-----------------------------------|---------------------------------|
| `0x4dd4` | byte | `is_geforce` / platform flag     | platform detection at boot      |
| `0x50fc` | u32  | feature-disable bitmask (0-7)    | fuse registers                  |
| `0x5100` | u32  | feature-disable bitmask (8-9)    | fuse registers                  |
| `0x53ca` | byte | `RMDisableFeatureDisablement`    | registry parser at `0x0101f7ea` |

See [`IS_GEFORCE.md`](IS_GEFORCE.md) for how `0x4dd4` is set.

---

## `FUN_01418060` — feature gate checker

```c
int is_feature_disabled(config_t *c, int feature_id) {
    entry_t  e     = feature_table[feature_id];    // 10 entries, 24 B each
    uint32_t mask  = (feature_id <= 7) ? c->bitmask1   // 0x50fc
                                       : c->bitmask2;  // 0x5100
    uint32_t dis   = (mask >> e.shift) & e.mask;
    if (dis) return dis;                                // blocked by fuse

    if (c->disable_feature_disablement)                 // 0x53ca
        return 0;                                       // BYPASS

    if (c->is_geforce)                                  // 0x4dd4
        return (feature_id == 5);                       // the GeForce gate

    return 0;
}
```

### Feature table (`DAT_01bab548`)

| # | feature_id | shift | mask | word     |
|--:|-----------:|------:|-----:|:---------|
| 0 | 2          | 10    | 0x3  | bitmask1 |
| 1 | 0          | 2     | 0x3  | bitmask1 |
| 2 | 1          | 4     | 0x3  | bitmask1 |
| 3 | 3          | 14    | 0x3  | bitmask1 |
| 4 | **5**      | **18**| 0x3  | bitmask1 |
| 5 | 4          | 24    | 0x3  | bitmask1 |
| 6 | 6          | 28    | 0x3  | bitmask1 |
| 7 | 7          | 30    | 0x3  | bitmask1 |
| 8 | 8          | 0     | 0x3  | bitmask2 |
| 9 | 9          | 2     | 0x3  | bitmask2 |

Only `feature_id == 5` is actually blocked by the secondary gate on a
consumer GPU; all other feature ids pass through the gate regardless of
platform.

---

## The thirteen call sites

Located by byte-level scanning for the `AUIPC + JALR` call pattern into
`FUN_01418060`.  Each entry is annotated with the `feature_id` argument and
nearby string references that suggest the calling subsystem.

| # | Address    | feature_id | Nearby strings                             | Plausible purpose           |
|--:|-----------:|-----------:|--------------------------------------------|-----------------------------|
| 0 | 0x010de9e8 | 4          | RMClkVfOverride, RMProgrammableClkMask     | clock / frequency mgmt       |
| 1 | 0x011bfecc | **5**      | RMEnableIMP, RMSkipSnoozeFrames            | IMP display mgmt             |
| 2 | 0x011bff14 | 1          | RMEnableIMP, RMUnderflowReporting          | IMP underflow handling       |
| 3 | 0x011bff38 | 9          | RMUnderflowReporting                       | display underflow config     |
| 4 | 0x011c01a0 | **5**      | RMEnableIMP, RMEnableHdmi2                 | HDMI2 / multi-display        |
| 5 | 0x011c01c8 | 1          | RMEnableSingleHeadMultiDisplay             | single-head multi-display    |
| 6 | 0x011c01e8 | 9          | RMEnableSingleHeadMultiDisplay             | display mode config          |
| 7 | 0x012576a4 | 8          | —                                          | unidentified subsystem       |
| 8 | 0x012e8042 | 2          | RMAsrEnable, RML2MaxWaysSysmem             | L2 cache / ASR config        |
| 9 | 0x01aa8f7c | 7          | RMBandwidthFeature, RmDpuHdcpOffload       | display bandwidth / HDCP     |
|10 | 0x01aa8f9a | 0          | RMIMPDynamicMempoolAllocation              | IMP memory pool              |
|11 | 0x01aa8fd2 | 3          | RMIMPDynamicMempoolAllocation              | IMP memory pool              |
|12 | 0x01aa909c | 3          | RMBandwidthFeature                         | display bandwidth            |

---

## Nine `ebreak` crash guards

Beyond the feature gate, `RMDisableFeatureDisablement` is checked at **nine
additional** code locations that guard `ebreak` instructions:

```
    lbu   a5, 0x3ca(config)   ; load RMDisableFeatureDisablement
    bnez  a5, skip_crash      ; if set, skip the trap
    ebreak                    ; otherwise HALT the GSP firmware
skip_crash:
    ; ... continue normally
```

| # | Address    | What it protects                                                   |
|--:|-----------:|--------------------------------------------------------------------|
| 1 | 0x013abe12 | unidentified init                                                  |
| 2 | 0x014dce12 | unidentified init                                                  |
| 3 | 0x01535e12 | unidentified init                                                  |
| 4 | 0x0156fe12 | **peer-mapping path** (calls `config+0x7a8` function pointer)      |
| 5 | 0x01663e12 | returns 0x1f (feature capability mask) when flag set               |
| 6 | 0x01767e12 | unidentified init                                                  |
| 7 | 0x01a08e12 | memory / buffer size validation                                    |
| 8 | 0x01a39e12 | **MMIO write path** (writes to HSHUB registers 0x111520, 0x111530) |
| 9 | 0x01af9e12 | unidentified init                                                  |

Guards 4 and 8 are the interesting ones for P2P.

---

## Registry key parser

The code that reads the key out of `NVreg_RegistryDwords`, at `0x0101f7ea`:

```
    ; a5 = config + 0x5000 (from c.lui 5 + c.add s1)
    ; a4 = parsed registry value for "RMDisableFeatureDisablement"

    lw    a4, -0xc0(s0)      ; load parsed value
    c.lui a5, 5
    c.add a5, s1             ; a5 = config + 0x5000
    snez  a4, a4             ; a4 = (value != 0) ? 1 : 0
    sb    a4, 0x3ca(a5)      ; config[0x53ca] = (value != 0)
```

`snez` collapses any non-zero value to `1`, so `=1`, `=2`, `=0xFF` all have
the same effect.

---

## Why two keys are enough

Chain of consequences once `RMDisableFeatureDisablement=1` and
`EnableResizableBar=1` are set:

```
RMDisableFeatureDisablement=1
    -> config[0x53ca] = 1
    -> the nine ebreak guards all return early, no firmware crash
       (this includes the peer-mapping guard at 0x0156fe12 and the HSHUB
        MMIO guard at 0x01a39e12)
    -> FUN_01418060 returns 0 for all ten feature ids

EnableResizableBar=1
    -> BAR1 is resized from 256 MB to the full VRAM size
    -> BAR1 is the P2P data aperture that peer cards map

Result:
    -> the rest of the P2P setup path (normally only reached on datacenter
       parts) executes without crashing
    -> P2P is live on first use
```

The additional force keys (`RMForceP2PType=1`, `RMPcieP2PType=1`, `ForceP2P=0x11`)
were not required on the original RTX 5090 / driver `590.48.01` test host, but
community testing has shown they **are** required on driver `595.x+` and
non-whitelisted / dual-socket chipsets that report `CNS` ([Issue #6](https://github.com/kacper-daftcode/rtx-p2p/issues/6)),
and `RMForceStaticBar1=1` is additionally needed on `GB206` (RTX 5060 Ti) and
some `GB203` (RTX 5080) systems that report `GNS` ([PR #2](https://github.com/kacper-daftcode/rtx-p2p/pull/2)).
See [`docs/REGISTRY_KEYS.md`](REGISTRY_KEYS.md) and [`docs/RTX5060.md`](RTX5060.md)
for details.

---

## `is_geforce` is not cleared

The `0x4dd4` flag itself is not touched by `RMDisableFeatureDisablement`.  The
flag is read at 204 locations throughout the firmware.  The key bypasses the
feature gate function and the `ebreak` guards — but the 204 direct reads of
`0x4dd4` still see `1` on a GeForce card.  Most of those reads control
non-P2P behaviour (display limits, power curves, etc.), so P2P works without
any platform-flag spoofing.

See [`IS_GEFORCE.md`](IS_GEFORCE.md) for where the flag comes from and the
ways it could in principle be overridden (none of which are required for
P2P).

---

*Ghidra 11.3.2 headless decompilation + `riscv64-linux-gnu-objdump` + Capstone
byte-level analysis of `gsp_elf_9.bin` (driver 590.48.01).  RTX 5090
(GB202-A1).*
