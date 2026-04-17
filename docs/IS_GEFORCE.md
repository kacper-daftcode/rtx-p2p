# `is_geforce` / platform detection

How the GSP firmware decides it is running on a consumer GeForce SKU.
Relevant because `RMDisableFeatureDisablement` does **not** clear this flag —
it only neutralises the code paths that check it in a way that would crash
the firmware or block P2P.

---

## Pipeline

```
GspSystemInfo.PCIDeviceID  (host-controlled, lives in SYSMEM)
    -> chip ID dispatch table (FUN_01005xxx)
        -> config+0x238 = chip-specific platform-detector function pointer
            -> FUN_013e6b3c() invokes it, caches the result in config+0x1d20
                -> switch statement in FUN_0101d664:
                    case 0,4: datacenter / professional   -> is_geforce stays 0
                    case 1:   consumer variant A          -> 0x4DD5, 0x4DD2 = 1
                    case 2:   GeForce                     -> 0x4DD4 = 1
                    case 3:   consumer variant B          -> 0x4DD2 = 0x0101
                    default:  ebreak (firmware crash)
```

The **PCI device ID** sent from the host driver via the `SET_SYSTEM_INFO` RPC
is the root input to this pipeline.  The chip ID dispatch picks a per-family
detector function pointer; that function returns the platform class number
which is then used by a switch in the registry-parse entry point.

---

## Switch statement (decompiled)

From `FUN_0101d664`, the ~12 KB registry parser:

```c
*(uint32_t *)(config + 0x1d20) = 0xffffffff;            // mark platform cache invalid
uint32_t platform = FUN_013e6b3c(config);               // runs the per-chip detector
switch (platform) {
case 0: case 4:                                         // datacenter / pro
    break;                                              //   is_geforce stays 0
case 1:
    *(uint8_t *)(config + 0x4dd5) = 1;                  //   consumer variant A flag
    *(uint8_t *)(config + 0x4dd2) = 1;                  //   platform_consumer = 1
    break;
case 2:                                                 // GeForce
    *(uint8_t *)(config + 0x4dd4) = 1;                  //   is_geforce = 1
    *(uint8_t *)(config + 0x4dd2) = 1;                  //   platform_consumer = 1
    break;
case 3:
    *(uint16_t *)(config + 0x4dd2) = 0x0101;            //   both consumer bytes = 1
    break;
default:
    ebreak();                                            //   firmware crash
}
```

## Platform detector (`FUN_013e6b3c`)

```c
long FUN_013e6b3c(long config) {
    long cached = (long)*(int *)(config + 0x1d20);
    if (cached == -1) {
        int result = (*(func_ptr *)(config + 0x238))(config);  // chip-specific
        *(int *)(config + 0x1d20) = result;                    // memoise
        cached = result;
        if (cached == -1) { /* ebreak */ }
    }
    return cached;     // 0 = datacenter, 2 = GeForce, etc.
}
```

The virtual function pointer at `config+0x238` is set during chip init
(`FUN_01005xxx`) based on the PCI device id supplied by the host in
`GspSystemInfo`.

Example chip-init snippet (objdump around `0x01005520`):

```
    auipc  a3, 0x7ee
    addi   a3, a3, -1524          ; a3 = 0x17f2f2c (detector for this family)
    sd     a3, 568(a5)             ; config[0x238] = 0x17f2f2c
```

Different chip id ranges branch to different detector function pointers,
which in turn return different platform classes.

---

## `0x4dd4` set site

Located at `0x0101ee68`:

```
    c.lui  a5, 5
    c.add  a5, s1            ; a5 = config + 0x5000
    c.li   a4, 1
    sb     a4, -0x22c(a5)    ; config[0x4dd4] = 1   (is_geforce)
    sb     a4, -0x22e(a5)    ; config[0x4dd2] = 1   (platform_consumer)
```

Nearby strings in the parser: `RMSetSriovMode`, `nvBrokenFb`,
`RmOverrideSelfHostedMode` — this is inside the platform-detection segment
of the registry parser.

A byte-level scan for stores of `1` to offset `0x4dd4` found exactly two real
targets:

| Address    | Base reg                 | Real target       | is_geforce? |
|-----------:|--------------------------|-------------------|:-----------:|
| 0x0101ee68 | **a5** (`config+0x5000`) | `config+0x4dd4`   | yes         |
| 0x013e578c | **a5** (`config+0x5000`) | `config+0x4dd4`   | yes (FMODEL)|

The second site is inside an FMODEL / RTL simulation path and only triggers
on NVIDIA-internal simulation environments.

**There is no code that clears `0x4dd4` once set.**

---

## 204 read sites

The `is_geforce` byte is read at roughly 204 locations across the firmware,
gating things like display resolution limits, memory bandwidth allocation,
P2P eligibility and power management.  `RMDisableFeatureDisablement` does
not clear the flag; it bypasses the two access patterns (the feature gate
function and the nine `ebreak` crash guards) that would otherwise block P2P
setup on a GeForce part.

---

## Platform fields in the config struct

| Offset   | Type    | Name                          | Set by                      | Meaning                                 |
|---------:|---------|-------------------------------|-----------------------------|------------------------------------------|
| 0x4dd2   | byte    | `platform_consumer`           | switch case 1 / 2 / 3       | 1 if any consumer platform              |
| 0x4dd3   | byte    | `platform_variant_b`          | switch case 3               | 1 for variant B                          |
| **0x4dd4** | **byte** | **`is_geforce`**            | **switch case 2**           | **1 = GeForce, 0 = datacenter / pro**    |
| 0x4dd5   | byte    | `platform_variant_a`          | switch case 1               | 1 for variant A                          |
| 0x4dd7   | byte    | `display_capability`          | hardware detect             | display-related platform flag           |
| 0x4de1   | byte    | `sriov_mode`                  | `RMSetSriovMode`            | 1 if SR-IOV mode 1                      |
| 0x4ddf   | byte    | `unknown_platform`            | registry key                | next to `RmEmulationQuadro` block       |
| 0x4eac   | byte    | `emulation_quadro`            | `RmEmulationQuadro`         | 1 if Quadro emulation                   |
| 0x54d3   | byte    | `selfhost_override_set`       | `RmOverrideSelfHostedMode`  | 1 if override key present               |
| 0x54d4   | byte    | `selfhost_override`           | `RmOverrideSelfHostedMode`  | 1 if override value != 0                |
| 0x1d20   | int32   | `platform_type_cached`        | `FUN_013e6b3c`              | cached platform (0-4, -1 = unset)       |
| 0x0238   | ptr     | `platform_detect_func`        | chip ID dispatch            | virtual function for detection          |

---

## Notes

- `RmEmulationQuadro=1` sets `0x4eac` but does **not** affect the switch in
  `FUN_0101d664` — it is a separate flag checked by downstream code.
- `RmOverrideSelfHostedMode=1` sets `0x54d4` — again a separate field.
- None of these keys are required for P2P on GeForce.  They are documented
  here for completeness because they appear in the same registry-parse
  block and are sometimes mentioned alongside `is_geforce`.
