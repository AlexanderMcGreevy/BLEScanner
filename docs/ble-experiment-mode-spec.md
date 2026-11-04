# BLE Scanner: Experiment Mode (addition to the existing app)

Date: 2026-11-03. Status: draft for the owner's review. Planning only; nothing has been built.

This is an **addition** to the existing BLE Scanner app described in `ble-scanner-design.md` (the "base design"). The builder needs both the base design and the existing app's code. Where this document and the base design disagree, this document wins, but only for the features described here. Everything else in the base design still applies, including its architecture rules (BLECore stays Foundation-only, Swift 6 strict concurrency, one stage at a time, readable code).

## Intent and the why

The owner has an old washing machine that no longer runs. Its display still lights up, and it has Bluetooth. The owner wants to learn how Bluetooth works by getting the washer to react to something their own app sends it, and hopes that eventually means starting a cycle.

The owner is a beginner and the washer's brand and model are unknown (the labels are worn off). The owner does not know whether the washer ever had a phone app. Nobody has documented what this washer's data means. The way to learn it is experiments: change something on the washer, see what changes in the data, send a guess, see what happens.

The base app can only listen. This addition makes it a safe place to experiment: pick out the owner's own device, see what it exposes, send bytes to it one deliberate step at a time, and keep a record of what was sent and what happened, so the owner learns from every attempt.

The owner is away from home most of the time. The owner writes the specs and has Claude build them in the background, then tries the result on the washer when home. So everything here has to be buildable and testable without the washer present, and each stage has to end with a clear thing to try at home.

## What "success" means (a ladder)

1. The washer is identified and everything it exposes is listed (base design Stages 1 to 4 already do this).
2. Reading values and watching them change when the owner presses the washer's buttons.
3. Writing a value and seeing any reaction (a different screen, a beep, a changed readout, an error from the washer).
4. Starting a cycle. **This may not be possible.** The washer does not run, so its motor or board may be broken. The owner's own words: "anything would be good". Reaching rung 3 counts as a real success.

## Goals

- Let the owner deliberately send bytes to a writable characteristic on their own device, with clear protection against doing it by accident or to the wrong device.
- Make it easy to see what changed on the device after each experiment (snapshots and comparison).
- Keep a journal of every experiment so patterns can be found later.
- Block the writes most likely to damage a device (firmware-update channels) unless the owner jumps through an extra hoop.
- Label every write with how much evidence there is that it is safe, and block or add friction to the riskiest ones. (This reduces risk; it cannot prove a write is harmless.)
- If the washer has an official phone app, capture its conversation with the washer (Stage T) so the owner can see the correct sequence of steps and start from real, known commands instead of guesses.

## Non-goals

- No automatic or looping writes. No fuzzing. Every write is one tap from the owner (see Decisions for the stepper).
- No writing to any device the owner has not explicitly marked as theirs.
- No cloud, accounts or sync. All data stays on the phone, as in the base design.
- No Bluetooth Classic support (see Constraints).
- No support for a washer "profile" that hides the raw bytes. The goal is learning, so raw bytes stay visible.
- No hardware purchases, no jailbreak, no private Apple APIs.
- No promise to detect destructive writes. The app reports evidence (the write-risk label); it cannot know what an unknown value does, and it cannot see physical consequences such as the motor starting or water flowing.

## Anti-goals (what would count as failure even if it technically works)

These are the designer's guesses; the owner said "idk" to this kind of question.

1. **A write goes to the wrong device**, such as a neighbor's speaker or a smart lock, because the nearby list is long and similar names look alike.
2. **A write bricks the washer** by landing on a firmware-update (OTA/DFU) channel.
3. **A write quietly repeats**, loops, or fires in the background without the owner knowing.
4. **Experiments leave no trace**, so a lucky result cannot be reproduced and nothing is learned.
5. **A write starts the motor or water** while the owner is not ready for it.
6. **The base app's read-only protection is weakened for everything**, not just the owner's device. Writing must stay confined to one small, auditable place.
7. **A risk label is treated as a guarantee.** "Seen exactly" must never read as "safe". The wording in the app says what the evidence is and what it is not.

## Constraints

- **Bluetooth Classic is invisible to iPhone apps.** CoreBluetooth only talks to Bluetooth Low Energy (BLE). If the washer uses older "Classic" Bluetooth (like old speakers and headsets), it will never appear in the app's scan, and this whole addition cannot talk to it. Absence from the scan after confirming Bluetooth is working is the sign. If that happens, the owner needs a different tool (for example a Mac app using IOBluetooth, or a small development board). That is out of scope here.
- **iOS hides some things:** real hardware addresses (see Part 2 of the base design) and ATT handles (the low-level numbers that identify each characteristic on the wire). The app sees services and characteristics by UUID only. This matters for Stage T below.
- **Pairing:** some writes will be refused until the devices are paired or bonded. iOS shows its own pairing prompt. The app should show the exact error plainly and let the owner try again.
- **Write types:** a characteristic may support "write with response" (the device confirms), "write without response" (no confirmation), or both. Which one to use matters, and the app must show which kinds the characteristic supports and which was used.
- **The washer may refuse or ignore everything.** Many devices require an app-level handshake before they accept commands. The app's job is to make that discoverable, not to guarantee it works.
- **The simulator has no Bluetooth.** Testing writes needs the real washer; everything else must be testable with `FakeScanner` and unit tests.

## Decisions

Decided by the owner:

- This is a separate spec for features added to the existing app.
- Hoped-for success: starting a cycle, but "anything would be good".
- The finished spec gets emailed to the owner, who has it built at home.

Designer's calls (the owner has not specifically agreed to these; change freely):

- **Experiment mode is off by default** and lives behind a Settings toggle. It is the only way writing becomes possible.
- **Writes are only allowed to a device the owner has marked "My device"** (a pin on its profile). The washer is pinned once the owner is sure which entry it is. A pinned device can be unpinned at any time. There is no way to write to an unpinned device.
- **Each write is a single tap plus a confirmation sheet** showing the device name and nickname, the service and characteristic UUIDs (with their plain-English labels when known), the exact bytes in hex, and the write type. There is no "don't ask again".
- **No automatic repeats.** A "stepper" helps explore a characteristic by trying values one at a time: the owner taps "Send", then "Next value" moves to the next candidate (for example 0x00, then 0x01, then 0x02). Each send is still its own tap. The stepper screen always shows the full target (device, characteristic, bytes, write type), so tapping its "Send" button counts as the confirmation and mints a fresh single-use token for that one write; the separate confirmation sheet is shown once when the stepper is opened. Tokens are never reused or session-wide. An automatic sweep is deliberately not built; if the owner wants one later it is a new request.
- **A safety checklist is shown each time experiment mode is switched on**, with one confirmation tap: water supply off, hoses disconnected from the drain if possible, drum empty, nothing in the way of moving parts, and the washer plugged in (the owner is aware the motor could move). The checklist is a reminder, not a gate on any specific write.
- **Firmware-update channels are blocked by default.** Characteristics that belong to well-known firmware-update services are shown, labeled "firmware update, can permanently damage the device", and cannot be written to unless the owner turns on a second, separate setting ("Allow firmware-update writes"), which resets each session. The builder should start the list with: Nordic Secure DFU (service 0xFE59), Nordic legacy DFU (00001530-1212-EFDE-1523-785FEABCD123), Texas Instruments OAD (F000FFC0-0451-4000-B000-000000000000), and Silicon Labs OTA (1D14D6EE-FD63-4FA1-BFA4-8F47B42119F0). **The builder must verify each of these against current vendor documentation before relying on it** (they were written from memory), and add others it can confirm. The list lives in BLECore as plain data so it is easy to extend.
- **Every write carries a "write risk" label.** This is the app's answer to "would this be destructive?", and it is honest about the limit: nothing can know in advance what an unknown value does to a device, so the label reports how much evidence there is, not a verdict. It is worked out in BLECore from the characteristic, the bytes, the firmware-update blocklist and (if one exists) the reference trace from Stage T. From most to least worrying:
  - **Blocked:** on the firmware-update blocklist, or flagged by the trace as a bulk transfer. Cannot be written unless the second setting is on.
  - **Suspicious:** the characteristic's name or description contains a risky word, whatever else is known. Start the word list with: ota, dfu, firmware, update, bootloader, erase, factory, reset, calibrat, secur, key (the builder may extend it). The name comes from the Bluetooth SIG label or from the characteristic's own "user description" if the device provides one.
  - **Never seen:** there is no reference trace, or the official app never wrote to this characteristic.
  - **New value on a known characteristic:** the official app writes to this characteristic, but never sent these bytes.
  - **Seen exactly:** the official app sent exactly these bytes to this characteristic. Lowest risk, but not zero (the official app may itself have sent a reset).

  When more than one label could apply, the most worrying one wins (the order above), and the sheet also lists any reassuring evidence. For example, a characteristic called "reset" that the official app really did write to reads "suspicious", with the note "the official app has sent this exact value". "Blocked", "suspicious" and "never seen" writes need one extra tick-box in the confirmation sheet ("I understand nobody has shown this is safe"); for "blocked" writes it is on top of the second setting. The label and its reason are shown in plain words in the sheet and recorded in the journal entry.
- **The official-app trace is a planned stage (Stage T), built after E3 and still gated on the owner's capture** (see Stage T). Without a trace the app still works; it just cannot say anything better than "never seen".
- **Confining writes in code (the main rule):** writing is implemented in exactly one file, `ExperimentWriter`, in the app's Bluetooth layer, behind its own small protocol (`BLEWriting`). The existing scanning protocol stays read-only with no write method. The base design's automated check that no source file contains `writeValue(` is changed, not removed: it now fails if `writeValue(` appears in **any file other than `ExperimentWriter`**.
- **Journal entries are never deleted automatically.** They are small. The owner can delete one entry or all.
- **The owner's free-text note per experiment is optional but prominent**, with a short set of tags (nothing happened, screen changed, sound, motion, error from device, other).
- **Experiment mode never survives leaving the app.** Experiment mode and "Allow firmware-update writes" both switch off every time the app launches and every time it moves to the background. Switching experiment mode back on shows the safety checklist again. ("Session" elsewhere in this document means this: one stretch of the app being in the foreground.)
- **Reconnecting:** while the app stays in the foreground, if the link to a device the owner connected this session drops, the app may reconnect to that same device automatically and shows the state clearly. It never reconnects after the app has been in the background (iOS drops the link then); the owner reconnects with the normal confirmed tap. A reconnect never replays a write.
- **Write type:** when a characteristic supports both, the write panel defaults to "write with response" (the device confirms, so the result is meaningful) and the owner can switch to "without response". If only one type is supported, that one is used and shown.
- **Journal and snapshots are saved from the first write.** The journal entry model and the saving of entries exist from Stage E2, so even the first test at home leaves a record; Stage E4 adds the screens for browsing them. In E2 an entry holds the before and after read-back bytes itself; its links to before and after snapshots are optional and start being filled in E3. All new models (`ExperimentEntry`, `Snapshot`, and the `isPinned` flag) are defined together in one schema V2 in Stage E1, so the owner's phone is migrated once.
- **Snapshots and button-press mode need neither experiment mode nor a pin.** They only read, so they work on any device the owner has connected to (with the base design's connect confirmation). Writing is the only thing behind the gate.
- **Deleting data:** deleting a profile also deletes its journal entries and snapshots, and "Delete all" deletes everything; the confirmation says how many journal entries will go. A pin, journal entries and snapshots all count as owner data, so they protect a profile from automatic pruning. Undoing a merge restores the absorbed profile's pin, along with its other fields.

## Feature design

### E1: Experiment mode and device pinning (gate)

- A Settings toggle "Experiment mode" (off by default). Turning it on shows the safety checklist.
- On a device's detail screen: a "My device" pin. Pinning shows a confirmation that names the device, its nickname if any, signal strength and the shortened ID, plus a reminder that writing to something that is not yours can cause harm.
- Writes are available only when experiment mode is on **and** the device is pinned **and** the app is connected. The UI shows these three states plainly, and tells the owner which one is missing when a write is unavailable.
- The base design's profile rules still apply (profiles can merge or the ID can change). A merge that would combine a pinned profile with an unpinned one asks the owner whether the result stays pinned, and defaults to unpinned. The pin belongs to the profile, and `ExperimentWriter` is told which peripheral IDs belong to pinned profiles. When a merge keeps the pin, first show the owner every ID and name the merged profile will cover, so a neighbor's device cannot become pinned by accident. A reference trace or known-commands list belongs to the profile it was entered on and goes with the surviving profile in a merge; the risk label only uses the list of the profile being written to.

### E2: Write panel

For each writable characteristic in the GATT explorer (base design Stage 4), in experiment mode and on a pinned device:

- Show what the characteristic supports (write with response, write without response) with a one-line plain-English explanation of the difference.
- A hex input field that accepts spaces, validates that it is whole bytes, and shows the same value as ASCII and as small integers so the owner can see what they are sending. Show the current byte count and the characteristic's known maximum if iOS reports one.
- A quick-fill row of common test values: 0x00, 0x01, 0xFF, 0x00 0x00, 0x01 0x00.
- The confirmation sheet described in Decisions (including the write-risk label and, for suspicious or never-seen writes, the extra tick-box), then the write, then the result: success, or the exact error name and number from iOS and the device's response if any, with one sentence of plain-English meaning for common ones (not permitted, authentication needed, invalid length, device busy).
- After each write, show what changed: if the characteristic is readable, read it back and show before and after side by side. If it notifies, show new notifications that arrived in the next few seconds.
- **Put-back button:** if the value before the write was read, offer "Put the previous value back", which pre-fills the panel with it (it still needs the normal confirmation). This is not a true undo, because the device may already have acted on the first write; the button's text says so.

### E3: Snapshots and comparison

- **Snapshot** button: reads every readable characteristic on the connected device (no experiment mode or pin needed, since it only reads) and stores the values with a timestamp. It also lists which notifying characteristics were subscribed at that moment.
- **Compare** two snapshots: lists only characteristics whose value changed, with the changed bytes highlighted using the same changing-byte highlighter as the base design.
- **Auto-snapshot around a write** (on by default): one snapshot just before and one a couple of seconds after each write, linked to that journal entry.
- **Button-press mode** for learning without writing: "Snapshot, then press a button on the washer, then snapshot again". The compare view shows which characteristics reacted to the button. This is the safest and probably most valuable thing to try first.

### E4: Experiment journal

Every write creates a journal entry with: timestamp, device (profile), service and characteristic UUIDs, bytes sent, write type, result (success or error), before and after snapshot references, the owner's tags and note, and the stepper session it belonged to, if any.

- A Journal screen lists entries newest first, filterable by device and characteristic, searchable by note text.
- Tapping an entry shows the detail, with a "Try again with these bytes" action that opens the write panel pre-filled (never sends by itself).
- Journal entries are included in the full JSON export and the Import backup action, and in the round-trip test.

### E5: Stepper

A guided way to explore one characteristic by trying a series of values, one tap each:

- The owner picks a characteristic and a mode: single byte counting up (0x00 to 0xFF), a list of values the owner types, or a bit-walking mode (0x01, 0x02, 0x04, 0x08 and so on).
- **Follow-the-trace mode (only when a reference trace from Stage T exists):** walks through the official app's recorded steps in their original order, one tap per step. Each step shows what the official app did and, for a write, the notification that came back in the capture, with the washer's real response shown beside it. Reads and subscriptions between writes happen when the owner taps "Next"; every write needs its own tap and its own token and is journaled. The owner can skip a step (skips are shown, never silent), and the mode stops at the first error. This is the "correct path" view: the official app's own conversation, replayed at the owner's pace.
  - Each write uses the official app's own write type (a write request means with response, a write command means without) if the characteristic supports it; otherwise the app uses the type it supports and says so.
  - Handshake steps may carry values that change every time (counters, challenges, signatures), so replaying them exactly may be rejected. Such a step still reads "seen exactly", with a note that failure is expected for that kind of step. A live notification that differs from the captured one does not stop the walk; the difference is shown. A write error does stop it.
  - A step the gates refuse (blocked, or missing the tick-box) stops the walk at that step and says why. The owner can tick the box where that applies, or skip the step explicitly.
  - A step whose handle could not be matched to a characteristic cannot be sent. It shows as "unmapped"; the owner can map it by hand or skip it.
  - Every write follows all the usual rules: experiment mode on, device pinned, one token per write, journaled.
- A big "Send" button sends the current value; "Next" and "Back" move the candidate; "Stop" ends the session. The current value, how many have been sent and the result of the last one are always visible.
- The write-risk label is worked out for every value as it comes up and shown beside it. When a value's label needs the extra tick-box, Send stays disabled until the owner ticks it for that value; moving to another value clears the tick.
- After a value has been sent, Send stays disabled until the owner moves to a different value, so a double-tap cannot send twice. Sending the same value again is done from the normal write panel.
- Counting through many values on a characteristic nobody has shown to be safe is allowed, because every send is its own tap by the owner. It is not the fuzzing the non-goals rule out (which means anything automatic). The screen shows a banner saying the values are unexplored, and a running count of how many have been sent.
- Each send is journaled like a normal write. Auto-snapshots are on by default but can be switched off for a stepper session to keep it quick; the per-write read-back is always on.
- There is no automatic advance, no timer, and no way to leave a stepper running unattended.

### T: Official-app trace (gated on a capture from the owner)

**Why this stage exists.** The surest way to know what a command does is to see what the washer's own app sends and what the washer answers. A trace gives two things: the **correct path** (the order of steps the official app takes: connect, discover, subscribe, any handshake, writes, and what comes back after each) and **evidence for the write-risk labels** (bytes the official app really sent are far safer than bytes the owner guessed). An earlier draft treated this as an optional extra; it is now a planned stage.

**It is gated twice.** (1) The washer must have an official phone app that can still be installed and still connects. This is unknown; the owner will search the app store for the maker's name once the scan shows it. (2) The base design's Route C spike (the iPhone's own Bluetooth capture) must pass, and for this stage the owner's sample capture must also contain the official app's reads, writes and the notifications that follow (the base design's spike only checks advertising reports). If either fails, skip the importer, the viewer and follow mode; the manual list below still works. The rest of this spec works without it: every write is then labeled "never seen", and the app says plainly "no reference trace, so the risk is unknown".

**The owner can do this by hand before any code exists.** Install Apple's Bluetooth logging profile on the iPhone (from Apple's developer downloads; take the current steps from Apple's own page, because they have not been checked for iOS 27), use the washer's official app while writing down the time of each thing done ("12:01 pressed Start"), produce the iPhone's diagnostic archive, and move it to the Mac. Apple's PacketLogger (part of "Additional Tools for Xcode") or Wireshark can open the capture and show the whole conversation. The app feature below is a convenience, and it is what feeds the risk labels.

**Build this first, whatever happens to the capture: a "Known commands" list on the pinned profile.** The owner can enter (characteristic, bytes, note) by hand, for example copied from a Wireshark session on the Mac. Entries marked "entered by hand" feed the write-risk labels exactly like capture-derived ones (as `KnownCommands`). It is also the fallback if the importer never works.

If the capture works, build:

1. **Importer and parser.** A file importer (the same kind the base design's Route C describes; build it here if the app does not have one yet, since Part 2 does not need to exist first). A capture parser in BLECore (extend the base design's if there is one, otherwise write it here, against the owner's real sample capture) that reads, besides advertising reports: connection events, the service discovery exchange (which tells which handle belongs to which UUID), reads, writes (both write requests and write commands, with handle, value and timestamp), and notifications and indications from the device.
2. **Handle to UUID translation.** A capture identifies characteristics by ATT handle, not by UUID, and iOS hides handles from apps. The app can only translate when the capture also contains the service discovery (the part where the official app asked the washer which handles are which UUIDs). If it does, show the UUID; if not, show "unknown characteristic (handle 0x0012)" and let the owner assign it to a characteristic by hand. iOS may reuse a cached copy of the washer's service layout and skip discovery, in which case the capture has no handle-to-UUID information; the owner can try turning Bluetooth off and on before capturing (not verified). Steps that stay unmapped are shown as "unmapped", count as "never seen" for the risk labels until the owner maps them, and cannot be sent in follow mode.
3. **Conversation viewer.** A timeline of the official app's conversation in order, with plain-English labels where known, the bytes in hex, and the time between steps. Filters: writes only, notifications only, one characteristic. Each write shows the notification (if any) that came back right after it, so cause and effect are side by side. Steps that come before the first user-visible action are marked as the likely handshake.
4. **Owner notes on steps.** The owner can attach a note to any step ("this is when I pressed Start"). This is how bytes get meaning.
5. **Storage.** The trace is stored on the pinned profile as `ReferenceTrace` and `TraceStep` (defined with the rest of schema V2 in Stage E1), included in the JSON export and import, and deleted with the profile.
6. **What the trace feeds:** the set of (characteristic, bytes) the official app wrote, used for the write-risk labels (see Decisions); "Load into write panel" on any captured write, which pre-fills the bytes and target and **never sends**; and the follow mode in Stage E5.
7. **Bulk-transfer detection.** If the trace shows a characteristic receiving a long run of large writes in a row (as a starting rule: 50 or more writes of 100 bytes or more each, within one connection), label that characteristic "looks like a bulk transfer, possibly firmware" and treat it as blocked by default (the same extra setting as the firmware-update blocklist). The builder may tune the numbers.

**Privacy (same rule as the base design's Route C).** A capture may contain traffic from the owner's other paired devices. Keep only the connection to the pinned device (identify it by an accepted real address from Part 2 if the pinned profile has one; otherwise list the connections in the capture and let the owner pick, never guess), discard the rest, keep no copy of the file, and tell the owner before the first import.

**Honest limits of a trace.** It shows what the official app sent, not what each command did. The official app may itself send a reset or an update at some point, and a trace cannot tell the difference between a harmless command and a harmful one. The owner's notes are what connect commands to meaning.

## Suggested build order

1. **E1 Experiment mode and pinning**, including the change to the automated `writeValue(` check and the firmware-update blocklist as data. No actual write exists yet.
2. **E2 Write panel** with `ExperimentWriter`, the confirmation sheet, the write-risk labels (using an empty trace for now, so most writes read "never seen") and the read-back.
3. **E3 Snapshots and comparison**, including the button-press mode (this is the first thing the owner should try at home, because it involves no writing).
4. **T Official-app trace**, only if its gated conditions are met. If the owner has not yet made the capture when the builder reaches T, skip T, continue with E4 and E5 (follow-the-trace mode stays hidden until a trace exists), and come back to T when the owner has a capture. Everything before T works with an empty trace.
5. **E4 Journal screens** (entries are already being saved from E2).
6. **E5 Stepper**, including follow-the-trace mode once a trace exists.

Each stage ends with the app runnable on a real iPhone and a short checklist for the owner. Stage E3 is the first stage whose result is useful against the real washer.

## Architecture additions

Everything here is the designer's proposal; the builder may change it where the code shows a better way, but keep the rules marked **Rule**.

- **Rule: writes live in one place.** `ExperimentWriter` is the only code that calls `writeValue(`. It receives requests as value types (`WriteRequest`: peripheral ID, service UUID, characteristic UUID, bytes, write type) and returns a `WriteResult`. It never holds UI state.
- **Rule: the gate is checked at the point of writing, not only in the UI.** `ExperimentWriter` itself refuses a request unless experiment mode is on, the peripheral is pinned, the characteristic is not on the firmware-update blocklist or flagged as a bulk transfer (or that second setting is on), the request carries a confirmation token produced by the confirmation sheet, and, when the write-risk label is "blocked", "suspicious" or "never seen", that token records the extra tick-box. A unit test must show each of those five checks refusing a write independently.
- **Rule: the writer gets its facts as values and works out the label itself.** `ExperimentWriter` is given a `WriteGateState` value read at the moment of the write: whether experiment mode and the firmware-update setting are on, the set of peripheral IDs that belong to pinned profiles, and the known commands (next rule). It computes the write-risk label from the request and that state, and never trusts a label carried by the token. It is never given SwiftData models.
- **Rule: tokens are single-use and tied to one request.** The confirmation sheet (or the stepper's Send button) makes a token for exactly one request: peripheral, service, characteristic, instance index, bytes, write type, label and tick-box state. The writer checks that the token matches the request and consumes it, so a double-tap, or a second send with the same token, is refused.
- **Known commands are a plain value.** The write-risk classifier takes a plain Sendable value, `KnownCommands`: a set of (service UUID, characteristic UUID, instance index, bytes) entries, each marked as coming from a capture or entered by hand. It never sees the trace models. With an empty set, every write reads "never seen" (unless it is blocked or suspicious).
- **Rule: one request, one write.** `ExperimentWriter` has no retry loop. A dropped connection ends the request with an error; the owner decides whether to resend.
- `BLEWriting` is a separate protocol from the base design's `BLEScanning`. `FakeScanner` gets a fake `BLEWriting` implementation that records requests and returns scripted results, so tests and previews work without Bluetooth.
- BLECore additions (Foundation only): hex parsing and validation, the firmware-update blocklist, the write-risk classifier, snapshot comparison, stepper value generators, and (Stage T) the extended capture parser and bulk-transfer detector. All of these are pure functions with unit tests on fixed fixtures.
- SwiftData additions: `ExperimentEntry` (the journal), `Snapshot` (timestamp, values keyed by service UUID + characteristic UUID + instance index, where the instance index is the position among characteristics with the same UUID under that service, in discovery order, because devices can repeat a UUID), `ReferenceTrace` and `TraceStep` (the official-app trace, Stage T; a step has an index, timestamp, connection id, operation (read, write request, write command, notification, indication, subscribe, discovery), ATT handle, optional service and characteristic UUID and instance index, bytes, an optional link to the step that answered it, and the owner's note, plus an `extra` blob of JSON so the parser can keep fields nobody knows about today without needing a new schema version), and an `isPinned` flag on `DeviceProfile`. Define all of them together as schema version V2 in Stage E1 (later stages must not need another schema version), using the versioned-schema mechanism the base design requires, with a migration that proves existing V1 data is untouched (test: open a V1 store, migrate, compare).
- The JSON export schema version is bumped; the importer must still read the old version.
- Swift concurrency follows the base design: Sendable value types across actors, no CoreBluetooth objects outside the Bluetooth layer.

## Instructions for the builder

The base design's "Instructions for the builder" apply in full, including: use Claude Code on the Mac with Xcode, work one stage at a time, run tests and build for the Simulator at the end of each stage, commit, tell the owner exactly what to try on the iPhone and stop until the owner confirms, confirm iPhone API details against Apple's current documentation, keep code readable with short comments where a Bluetooth concept first appears, no scope creep, no third-party packages, and pause for things only the owner can do.

Differences and additions:

1. **Read the base design and the existing code first.** Report any place where the app differs from the base design before starting, including which base stages and which Part 2 pieces actually exist in the app today. If something this spec relies on is missing, stop and tell the owner.
2. **The read-only rule is changed, not dropped.** Writing goes through `ExperimentWriter` only, with the gate checks described above. Do not add a write path anywhere else.
3. **Confirm against Apple's current documentation** how write-with-response and write-without-response behave in CoreBluetooth, what `canSendWriteWithoutResponse` means, how pairing prompts are triggered by a write, and which errors `CBATTError` can return.
4. **The owner is at home rarely.** At the end of each stage, give the owner a checklist that can be done in a few minutes in front of the washer (for example: "Stage E3: tap Snapshot, press the Start button on the washer, tap Snapshot again, tap Compare; tell me whether anything is listed"), and a way to send results back (screenshots, or the exported journal).
5. **Honest failure.** If the washer refuses everything, the app should make that obvious (clear errors, logged in the journal) and the builder should not hide it or add workarounds that were not asked for.
6. **Things only the owner can do:** switch on experiment mode and pin the device, grant permissions and respond to pairing prompts, use the physical washer, and (for Stage T) find and install the washer's official app, install Apple's logging profile and make the capture. Pause and give the owner exact steps.

### Done when, per stage

| Stage | Done when |
|---|---|
| E1. Mode and pinning | Experiment mode is off by default and shows the safety checklist when switched on. A device can be pinned and unpinned; a merge involving a pinned profile asks and defaults to unpinned. The firmware-update blocklist exists as data with tests. The automated check now fails if `writeValue(` appears outside `ExperimentWriter` (a temporary test file containing it makes it fail). Existing base-design tests still pass. |
| E2. Write panel | With `FakeScanner`: a write is refused when the mode is off, when the device is not pinned, when the characteristic is blocklisted (unless the second setting is on), when there is no confirmation token, and when a "suspicious" or "never seen" write's token lacks the extra tick-box (five separate tests; the blocked label also needs the tick-box). A token is refused for any request other than the one it was made for, and refused when used a second time. The write-risk classifier has table tests covering each label, including a trace fixture. Hex input validation tests pass. Every write creates a saved journal entry. On the phone: a write to a writable characteristic on a pinned device works and shows before/after; errors show their name and plain-English meaning. |
| E3. Snapshots | Snapshot, compare, auto-snapshot around writes and button-press mode work with the fake device in tests; comparison highlights only the changed bytes. On the phone: owner can snapshot twice around a button press on the washer and see which characteristics changed (or none). |
| E4. Journal | Every write creates one entry; the export/import round-trip test includes entries and snapshots; V1 to V2 migration test passes; "Try again" pre-fills without sending. |
| E5. Stepper | In tests, a scripted stepper session sends exactly one write per tap and none otherwise; closing the app or leaving the screen ends the session; all three value modes produce the expected values. Follow-the-trace mode, run against a fixture trace, sends one write per tap in the original order, shows skipped steps, and stops at the first error. |
| T. Official-app trace | The manual Known commands list works and changes the risk label of a matching write to "seen exactly" (this part has no gate). Then, only if the gated conditions are met: parser tests pass on the real sample capture (reads, writes, notifications and service discovery are all recognized); captured writes show with UUIDs where the capture contains discovery and with handles otherwise; the conversation viewer shows each write with the notification that followed it; the owner can add notes to steps; the bulk-transfer detector flags a fixture containing a long run of large writes and does not flag a normal one; the write-risk label for a captured write reads "seen exactly"; loading one into the write panel never sends; unrelated traffic and the file are not kept. |

### Starting prompt for Claude Code

> Read `docs/ble-scanner-design.md` and `docs/ble-experiment-mode-spec.md` fully, then read the existing app. Follow "Instructions for the builder" in both. Build Stage E1 only. When it meets its "done when", commit, tell me exactly what to try on my iPhone, and stop.

## Left to the builder

- Screen layout and visual style, including where the pin, the write panel and the journal sit.
- Exact wording of the safety checklist and error explanations (keep them short and plain).
- How many bytes the hex field allows, using what iOS reports for the maximum write length.
- Timing: how long after a write the "after" snapshot waits, how long the app watches for notifications.
- Data model details within SwiftData, and the exact export schema.
- Tuning the risky-word list, and the thresholds for bulk-transfer detection.
- The exact wording of the write-risk labels, as long as it never reads as a promise of safety.

## Open items

- The washer's brand, model and protocol are unknown. The owner will learn the brand from the scan (company name decoded from manufacturer data) when home.
- Whether the washer has, or ever had, an official phone app is unknown; Stage T depends on it.
- It is unknown whether the washer uses BLE or Bluetooth Classic. If it never shows up in the scan, this spec cannot help (see Constraints).
- Whether starting a cycle is physically possible on a machine that "doesn't run anymore" is unknown.
