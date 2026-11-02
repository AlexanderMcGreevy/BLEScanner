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

- **BLECore** (41 tests, runs on the Mac in under a second): advertisement parsing, names and company decoding, value interpretation, the changing-byte tracker, fingerprints and merge suggestions, category guess, throttle and retention rules, merge/undo of owner data, presence timeline, address finder, JSON/CSV export, and the **read-only check**, which fails if any source file contains a call that writes to a device.
- **BLEScannerTests** (11 tests, Simulator): the database and recorder against an in-memory store. Covers auto-profiles surviving a relaunch, location stamping, merge suggestions, **merge then undo losing nothing**, retention never deleting owner data, scan sessions, deletes, the **export → import round trip**, throttling a burst through the recorder, and the whole pipeline driven by the fake scanner.
- **ScreenTour** (UI test): taps through every screen with the pretend devices and attaches a screenshot of each to the test result.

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
- **Read-only rule:** the `BLEScanning` / `GATTSession` protocols have no write method, and a test fails if the text `writeValue(` appears in any source. Subscribing to notifications is the one documented exception.
- Swift 6 language mode with complete concurrency checking.

## Decisions I made that the design left open (change freely)

- **Minimum iOS 18**, not 17. It allows SwiftData's `#Index` (sightings are queried by profile and time) and `Mutex`. Your phone runs iOS 27, so this costs nothing.
- **Child records point at their profile by `profileID`**, not by SwiftData relationships. Busy devices can have tens of thousands of sightings; plain IDs keep queries simple and make a merge one field change. Every sighting keeps its peripheral ID, so a merge can always be split again. Deleting a profile deletes its children explicitly.
- **UI reads go through the persistence actor**, refreshed every few seconds, rather than `@Query`. This sidesteps the design's worry about background saves showing up late in `@Query` views.
- **Throttle numbers:** unstarred devices are stored every 120 s (or on a payload change, at most every 30 s); starred every 10 s (2 s on change); the device open on screen every 2 s (1 s). Estimate: about 5–6 MB a day for 40 devices, around 40 MB at the 7-day retention. Tune these in `ThrottlePolicy.swift` after a real day of scanning.
- **Merge suggestions** need the same advertised name plus at least one more matching field, and the older profile must have gone quiet when the newer one appeared (two identical bulbs seen side by side are not suggested). A shared stable hardware address always suggests. "Not the same" remembers the pair.
- **Address types from Route A:** a vendor-prefix match is stored as "public", a random-static-looking one as "random static", anything else as "unknown". Only private (rotating) types are excluded from matching.
- **Import backup** skips profiles whose ID already exists, so importing twice is harmless.
- Categories from company IDs are matched on the bundled company *name* (e.g. "Bose", "Signify") rather than a hand-typed number table, which I found was easy to get wrong.

## Data sources

SIG names come from the Nordic Semiconductor bluetooth-numbers-database (MIT) plus the Bluetooth SIG member-UUID list. Vendor prefixes come from the IEEE OUI registry. Details are in [BLECore/Sources/BLECore/Resources/README.md](BLECore/Sources/BLECore/Resources/README.md).

## Regenerating the Xcode project

The project is generated by [XcodeGen](https://github.com/yonaskolb/XcodeGen) from `project.yml`, and the generated `.xcodeproj` is committed. If you add files in Xcode they just work; if you edit `project.yml`, run `xcodegen generate`.
