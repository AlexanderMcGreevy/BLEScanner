# Route C spike: can the iPhone capture its own Bluetooth traffic?

**Status: not done. It needs you and your iPhone.** The Route C importer (Part 2, step 4) is only built if this passes. If it fails, Part 2 stays Route A only, which is already built.

## Goal

Find out whether an iPhone 14 on iOS 27 can record a Bluetooth packet capture, using Apple's Bluetooth logging profile and no Mac, that contains **LE advertising reports with real device addresses**.

## Steps (check Apple's current page first)

Apple publishes the steps at developer.apple.com → Bug Reporting → Profiles and Logs → **Bluetooth** (for iOS). Follow that page; these steps are from memory and have not been checked for iOS 27.

1. On the iPhone, sign in at developer.apple.com/bug-reporting/profiles-and-logs/ with your developer account, and download the **Bluetooth for iOS** logging profile.
2. Settings → General → VPN & Device Management (or "Profile Downloaded" at the top of Settings) → install it. Reboot if asked.
3. Open BLE Scanner and scan near a few of your devices for a couple of minutes.
4. Trigger a sysdiagnose: press and hold **both volume buttons + the side button** for about 1–1.5 seconds (a short vibration confirms it). Wait about 10 minutes.
5. Settings → Privacy & Security → Analytics & Improvements → Analytics Data → find the newest `sysdiagnose_….tar.gz`. Share it to Files (or AirDrop it to yourself).
6. In Files, tap the archive to expand it. Look for a Bluetooth capture, something like `logs/Bluetooth/…*.pklg` (PacketLogger format) or a `btsnoop` file.

## Pass criteria

- [ ] The archive contains a Bluetooth HCI capture (`.pklg`, `.btsnoop`, or similar).
- [ ] Opened in a viewer (Wireshark opens `.pklg` and btsnoop on any computer), it shows **LE Advertising Report** events with device addresses.
- [ ] At least one of those addresses belongs to a device you recognise (match by name or manufacturer data).

## Write down

- The exact steps that worked (they change between iOS versions).
- File name and path inside the archive, and its size.
- Keep one capture as a **test fixture**. Save it as `BLECore/Tests/BLECoreTests/Fixtures/sample-capture.pklg`, ideally from a short session near only your own devices, because a capture contains every device the phone heard, including neighbours'.

## If it passes, the next session builds

1. A file importer (share sheet / document picker) for the archive or the extracted capture.
2. A parser in `BLECore/Capture/` that reads only LE advertising report events (address, address type, RSSI, advertising bytes, timestamp), unit tested against the fixture.
3. Matching to stored sightings field by field (manufacturer data, service data, UUIDs, name) within a few seconds, asking you when more than one profile could match.
4. Privacy: keep only addresses for matched profiles, delete the file and any temporary copy, and explain this before the first import.

The data model already supports it: `AddressSource.fromCaptureImport` and `AddressConfidence.confirmed` exist, and the address storage and display are in place.
