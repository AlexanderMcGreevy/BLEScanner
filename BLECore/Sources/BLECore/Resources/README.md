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
