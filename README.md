# BLE Scanner

A personal iPhone app for finding out how the Bluetooth Low Energy devices around the house work: what they broadcast, what they expose when you connect, which bytes change, and when and where each one was seen. Every device gets a saved profile. Everything stays on the phone.

The full design is in [docs/ble-scanner-design.md](docs/ble-scanner-design.md). This README covers what was built and how to run it.

## Run it

1. Open `BLEScanner.xcodeproj` in Xcode (built with Xcode 26.5).
2. Select the **BLEScanner** target → **Signing & Capabilities** → choose your team. The bundle ID is `com.alexandermcgreevy.BLEScanner`; change it if Xcode says it's taken.
3. Plug in the iPhone, pick it as the run destination, press **Run** (⌘R).
4. On first launch, allow **Bluetooth** and **Location (While Using)**.

In the **Simulator** (which has no Bluetooth) the app automatically shows six pretend devices, so every screen can be tried there. On a phone you can force the pretend devices with the launch argument `-fakeScanner` (Product → Scheme → Edit Scheme → Run → Arguments).

Then go through [docs/phone-test-checklist.md](docs/phone-test-checklist.md) on the phone.

## Tests

```bash
cd BLECore && swift test
```

```bash
xcodebuild test -project BLEScanner.xcodeproj -scheme BLEScanner -destination 'platform=iOS Simulator,name=iPhone 16'
```

```bash
xcodebuild test -project BLEScanner.xcodeproj -scheme ScreenTour -destination 'platform=iOS Simulator,name=iPhone 16'
```

- **BLECore** (82 tests, runs on the Mac in under a second): advertisement parsing, names and company decoding, Apple Continuity message types, value interpretation, the changing-byte tracker, fingerprints and merge suggestions, **following address changes** (clean hand-over, side-by-side look-alikes, ambiguous crowds, undoing a wrong link), distance estimates, the finder's beeps and direction sweep, category guess, throttle and retention rules, merge/undo of owner data, presence timeline, address finder, JSON/CSV export, and the **read-only check**, which fails if any source file contains a call that writes to a device.
- **BLEScannerTests** (30 tests, Simulator): the database and recorder against an in-memory store. Covers auto-profiles surviving a relaunch, location stamping, merge suggestions, **merge then undo losing nothing**, a phone changing address keeping one row and one profile, splitting a wrong link off again, retention never deleting owner data, scan sessions, deletes, the **export → import round trip**, throttling a burst through the recorder, the whole pipeline driven by the fake scanner, and experiment mode against the pretend washer: each gate check refusing on its own, single-use tokens, journal entries, device errors, snapshots, pinned merges, the schema-2 backup round trip, reading a schema-1 backup, and **migrating a V1 database to V2 untouched**.
- **ScreenTour** (UI tests): taps through every screen with the pretend devices (including look-alike grouping, the finder, and a pretend iPhone that changes its address every 30 seconds) and attaches a screenshot of each to the test result.

In Xcode, ⌘U runs BLEScannerTests. BLECore's tests run from its package (open `BLECore/Package.swift`, or use `swift test`).

## What's built

All eight Part 1 stages, plus Part 2's address storage and Route A address finder. The design's "done when" table maps to code like this:

| Stage | Where |
|---|---|
| 1. Scanner and list | `Bluetooth/` (`BLEScanning` protocol, `CoreBluetoothScanner`, `FakeScanner`), `UI/List/NearbyView.swift`. Bluetooth-off, unauthorised, unsupported and resetting each show a message. |
| 2. Profiles | `Persistence/SchemaV1.swift` (versioned schema V1 + migration plan), `Persistence/Persistence*.swift`, `Services/SightingRecorder.swift`. Merge suggestions in `BLECore/Identity`. |
| 3. Detail and labels | `UI/Detail/`, bundled SIG names in `BLECore/Resources`, `CategoryGuesser` (editable per device). |
| 4. Connect and GATT | `Bluetooth/CoreBluetoothGATTSession.swift`, `UI/GATT/`. Connect needs a confirmation tap; values show as hex, text and numbers; notifications stream into a timestamped log. |
| 5. Highlighter and graph | `BLECore/Diff/ByteChangeTracker.swift`, `UI/Detail/BroadcastSection.swift` (byte grid), `UI/Charts/SignalSection.swift`. |
| 6. Location and map | `Services/LocationProvider.swift`, `UI/Map/HistorySection.swift`. Works with location denied. |
| 7. Timeline | `BLECore/Timeline/PresenceTimeline.swift`, `UI/Timeline/PresenceSection.swift`. Shows "not scanning" separately from "not in range". |
| 8. Export and controls | `BLECore/Export/`, `Services/ExportFiles.swift`, Settings → Export / Import backup / Clean up / Delete everything, storage use. |
| Address changes | `BLECore/Identity/RotationLinker.swift`, used by `SightingRecorder`. A new peripheral ID that appears just as a look-alike goes quiet joins that device's row and profile. Split wrong ones off on the device page (`Persistence.splitOff`). |
| Closest first | `BLECore/Locator/Proximity.swift` (`DistanceEstimator`), the Nearby list's default sort. Nameless look-alikes are grouped. |
| Finder | `UI/Finder/FinderView.swift`, `Services/FinderFeedback.swift`, `SignalMeter` and `DirectionSweep` in BLECore: beeps and vibration that speed up as the signal gets stronger, and a compass sweep that points to the strongest direction. |
| E1 Experiment mode and pin | Settings → Experiment mode (off at every launch and whenever the app leaves the screen; shows the safety checklist each time). “My device” pin on the device page. `Persistence/SchemaV2.swift` (schema V2 + lightweight migration from V1). |
| E2 Write panel | `Bluetooth/ExperimentWriter.swift` (the only file that writes), `BLECore/Experiment/` (hex input, firmware blocklist, write-risk labels, gate, tokens), `UI/Experiment/WritePanelView.swift`. |
| E3 Snapshots | `GATTModel.takeSnapshot`, `UI/Experiment/SnapshotViews.swift`: snapshot, compare, button-press test, automatic snapshots around each write. No pin or experiment mode needed. |
| E4 Journal | `ExperimentEntry` model, `UI/Experiment/JournalView.swift`. In the JSON export (schema 2) and Import backup. |
| E5 Stepper | `StepperSession`/`StepperMode` in BLECore, `UI/Experiment/StepperView.swift`. Follow-the-trace logic (`TraceFollower`) is built and tested; its screen waits for Stage T. |
| T Official-app trace | Known commands (entered by hand) on a pinned device's page: built. The capture importer, parser and conversation viewer wait for your capture (see the spec); `ReferenceTrace`/`TraceStep` are already in schema V2. |
| P2.1 Address storage | `AddressRecord` model, shown on the detail screen, in the JSON export. |
| P2.2 Address finder | `BLECore/Address/AddressFinder.swift` + IEEE OUI list; accept/dismiss on the detail screen. |
| P2.3 Route C spike | **Needs you**: see [docs/route-c-spike.md](docs/route-c-spike.md). |
| P2.4 Route C importer | Not built: it is gated on the spike passing, as the design says. |

## Architecture (short version)

```
CoreBluetoothScanner ──Discovery stream──▶ SightingRecorder (actor) ──4×/s──▶ LiveDeviceStore ──▶ SwiftUI
   (private queue)                           │  ThrottlePolicy
                                             └──batches every 1.5 s──▶ Persistence (@ModelActor) ──▶ SwiftData
```

- **BLECore** is a Swift package that uses only Foundation. All the logic that is easy to get wrong lives there, so it runs with `swift test` on the Mac.
- CoreBluetoothScanner turns CoreBluetooth's untyped `advertisementData` into a Sendable `AdvertisementSnapshot` on its own queue. CoreBluetooth objects never leave `Bluetooth/`.
- **Writing is confined to one file.** The `BLEScanning` / `GATTSession` protocols still have no write method. Experiment mode's `ExperimentWriter` is the only code that sends bytes, and a test fails if the text `writeValue(` appears in any other file. The writer checks the gate itself at the moment of writing (experiment mode, the pin, the firmware blocklist, a single-use confirmation token for that exact request, and the “I understand” tick for risky labels) using facts it fetches itself.
- Swift 6 language mode with complete concurrency checking.

## Decisions I made that the design left open (change freely)

- **Minimum iOS 18**, not 17. It allows SwiftData's `#Index` (sightings are queried by profile and time) and `Mutex`. Your phone runs iOS 27, so this costs nothing.
- **Child records point at their profile by `profileID`**, not by SwiftData relationships. Busy devices can have tens of thousands of sightings; plain IDs keep queries simple and make a merge one field change. Every sighting keeps its peripheral ID, so a merge can always be split again. Deleting a profile deletes its children explicitly.
- **UI reads go through the persistence actor**, refreshed every few seconds, rather than `@Query`. This sidesteps the design's worry about background saves showing up late in `@Query` views.
- **Throttle numbers:** unstarred devices are stored every 120 s (or on a payload change, at most every 30 s); starred every 10 s (2 s on change); the device open on screen every 2 s (1 s). Estimate: about 5–6 MB a day for 40 devices, around 40 MB at the 7-day retention. Tune these in `ThrottlePolicy.swift` after a real day of scanning.
- **Following address changes is automatic** (the original design said merges are never automatic; real-world use showed a crowd adds a "new device" every second). It is careful: a new ID waits 3 s, links only if the old one stopped exactly when the new one started, the broadcast layout matches, the signal is within 12 dB, and no other quiet look-alike fits about as well. If the old ID speaks again within a minute, the link is undone automatically. Every link can be split off by hand, and it can be turned off in Settings. Numbers are in `RotationLinker.Settings`.
- **Distance** uses a log-distance model: -60 dBm ≈ 1 m (corrected by advertised transmit power when present), path-loss exponent 2.2. It's shown rounded ("≈ 3 m") and as a band (Right here / Very close / Nearby / Far).
- **Nearby shows devices heard in the last minute** (5 minutes with "Include devices that left"). **Profiles hides passers-by** (heard for under 5 minutes, never starred or edited) behind a "Show passers-by" button.
- **Merge suggestions** need the same advertised name plus at least one more matching field, and the older profile must have gone quiet when the newer one appeared (two identical bulbs seen side by side are not suggested). A shared stable hardware address always suggests. "Not the same" remembers the pair.
- **Address types from Route A:** a vendor-prefix match is stored as "public", a random-static-looking one as "random static", anything else as "unknown". Only private (rotating) types are excluded from matching.
- **Import backup** skips profiles whose ID already exists, so importing twice is harmless.
- Categories from company IDs are matched on the bundled company *name* (e.g. "Bose", "Signify") rather than a hand-typed number table, which I found was easy to get wrong.

## Experiment mode: decisions I made (change freely)

The spec is [docs/ble-experiment-mode-spec.md](docs/ble-experiment-mode-spec.md). Where it left things to the builder:

- **Where things live:** the experiment mode switch, the firmware switch and the all-devices journal are in Settings. The pin, known commands, the device's journal and its snapshots are on the device page. Snapshots, the button-press test, subscribe-to-all and the **Write…** buttons are on the connection screen.
- **Timing:** after a write the app waits 2 s for a reaction, then reads back and takes the “after” snapshot.
- **Hex field limit:** whatever iOS reports as the maximum write length for the chosen write type.
- **Risky words:** the spec's list plus upgrade, reboot, flash, format and wipe. Words of three letters or fewer (ota, dfu, key) must be whole words, so “keyboard” and “rotation” don't count.
- **Bulk-transfer rule:** 50 or more writes of 100+ bytes in a row on one characteristic, within one connection.
- **The device's own descriptions** (descriptor 2901, e.g. “Factory reset”) are read during discovery and feed the risky-word check.
- **The “I understand” tick is a tick-box button**, not a switch. Switches on sheets over the live Nearby screen lost their taps in testing.
- **Address changes never join a pinned profile automatically**, because that would make a guessed ID writable. Merging into a pinned profile always asks, defaults to unpinned, and lists every ID before keeping the pin.
- **The pretend washer** (`WSH-2041` in the Simulator) has a status value that notifies, a command it reacts to, a “Factory reset” setting (labelled suspicious) and a Nordic DFU channel (blocked), so every part of experiment mode can be tried without the real washer.

## Data sources

SIG names come from the Nordic Semiconductor bluetooth-numbers-database (MIT) plus the Bluetooth SIG member-UUID list. Vendor prefixes come from the IEEE OUI registry. Details are in [BLECore/Sources/BLECore/Resources/README.md](BLECore/Sources/BLECore/Resources/README.md).

## Regenerating the Xcode project

The project is generated by [XcodeGen](https://github.com/yonaskolb/XcodeGen) from `project.yml`, and the generated `.xcodeproj` is committed. If you add files in Xcode they just work; if you edit `project.yml`, run `xcodegen generate`.
