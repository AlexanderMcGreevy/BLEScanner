# Bundled data

| File | What | Source |
|---|---|---|
| `companies.json` | Company identifier (decimal) → name | [NordicSemiconductor/bluetooth-numbers-database](https://github.com/NordicSemiconductor/bluetooth-numbers-database) `v1/company_ids.json` (MIT), which mirrors the Bluetooth SIG list |
| `services.json` | Service UUID → name | Nordic `v1/service_uuids.json`, plus the SIG's `assigned_numbers/uuids/member_uuids.yaml` (the FDxx/FExx UUIDs assigned to companies) from bitbucket.org/bluetooth-SIG/public |
| `characteristics.json` | Characteristic UUID → name | Nordic `v1/characteristic_uuids.json` |
| `descriptors.json` | Descriptor UUID → name | Nordic `v1/descriptor_uuids.json` |
| `oui.tsv` | 24-bit vendor prefix (OUI, MA-L block) → organisation | IEEE registry, `standards-oui.ieee.org/oui/oui.csv` |

Downloaded 2026-11-02. UUID keys are uppercase, 16-bit UUIDs in short form ("180F").
To refresh, download the same files and regenerate with a small script; the
formats are flat JSON objects and a tab-separated file.

## Firmware-update blocklist (`Experiment/WriteRisk.swift`)

Not a bundled file but data kept in code. Each entry was checked on 2026-11-03:

| Entry | Source |
|---|---|
| Nordic Secure DFU service `FE59`, buttonless `8EC90003`/`8EC90004`, control point/packet `8EC90001`/`8EC90002` | Nordic DevZone answers by Nordic engineers (devzone.nordicsemi.com, threads 62880 and 87104) |
| Nordic legacy DFU `00001530-1212-EFDE-1523-785FEABCD123`, control point `1531`, packet `1532` | Nordic SDK `ble_dfu.h` (mirrored on os.mbed.com) and DFU logs on DevZone |
| TI OAD service `F000FFC0-…`, image identify `FFC1`, image block `FFC2` | TI BLE-Stack user guide, "OAD Profile" (software-dl.ti.com); the full UUID follows TI's stated `F000XXXX-0451-4000-B000-000000000000` base |
| Silicon Labs OTA `1D14D6EE-FD63-4FA1-BFA4-8F47B42119F0`, control `F7BF3564-…`, data `984227F3-…` | docs.silabs.com "Bluetooth OTA Updates" and open-source EFR32 OTA tools. Note: some AppLoader builds use a different service UUID, which is why the control and data characteristics are listed too |
| Dialog/Renesas SUOTA `FEF5` and `FE9E` | Renesas SUOTA tutorial (lpccs-docs.renesas.com) and the Renesas SUOTA app's release notes |
| Espressif BLE OTA service `8018`, firmware characteristic `8020` | docs.espressif.com, ESP-IoT-Solution "BLE OTA Service" |
