# BLE Scanner for iPhone: Design

Date: 2026-11-02. Status: draft for the owner's review. Planning only; nothing has been built.

## Intent and the why

The owner is curious how the Bluetooth Low Energy (BLE) devices in their home actually work (smart gadgets, speakers, sensors and so on) and wants to find out by building their own iPhone app. It is a hobby and learning project, chosen over off-the-shelf tools such as nRF Connect or LightBlue because building it is part of the fun. They want to see as much data about each device as the phone can reveal ("basically everything I can"), and to have each device remembered as a saved profile across scans.

Simple and understandable beats feature-packed. The code should be something the owner can read and learn from.

## Goals

- Scan continuously and list every nearby BLE device with live signal strength.
- Save a profile per device that persists across app launches and scans.
- For each device, show everything it broadcasts without connecting, and (on request) everything it exposes after connecting.
- Help the owner work out what a device's data means (labels, byte-change highlighting, live values).
- Log where and when each device was seen.
- Let the owner export data and add their own notes.

## Non-goals

- No cloud, accounts, sync or analytics. All data stays on the phone.
- No writing to or reconfiguring devices in v1 (see anti-goals). Writing is a possible later feature.
- Not an App Store product. No polish for strangers, no onboarding, no localization.
- No Android, no iPad-specific layout.
- No attempt to defeat iOS limits (limited background scanning). Hidden hardware addresses are addressed only in Part 2, and only through the two routes described there; no private Apple APIs, no jailbreak, no extra hardware.

## Anti-goals (what would count as failure even if it technically works)

These are the designer's guesses at the owner's anti-goals; the owner said "idk" when asked.

1. **Data loss or duplicates:** a saved profile vanishing, or one physical device splitting into many profiles because iOS gave it a new ID.
2. **A wall of unlabeled numbers:** everything is shown but nothing is labeled, grouped, or searchable.
3. **Altering the owner's devices:** the app only listens and reads. It never writes values to a device or changes its configuration.
4. **Tracking other people:** scans will pick up neighbors' devices. Data never leaves the phone, and the owner can delete any profile or everything.

## Constraints (iOS facts that shape the design)

- **Real hardware addresses are hidden.** CoreBluetooth gives each device a per-phone, per-app UUID (`CBPeripheral.identifier`). It is usually stable for the same phone and app, but can change after reinstalling the app or resetting Bluetooth or network settings.
- **Some devices rotate their own address on purpose** (AirTags, iPhones, AirPods and many trackers). To the app they will look like new devices every few minutes. Profiles for these will fragment; this is expected and should be handled gracefully (see Profiles).
- **Only some raw broadcast data is exposed.** The `advertisementData` dictionary offers local name, manufacturer data, service UUIDs, service data, overflow and solicited service UUIDs, TX power level, and a connectable flag. Raw packet bytes, packet type and the real address are not available.
- **Connected data needs a connection.** After connecting, the app can discover services, characteristics and descriptors, read values, and subscribe to notifications. Some characteristics need pairing; iOS shows its own pairing prompt and some reads will fail with an authentication error. The app should show that error plainly and move on.
- **Background scanning is limited.** In the background iOS only scans for specified service UUIDs and merges repeat sightings, so continuous logging requires the app to be open in the foreground (v1 assumption).
- **The iOS Simulator has no Bluetooth.** The app must run on a physical iPhone to scan at all.
- **Apple developer account:** the owner has a paid Apple Developer Program account, so installs on their iPhone do not expire after a week (as free-account installs do), and Apple's developer downloads, including the Bluetooth logging profile for Route C, should be available to them. Whether the profile works on iOS 27 is still to be learned in the spike.
- **Permissions:** Bluetooth ("always" usage description string is required) and location when-in-use (for geotagging sightings).

## Decisions

Decided by the owner:

- Platform: iPhone, built in Xcode (already installed and used by the owner).
- Display as much data as possible about each device.
- Save devices as profiles keyed on the IDs Apple provides.
- Included features (all seven, chosen by the owner): changing-byte highlighter, plain-English labels, live value viewer, signal graph, presence timeline, export, notes and nicknames.
- Location and category are included as best-effort extras.
- Part 2 (real hardware addresses) is built from two routes: (A) an address finder that looks inside what devices broadcast and expose, and (C) importing the phone's own Bluetooth capture. No purchases, no Mac required. Manual address entry was offered and not chosen (the existing notes field can hold a typed address).
- This document is planning only. The owner will hand it to another device later to do the building.

Designer's calls (the owner has not specifically agreed to these; change freely):

- Swift and SwiftUI, with Apple's CoreBluetooth, CoreLocation, MapKit, Swift Charts and SwiftData.
- Minimum iOS version 17 (required for SwiftData; the owner's phone version has not been confirmed).
- Read-only: reading values and subscribing to notifications are allowed; writing characteristics is not. (Subscribing technically writes a small flag on the device to turn notifications on, which is harmless and necessary.)
- Foreground-only scanning in v1.
- Wrap CoreBluetooth behind a small protocol so a fake scanner can feed canned data for tests and SwiftUI previews.
- Store a sighting only when something changed (payload changed, or at most once every few seconds per device), not every packet, so the database stays small.
- **Every device seen gets a profile automatically** (the owner said devices "should save as profiles"). The list's "saved" marker means the owner has starred it. Profiles that were seen only briefly (default: fewer than a handful of sightings, not seen for 24 hours) are pruned automatically, which keeps neighbors' devices and rotating-address junk from piling up. **A profile is never pruned if it is starred or holds anything the owner entered or the app read from it**: a nickname, notes, a category override, a GATT snapshot, a saved log, an accepted address, or a merge record. Separately, all sightings of unstarred profiles are deleted after a fixed retention period (default 7 days), however many sightings there are, so a neighbor's device that is always in range cannot build up a long location history (anti-goal 4). Sightings are logged for every profile, starred or not, so graphs, maps and timelines have history from before the owner stars a device, within that retention period.
- **Connecting is always an explicit tap, on any device, with a confirmation** ("Connecting can trigger a pairing prompt and may briefly interrupt the device's own app"). There is no ownership gate in v1.
- **What the app reads after connecting is saved**: a snapshot of the service/characteristic tree and the last value seen for each characteristic are stored on the profile and included in the full JSON export. Live notification logs are kept only for the current session unless the owner taps "save this log".
- **The presence timeline only covers times the app was scanning.** Time when scanning was not running is shown as a gap ("not scanning"), never as "device absent". Real all-day presence would need background scanning and is out of scope for v1.

## Feature design

### Screen 1: Nearby devices
Live list of everything in range: name (or "no name"), shortened ID, signal strength in dBm, last-seen time, saved/new marker, and a category guess. Sort by signal strength or last seen; search; filter to saved only. Scanning runs with duplicates allowed so the signal numbers update live.

### Screen 2: Device detail
- **Broadcast section:** name, signal strength, TX power, connectable flag, service UUIDs, service data and manufacturer data as raw hex, with company name decoded.
- **Changing-byte highlighter:** keep the last N payloads per device; for each byte position, highlight bytes that have changed, and show how often. Handle payloads that change length.
- **Connect button, then GATT explorer:** tree of services, characteristics and descriptors, with properties (read, write, notify) shown. Read what can be read.
- **Live value viewer:** for readable or notifying characteristics, show each value as hex, ASCII text and number (several integer interpretations) side by side, with a timestamped log.
- **Signal graph:** RSSI over time (Swift Charts).
- **History and place:** first/last seen, times seen, map pin of where the signal was strongest.
- **Presence timeline:** when this device was in range, by day.
- **Notes and nickname**, editable.
- **Export** this device's profile and log.

### Plain-English labels
Bundle a local copy of the Bluetooth SIG assigned numbers (service UUIDs, characteristic UUIDs, company identifiers). The first two bytes of manufacturer data are the company identifier (little-endian). Show "Battery Service" and "Made by Govee" in place of bare hex, with the raw value always available alongside.

### Profiles
A profile has: ID(s) seen, nickname, notes, category, fingerprint, and its sightings. The fingerprint is name, service UUIDs, company identifier and payload shape. When a new ID appears that closely matches an existing profile's fingerprint, the app suggests a merge and never merges automatically (anti-goal 1). The owner can merge and split profiles manually. Rotating-address devices are expected to produce many short-lived profiles; offer a way to hide or bulk-delete them.

### Category guess
A simple table from service UUIDs and company IDs to categories (Audio, Lighting, Sensor, Tracker, Phone/Wearable, Unknown). Always labeled as a guess and editable by the owner.

### Location
Stamp each stored sighting with the phone's location at that moment (when-in-use permission). The phone's position is a rough proxy for the device's, since BLE range is short. The map shows the sighting with the strongest signal as the device's likely spot.

### Export
Share sheet (ShareLink) with JSON (full fidelity) and CSV (sightings). Per device and for everything.

### Privacy controls
Delete one profile, or everything. Nothing is sent off the phone.

## Suggested build order

1. Project setup, permissions, scanner wrapper plus fake scanner. Nearby-devices list with live signal.
2. Persistence: profiles and sightings; fingerprint and suggested merge.
3. Device detail, broadcast section, SIG labels and company decoding, category guess.
4. Connect, GATT explorer, live value viewer.
5. Changing-byte highlighter and signal graph.
6. Location stamping and map.
7. Presence timeline.
8. Export, notes and nicknames, delete controls.

Each stage should leave the app runnable on a real iPhone. Part 2 comes after all of these; see the Part 2 section.

## Part 2: Real hardware addresses

Goal: attach each device's real Bluetooth (MAC) address to its profile where possible, and use it as a stronger way to recognize the same device when iOS changes its ID. Both routes run entirely on the phone with free tools. Part 2 starts only after Part 1 works.

Honest limits: no route here gives live real addresses for every device. Devices that rotate their address on purpose (AirTags, iPhones, AirPods, many trackers) have no stable real address to find. For those, an address from a capture is only the address at that moment.

### Address storage (shared by both routes)
A profile can hold several addresses, each with: the address, its type (public, random static, resolvable private, non-resolvable private; the capture route reports this, the finder route usually cannot), the source ("found in broadcast", "found in readable value", "from capture import"), a confidence label, and when it was recorded. Public and random-static addresses count as a stable match key; the private/rotating types are stored but flagged "rotates" and not used as a match key. As with Part 1, an address match only ever produces a suggested merge, never an automatic one.

### Route A: address finder (build first)
While scanning, and on any characteristic values read after connecting, look for 6-byte sequences that could be an address, in both byte orders, inside: manufacturer data, service data, the device name (some devices put the last bytes of their address in the name, e.g. a trailing "9C1A"), and readable values.
- Confidence: "likely" when the first 3 bytes match a known vendor prefix (bundle the IEEE OUI list) that agrees with the company ID or name, or when the same candidate appears consistently across many sightings; otherwise "possible". Partial matches (name suffix only) are shown as "partial". Nothing from Route A is ever labeled "confirmed".
- A candidate is shown on the device detail screen with the bytes it came from highlighted, and the owner can accept it (saved with its source and confidence) or dismiss it.

### Route C: import the phone's own Bluetooth capture (spike first)
**This route is gated on a feasibility spike. Do not build the importer until the spike passes. If it fails, Part 2 is Route A only.**

Spike (throwaway, a few hours): on the owner's iPhone 14 (iOS 27), install Apple's Bluetooth logging profile (the owner's paid developer account should give access to it), scan with the Part 1 app, produce a diagnostic archive on the phone per Apple's instructions, and share it to Files without a Mac. Pass criteria: the archive contains a Bluetooth HCI capture (Apple PacketLogger format or similar), and opening it on any tool shows LE advertising reports with real device addresses. Record the exact steps that work, and a sample file to use as a test fixture. None of this has been verified for iOS 27; current steps must be taken from Apple's own page for the profile.

If it passes, build:
1. A file importer (share sheet or document picker) accepting the archive or the extracted capture file.
2. An on-device parser for the capture format, reading only LE advertising report events: address, address type, signal strength, advertising bytes and timestamp. (Open-source parsers such as hciparse and btsnoop parsers are useful references for the file format; the event layout is defined in the Bluetooth Core specification.)
3. Matching: link a captured advertising report to a stored sighting when the advertising fields agree and timestamps are within a few seconds. The app never sees the raw advertising bytes (iOS hands it an already-parsed dictionary, with any scan-response data merged in), so compare field by field: manufacturer data, service data, service UUIDs and name, not one byte string. If more than one profile could match, show the possibilities and let the owner choose. Never auto-assign an ambiguous match.
4. Privacy handling: a capture contains everything the phone heard, including neighbors' devices, and may contain traffic from the owner's own paired accessories. The importer keeps only addresses for devices that match an existing profile, discards everything else, does not keep a copy of the file, and tells the owner this before the first import. Unmatched captured devices are not turned into profiles.

### Part 2 build order
1. Address storage on profiles (model change, display, export).
2. Route A finder and confirm/dismiss UI.
3. Route C spike. Stop here if it fails.
4. Route C importer, parser (unit tested against the spike's sample file), matching and privacy handling.

## Architecture

Everything in this section is the designer's proposal (the owner has not weighed in); the builder may change it where the code shows a better way, but should keep the rules marked **Rule**.

### Project layout
One Xcode project with one app target (working name "BLEScanner") plus one local Swift package, **BLECore**.

```
BLEScanner/
  BLEScanner.xcodeproj
  BLECore/                      Swift package. Foundation only: no CoreBluetooth, SwiftUI, SwiftData or CoreLocation.
    Sources/BLECore/
      Advertisement/            AdvertisementSnapshot and related value types
      Decoding/                 SIG UUID names, company IDs, value interpreter (hex / ASCII / integers)
      Diff/                     changing-byte tracker
      Identity/                 fingerprint, match scoring, category guess
      Address/                  address finder, OUI lookup            (Part 2, Route A)
      Capture/                  capture-file parser and matcher       (Part 2, Route C)
      Export/                   versioned JSON and CSV writers
      Resources/                SIG assigned numbers, OUI list
    Tests/BLECoreTests/         fixtures: sample payloads and, later, a real capture file
  BLEScanner/                   the app target
    App/                        app entry, dependency wiring
    Bluetooth/                  BLEScanning protocol, CoreBluetoothScanner, FakeScanner, GATTSession
    Persistence/                SwiftData models, store, migrations
    Services/                   SightingRecorder, ProfileResolver, LocationProvider, Exporter
    UI/                         List/, Detail/, GATT/, Charts/, Map/, Timeline/, Settings/
```

**Rule:** BLECore never imports an Apple framework other than Foundation. All the logic that is easy to get wrong (decoding, diffing, matching, parsing) lives there so it can be tested quickly on a Mac without a phone or Bluetooth. No third-party dependencies unless the owner agrees.

### Layers and data flow
```
CoreBluetoothScanner ──ScanEvent stream──▶ SightingRecorder ──▶ LiveDeviceStore ──▶ SwiftUI (list/detail)
 (private queue)         (Sendable values)   (actor)        └─▶ batched writes ──▶ SwiftData store
                                                  ▲
                                          ProfileResolver, LocationProvider
```

1. **Bluetooth layer.** A protocol `BLEScanning` exposes: scanner/authorization state, an `AsyncStream` of scan events, `connect`, service/characteristic discovery, `read`, and `subscribe`. `CoreBluetoothScanner` implements it with one `CBCentralManager` whose delegate runs on its own serial queue. `FakeScanner` replays scripted events for previews and tests. **Rule:** `CBPeripheral`, `CBCharacteristic` and other CoreBluetooth objects never leave this layer; everything above uses small `Sendable` value types and the peripheral's UUID. **Rule (read-only):** the protocol has no write method at all, which makes writing to a device hard to do by accident. This is not an absolute barrier, because code inside the Bluetooth layer holds the CoreBluetooth objects and could call a write on them. So add an automated check (a unit test or a build-phase script) that fails if `writeValue(` appears anywhere in the sources. Subscribing (turning notifications on) is the only thing that touches the device, and it is a documented exception.
2. **SightingRecorder (actor).** Consumes scan events, keeps the latest state per device in memory, and decides what gets stored. It pushes UI updates to `LiveDeviceStore` at a coalesced rate (a few times per second, not per packet) so the list stays smooth. It sends database writes in batches (one transaction every second or two).
3. **ProfileResolver.** Pure logic in BLECore that maps a peripheral ID to a profile, decides when a new profile is needed, and computes merge suggestions from fingerprint and (Part 2) stable addresses. It never merges on its own. It runs **inside the persistence actor** (see below), not as a separate actor, so two profiles cannot be created for one new ID within a batch.
4. **Persistence.** SwiftData with a single background `ModelActor` that receives batches from the recorder, runs the resolver, and does all writes. The UI may read history with `@Query` and small limited fetches. There is deliberately no `Store` abstraction over SwiftData; if SwiftData proves too slow or awkward, change it then. Check on a real phone that saves from the background actor show up promptly in `@Query` views (older iOS versions were slow to refresh).
5. **LocationProvider.** Thin wrapper over `CLLocationManager` (when-in-use, modest accuracy such as 100 m to save battery); hands the latest fix to the recorder. The app works fully with location denied.
6. **UI.** SwiftUI with the `@Observable` model. Screens read from `LiveDeviceStore` (live data) and from the store (history). No Bluetooth calls inside views; `@Query` for read-only history lists is fine.

### Data model (SwiftData)
- **DeviceProfile**: id, nickname, notes, category (guessed value plus owner override), isStarred, firstSeen, lastSeen, sightingCount, fingerprint fields, relationships to the records below. An optional JSON snapshot of the GATT tree and last-read values.
- **PeripheralIDRecord**: one iOS peripheral UUID belonging to a profile (a profile can have several after merges or ID changes).
- **Sighting**: profile, the peripheral ID it was seen under, timestamp, RSSI, optional location (lat, lon, accuracy), and a reference to a **Payload**.
- **Payload**: one distinct advertisement payload (name, manufacturer data, service data, service UUIDs, TX power, connectable flag), stored once and shared by every sighting that carried it, identified by a hash. Deleting old sightings never deletes a payload that is still referenced, so no sighting's payload can be lost or become unreconstructable.
- **ScanSession**: start and end time of each period the app was actually scanning, written by the recorder from Stage 2 on. The presence timeline needs this to tell "not scanning" from "device absent"; treat a gap shorter than the longest throttle interval as no gap.
- **MergeRecord**: written whenever two profiles are merged; stores the absorbed profile's own fields (nickname, notes, category, star, addresses, GATT snapshot) so a merge can be fully undone.
- **AddressRecord** (Part 2): address, type, source, confidence, timestamp.
- **SavedLog**: a live value log the owner chose to save (characteristic, entries).
- Deleting a profile deletes everything under it.
- **Rule:** **every merge can be undone.** Each sighting records the peripheral ID it came from, so sightings can be split back apart by ID, and the MergeRecord restores the absorbed profile's own fields (nickname, notes, addresses and so on). This is the main protection against anti-goal 1; a test must merge two profiles that have notes and addresses, undo it, and check nothing is lost.
- **Rule:** use SwiftData's versioned-schema support from the first release (schema V1 defined in Stage 2) so later model changes never lose data. Keep the full JSON export and a matching **Import backup** action as the recovery path; a round-trip test (export, import into an empty store, compare) keeps that claim honest.
- Give the peripheral UUID a uniqueness constraint (`@Attribute(.unique)`) so two profiles can never be created for the same new ID.

### Storage and throughput
A busy house plus neighbors can mean dozens of devices advertising many times per second. The recorder must not write every packet. The default throttle is per device: store a sighting when the payload changes, or after a minimum interval since the last stored one (longer for unstarred devices, shorter for starred ones and for the device currently open on screen). Pick the numbers from an estimate so that a full day of scanning stays within a modest size, show current storage use in Settings, and delete sightings of unstarred profiles after a fixed retention period (default 7 days, regardless of how many there are). The exact intervals are the builder's to choose and tune on a real phone.

### Concurrency
Swift 6 language mode with strict concurrency checking. Data crosses between actors only as `Sendable` value types. CoreBluetooth's `advertisementData` is an untyped dictionary, so the scanner converts it into a Sendable `AdvertisementSnapshot` right on its own queue. The scanner turns delegate callbacks into an `AsyncStream` with a bounded buffering policy (newest events win) so a burst of packets cannot grow memory without limit. The recorder and the persistence actor are the only actors; only UI state lives on the main actor. Newer Xcode project templates may default new code to main-actor isolation, which changes how these types must be declared; the builder should check the project's default isolation setting at the start. Handle scanner states explicitly (Bluetooth off, permission denied, unsupported, resetting) and show a clear message for each.

### Screen behavior
While scanning, the idle timer is disabled by default (a Settings toggle) because scanning only runs in the foreground. No background modes or special entitlements in v1; the only declared capabilities are the Bluetooth and location usage descriptions.

### Export
Versioned JSON (a `schemaVersion` field, full fidelity, enough to rebuild the database) and CSV (sightings). Written to a temporary file and offered through `ShareLink`. "Export all" and per-device export are separate actions. A matching **Import backup** action reads the full JSON back into an empty or existing store.

### Part 2 fit
`AddressFinder` and `CaptureParser`/`CaptureMatcher` are pure functions in BLECore with fixture-based tests. The app target only adds the file importer and the confirm/dismiss UI. The capture's matching step takes stored sightings in and returns candidate matches; it never writes to the database itself, and it returns only matched results, so unmatched captured devices never leave the matcher. The importer in the app target is responsible for the rest of the privacy rule: it deletes any temporary copy of the imported file once matching is done and keeps nothing but the confirmed addresses.

### Test architecture
- **BLECore:** unit tests run with `swift test` on the Mac. Fixtures are fixed sample payloads, and later a real capture file from the owner's phone.
- **Recorder, resolver and store:** tests drive `FakeScanner` into an in-memory SwiftData container and assert on what was stored (throttling, auto-profiles, merge and split, pruning).
- **UI:** SwiftUI previews run on `FakeScanner`.
- **On the phone:** a short manual checklist per stage, written by the builder, because Bluetooth cannot be tested in the Simulator.

## Instructions for the builder

These apply to whoever (or whatever) builds this, including an AI assistant.

1. **Use Claude Code on the Mac with Xcode, not a plain chat.** A plain chat cannot compile or run the app; the owner would have to copy files in by hand.
2. **Work one stage at a time**, in the order given in "Suggested build order". At the end of each stage: run the unit tests, build for the Simulator to check it compiles, commit, then tell the owner exactly what to try on the iPhone and **stop until the owner confirms**. Do not start the next stage early.
3. **Confirm iPhone API details against Apple's current documentation** before depending on them; the technical facts in this document were written from memory and were not verified for iOS 27. The ones most worth checking: what `advertisementData` actually contains, the behavior of `allowDuplicates` scanning in the foreground, background scanning limits, and which usage-description keys are required.
4. **Never add a way to write to a device.** See the read-only rule in Architecture.
5. **Keep the code readable**: the owner is building this to learn. Short comments where a Bluetooth concept first appears (advertising, services, characteristics, RSSI). No clever abstractions beyond those in Architecture.
6. **No scope creep.** Features not in this document, third-party packages, and background-mode work go back to the owner as questions.
7. **Things only the owner can do**: choose the signing team in Xcode, install onto the iPhone, grant the Bluetooth and location permission prompts, and (Part 2, Route C) install Apple's logging profile and perform the capture steps. Pause and give the owner exact steps for these.
8. **Start by creating a git repository** and keep this document in `docs/`.

### Done when, per stage
| Stage | Done when |
|---|---|
| 1. Scanner and list | On the real phone the list fills with nearby devices and signal values update live. Previews work with `FakeScanner`. Bluetooth-off and permission-denied states show a clear message. A BLECore test turns a sample `advertisementData`-style dictionary into an `AdvertisementSnapshot` with the expected fields. BLECore tests pass. |
| 2. Profiles | Quit and relaunch: profiles are still there and a returning device reappears under its profile. Schema V1 is defined as a versioned schema. In tests: a fake changed ID produces a merge suggestion; merging two profiles that have notes and addresses and then undoing it loses nothing; the throttle stores the expected number of rows for a scripted burst of packets; retention deletes old unstarred sightings but never a profile that has owner-entered data; scan sessions are recorded. |
| 3. Detail and labels | The detail screen shows every broadcast field, with raw hex always visible beside decoded names and the company. A category guess shows and the owner can override it. |
| 4. Connect and GATT | Connecting needs a confirmation tap. The service and characteristic tree appears for a real device, readable values show as hex, text and number, and notifications stream into a timestamped log. The scanner protocol has no write method, and the automated check that no source file contains `writeValue(` passes. |
| 5. Highlighter and graph | In tests with a scripted payload series, only the changing byte positions are flagged. The signal chart renders live data. |
| 6. Location and map | Sightings carry a location when permission is granted, and the app works normally when it is denied. The map shows the strongest sighting. |
| 7. Timeline | Using the recorded scan sessions, the presence timeline shows times the app was not scanning as "not scanning", not as "absent". |
| 8. Export and controls | JSON and CSV open correctly on a Mac. A JSON export imported into an empty store reproduces the same profiles and sightings (round-trip test). Nickname and notes persist. Deleting one profile and deleting everything both work. Storage use is shown in Settings. |
| P2.1 Address storage | Addresses show on profiles and appear in the JSON export. |
| P2.2 Address finder | On fixture payloads the finder reports the expected candidates with the right confidence label. Accept and dismiss work. |
| P2.3 Spike | The owner has a written, repeatable procedure and a sample capture file, or the route is dropped. |
| P2.4 Importer | The parser's tests pass on the sample file, matches link to the right profiles, ambiguous matches ask the owner, and unmatched devices, the file and any temporary copy of it are not kept. |

### Starting prompt for Claude Code
> Read `docs/ble-scanner-design.md` fully. Follow "Instructions for the builder". Create the git repo and the Xcode project and BLECore package as described in Architecture, then build Stage 1 only. When Stage 1 meets its "done when", commit, tell me what to test on my iPhone, and stop.

## Testing

- Pure logic (payload parsing, company-ID decoding, byte-change detection, fingerprint matching, category guess) gets unit tests using fixed sample payloads.
- UI is checked with the fake scanner in previews, and finally on a real iPhone near real devices.
- The Simulator cannot test scanning or connecting.

## Left to the builder

- Exact screen layout and visual style (a rough sketch exists: a list screen and a detail screen).
- Precise thresholds: how many payloads to keep for the highlighter, sighting-store throttling, merge-suggestion matching strictness.
- Data model details within SwiftData.
- Where to source the SIG assigned-numbers data (the Bluetooth SIG publishes it) and how to bundle it.

## Open items

- None blocking. (Resolved: the owner has a paid Apple Developer account.)

Resolved: the owner's phone is an iPhone 14 running iOS 27, so the iOS 17 minimum (SwiftData) is fine. The builder needs an Xcode version recent enough to include the iOS 27 SDK, and may set the minimum deployment target higher than 17 if it wants newer APIs.
- Confirm free Apple ID vs paid developer account.
