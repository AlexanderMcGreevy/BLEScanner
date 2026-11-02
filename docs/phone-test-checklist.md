# On-phone test checklist

Bluetooth can't be tested in the Simulator, so these are the checks to do on the iPhone. Each one matches a stage's "done when" in the design. Tick them off; anything that fails is worth a note for the next session.

Before you start: Xcode → BLEScanner target → Signing & Capabilities → pick your team, then Run on the phone.

## Stage 1: Scanner and list
- [ ] First launch asks for Bluetooth, then location. Allow both.
- [ ] The Nearby list fills with devices within a few seconds.
- [ ] Signal (dBm) and the bars update live. Walk away from a device and back to see them change.
- [ ] Turn Bluetooth off in Control Center: an orange message says Bluetooth is off. Turn it back on: scanning resumes.
- [ ] Settings → Privacy & Security → Bluetooth → turn BLE Scanner off, return to the app: the "isn't allowed" message shows. Turn it back on.
- [ ] Sort (signal / last seen / name), search, and "Starred only" all work.
- [ ] Pause/Scan button in the top left stops and restarts the list.

## Stage 2: Profiles
- [ ] Profiles tab lists every device heard, with "Seen N×".
- [ ] Star a device, quit the app (swipe it away), relaunch: the profile and star are still there, and the device reappears under the same profile (same nickname).
- [ ] If two profiles look like the same device, a "Possibly the same device" suggestion appears. Merge works, and Undo (on the device page under "Duplicates and merges") splits them back.

## Stage 3: Detail and labels
- [ ] Device page shows every broadcast field. Manufacturer data shows the company name *and* the raw hex. Service UUIDs show names *and* UUIDs.
- [ ] The category shows "Guess: …", and picking another category sticks.
- [ ] Nickname: type one, tap Done, go back: the list shows the nickname.

## Stage 4: Connect and GATT
- [ ] "Connect and explore…" asks for confirmation first.
- [ ] Connect to one of *your* devices (a speaker, a sensor, a fitness band). The service → characteristic tree appears with names.
- [ ] Readable values show as hex, text and numbers. A protected one shows its error in red and the app carries on.
- [ ] Subscribe on a "notify" characteristic (e.g. Battery Level, Heart Rate): values stream into "Log (N)". "Save this log" keeps it; it then appears on the device page under "Saved value logs".
- [ ] Back on the device page, "Last read" shows the saved tree.

## Stage 5: Highlighter and graph
- [ ] On a sensor that broadcasts readings (thermometers are best), the "Changing bytes" grid turns some bytes orange after a minute or two.
- [ ] "Signal strength → Live" draws a live line; "Stored (24 h)" shows the saved points.

## Stage 6: Location and map
- [ ] With location allowed, after a few minutes the device page shows a map with a pin where the signal was strongest.
- [ ] Turn location off for the app: scanning and saving still work (no map for new sightings).

## Stage 7: Timeline
- [ ] Presence shows green while a device is near, grey for times the app was scanning without hearing it, and pale for times the app wasn't open.

## Stage 8: Export and controls
- [ ] Settings → Export everything (JSON) → AirDrop or save to Files → open on the Mac: it's readable JSON with `"schemaVersion" : 1`.
- [ ] Export all sightings (CSV) opens in Numbers/Excel.
- [ ] Device page → Export this device works too.
- [ ] Import backup with the JSON you just exported: it says it skipped the profiles that already exist.
- [ ] Delete one profile (swipe on Profiles tab, or bottom of the device page). Settings → "Delete everything" empties the app.
- [ ] Settings → Storage shows the space used. Check it again after a full day of scanning, and note the number.

## Part 2: Addresses (Route A)
- [ ] On a device whose name ends in 4 hex characters (Govee and many cheap gadgets do this), the Hardware address section shows a "partial" candidate.
- [ ] Xiaomi-style sensors (LYWSD03MMC and similar) often carry their address in service data FE95. A "likely" candidate should appear after a few minutes.
- [ ] Accept and Dismiss both work; an accepted address appears in the JSON export.

## Things worth noting for tuning
- How big the database gets after a day (Settings → Storage).
- Whether the list stays smooth with many devices.
- Whether any device splits into many profiles that *aren't* phones, AirPods or trackers.
