# When a device can't be reached — one design for Mac, iPhone and iPad

Status: draft 2, 2026-12-16, after design review. No code has been written for it yet.

## 1. Why this exists

On 2026-12-16 the Heater was offline in the Tuya cloud. The apps disagreed about it, and neither one helped:

| App | What it showed | What you could do |
|---|---|---|
| Mac | "Not responding"; every control greyed out | Nothing: no reason, no next step. |
| iPhone / iPad | "Offline", but ON/OFF still worked; minutes later, "back online" | Tap and hope. "Back online" only meant the phone had heard it over Bluetooth; it was still off Wi‑Fi. |

The causes, confirmed in code:

- **Mac.** `HomeShared.isUnavailable` greys out a plain Tuya device whenever the cloud says offline. It does this even when `tuyaPath` has picked Bluetooth (only Briturn lights are exempt). The Mac's own Bluetooth works: Briturn lights are controlled over it, per the log at 18:08. But it is never tried for a greyed-out Tuya device. That is the Mac dead end.
- **iPhone/iPad.** `HomeContext.isReachable` = cloud not offline OR heard over Bluetooth in the last 30 s (`heardWindowSeconds`). When the window lapses, the tile flips between "Offline" and live controls. That is the flicker.
- **Both.** One word, "offline", stands for several separate facts, and each app combines them differently.

## 2. The facts, and where each one comes from

Every line the apps show must come from this table. Nothing may be shown without a source.

| Fact | Mac source | iPhone / iPad source | Stored | First launch |
|---|---|---|---|---|
| Answered on home Wi‑Fi (LAN), when | local status sweep (`statusViaCloud == false`), time of last LAN answer | **none**: the iPhone has no LAN path | memory; Mac could persist the last time | unknown → no line shown |
| Cloud online / offline | cloud device list (`isOnline`) | same | memory | "Checking…" until the first fetch |
| Cloud's last report from the device | cloud `dpMaxTime` (last data report, ms). This is **not** "offline since". | same | memory | from the first fetch |
| Heard over Bluetooth by *this* device, when | Mac's Tuya Bluetooth nearby set (not logged today; add a line) | `TuyaBLERoute.nearby` + last heard time | memory | unknown until heard |
| Last value confirmed, how, when | LAN/cloud/Bluetooth read | cloud/Bluetooth read | memory | none → "Unknown" |
| Last value the cloud kept | cloud device list (dps) + `dpMaxTime` | same | memory (fetched each launch) | from the first fetch |

**About the cloud's kept value.**
- When the cloud says offline, its kept value is the last one the device reported.
- `dpMaxTime` is the time of the device's last report of *any* value, not necessarily this one, so the wording is "at last report": "Was on · at last report 13 Dec".
- Our own reads take priority over the cloud's kept value. This works on first launch, with no stored history.

Example wording from real data:
- Heater: "Cloud: offline · last report 20:03, 13 Dec" (dpMaxTime 1797163439827).
- Air filter: "last report 25 Feb" (dpMaxTime 1771988371338).

**Open choice: share Bluetooth sightings between apps.** The apps could share Bluetooth sightings over HomeSync, so the Mac can say "Your iPhone reached it by Bluetooth at 17:39". This is new sync data, scoped as phase 2 (§9). Without it, each app shows only its own facts.

## 3. The rules

**R1. One model, one rule, all apps.** A shared target, `HomeReach`, turns the facts into a reach state. Both apps use it, with one wording table. It covers every kind of device: Tuya, Briturn lights, speakers (KEF) and Cast. Each kind feeds its own facts into the same states and the same tile look.

**R2. Facts, not one word.** A tile shows one short status. The page shows the facts in §2, each with its source and age.

**R3. Never a dead end.** A device's controls are never greyed out for being unreachable.
- A tap means "try now": it tries every path this app has (LAN, Bluetooth if heard, cloud) and reports honestly what happened.
- On the Mac this alone fixes the Heater: the tap tries the Mac's Bluetooth.

**R4. Unknown state never shows a toggle.** When the value isn't confirmed, the control shows separate **Turn on** and **Turn off** buttons, not a switch sitting at a guessed position. That matters for a heater: a blind toggle could switch it the wrong way.
- **The tile.** Tapping the tile of an unconfirmed device opens its page (iPhone/iPad) or its panel (Mac). It never toggles.
- **Voice, scenes and schedules** follow the same rule:
  - "Turn on the heater" is an explicit on, so it is allowed.
  - "Toggle" or "switch" on an unconfirmed device asks or refuses.
  - The result is reported with the tap outcomes below.

**R4a. Every tap ends in one of three outcomes, inside a time budget.**
- While trying, the control shows "Trying…" for up to `tapBudgetSeconds` (a setting).
- The outcome is then one of:
  - **Done:** the device confirmed the new value.
  - **Sent, not confirmed:** the write went out (for example over Bluetooth) but no confirmation came back before the budget ran out. The value shows as "Unknown", never as the value we asked for.
  - **Didn't respond · tried …:** nothing reached the device.

**R5. Stale values say so.** An unconfirmed value shows "Was on · 3 days ago" (from the last confirmed read) or "Unknown". It never shows a plain ON or OFF.

**R6. States change on evidence, with a hold.**
- **S3 (nearby) → S4.** Only after the device's Bluetooth adverts have been silent for `nearbyHoldSeconds`, a setting (e.g. 5 minutes).
  - Hearing adverts is passive listening: no connection, so it is allowed under R7.
  - The 30-second heard window alone never flips the screen.
  - A failed tap or Check again ends the hold early.
- **Never "online" from Bluetooth alone.** Being heard over Bluetooth makes a device S3, never S1/S2.
- **During a probe** the status reads "Checking…".

**R7. Bluetooth reads only on demand.** Background Bluetooth status sweeps stop on every app. Bluetooth reads happen when:
- a device page or the Mac panel opens,
- the person taps Check again, or
- the person changes a control.

Listening for adverts continues as today: it makes no connection.

**Consequence.** A Bluetooth read goes stale. After `bluetoothValueFreshSeconds` (a setting), the tile changes from "Off" to "Was off · 12 min ago". **This is a user choice (§10):** tiles stop updating over Bluetooth by themselves.

This removes the contention seen on 2026-12-16 (two devices connecting in the same second, reads holding the link while Send waited). It also stops one app from grabbing a fan mid-join while another app is sending to it. The cloud and LAN sweeps stay as they are.

**R8. Only steps we have seen work go into "What to try".**
- **Kept:** "Move closer" (Bluetooth timeouts at distance, recovered when close, 2026-12-16).
- **Kept:** "Can take a few minutes to rejoin" (the Master fan joined after the 60 s wait).
- **Pending a test:** "Switch it off at the wall for 30 s". It goes in only after one real test (§8).

## 4. Reach states (shared)

| # | State | When | Tile status | Controls |
|---|---|---|---|---|
| S0 | Checking | launch, or a probe running | "Checking…" | tappable |
| S1 | Ready · home Wi‑Fi | answered on LAN recently (Mac only) | live value | normal |
| S2 | Ready · cloud | cloud online | live value | normal |
| S3 | Nearby | cloud offline/unknown, no LAN, heard over Bluetooth by this device within the hold | value read over Bluetooth, else "Was … · age" / "Unknown"; Bluetooth glyph | work while near; R4 when unconfirmed |
| S4 | Not responding | no path answered; not heard within the hold | "No response" (page: "Not responding"); no-signal glyph | tappable (R3); R4 buttons |
| S5 | Gone quiet | cloud's last report older than `quietAfterDays` (a setting) | "Quiet · 25 Feb" (page: "Last report 25 Feb") | as S4, plus **Hide from Home** |

Devices that are Bluetooth-only (Briturn lights, Kitchen Fan) are S3 when heard and S4 otherwise. Their page says "Bluetooth device · works when you're nearby", and the same wording appears on every app.

## 5. Screens

**Tile (all apps):**
- One status line, with an optional path glyph in the secondary text style.
- Full size and tappable. No grey-out, no red banner.
- Exception, Rooms only (user order 2026-12-19): on a room or type page an S5 (gone quiet) tile goes to the end of its room or section and its content is dimmed by the theme's `dimmedOpacity` (never the glass), with its words in their normal colour, not red. It stays tappable. Home, search and the other tile lists show it as usual.
- Status text must fit one line at the narrowest tile ("No response", "Quiet · 25 Feb") at the real tile metrics. Tiles use the short keys and pages the full ones, on every app; shorten the words, never the tile.

**Device page / Mac panel, in this order:**
1. **Control first.** It is live, or follows R4/R5. A result line under it after a tap: "Didn't respond · tried cloud and Bluetooth".
2. **Connection section.**
   - S1/S2: collapsed to a single line ("Connected · home Wi‑Fi").
   - S3–S5: expanded:
     - fact lines from §2 (only the facts this app has),
     - then the actions: **Connect to Wi‑Fi** (S3, a device with Wi‑Fi, heard by this device), **Check again**, **What to try** (R8).
3. Everything else as today.

**Mac S4 is not a dead end.**
- R3: the tap tries the Mac's own Bluetooth.
- If that fails, "What to try" names a route that has worked: "Take your iPhone next to it and use Connect to Wi‑Fi on its page."

## 6. Wording (one table, all apps)

| Key | Text |
|---|---|
| reach.checking | Checking… |
| reach.notResponding | Not responding |
| reach.lastReport | Last report %@ |
| reach.tile.quiet | Quiet · %@ |
| reach.tile.noResponse | No response |
| reach.wasValue | Was %@ · %@ |
| reach.unknown | Unknown |
| reach.connected | Connected · %@ |
| reach.bluetoothDevice | Bluetooth device · works when you're nearby |
| reach.fact.wifi | Home Wi‑Fi: %@ |
| reach.fact.cloud | Cloud: %@ |
| reach.fact.bluetooth | Bluetooth: %@ |
| reach.tapResult.failed | Didn't respond · tried %@ |
| reach.try.closer | Move closer: Bluetooth reaches about one room. |
| reach.try.rejoin | After Connect to Wi‑Fi it can take a few minutes to come online. |
| reach.try.usePhone | Take your iPhone next to it and use Connect to Wi‑Fi on its page. |
| reach.turnOn / reach.turnOff | Turn on / Turn off |

## 7. Against the real home (2026-12-16 18:15)

| Device | Facts (source) | Mac | iPhone near it | iPhone away |
|---|---|---|---|---|
| Heater | cloud offline, last report 20:03, 13 Dec; iPhone Bluetooth read 1 value at 17:39 | S4 until a tap tries the Mac's Bluetooth (in range unknown) | S3, "Off" read over Bluetooth, Connect to Wi‑Fi | S4 "Not responding", Turn on / Turn off |
| Dining Fan | cloud offline, last report 20:12, 13 Dec; cloud kept "on" | S4, "Was on · at last report 13 Dec" | S3, Connect to Wi‑Fi | S4, "Was on · at last report 13 Dec" |
| Master fan | back online 17:45, LAN 192.168.4.40 | S1 | S2 | S2 |
| Kitchen Fan | Bluetooth-only, never on Wi‑Fi | S4 (Bluetooth device) | S3 (Bluetooth device), Connect to Wi‑Fi | S4 (Bluetooth device) |
| Air filter | cloud offline, last report 25 Feb | S5 "Quiet · 25 Feb" | S5 | S5 |
| Living Fan | online, LAN | S1 | S2 | S2 |

Rooms (real, from the cloud's room map):
- Heater and Living Fan: Living room.
- Dining Fan: Dining room.
- Master fan and Air filter: Master room.
- Kitchen Fan: no room.

**Counts.** An unknown device is not counted as off. "0 of 1 on" becomes "1 unknown" in a room or page header.

## 8. Open, to settle by test (not blocking the design)

1. **Connect to Wi‑Fi's success rate.** It has one success, of unproven cause: the Master fan 17:45, but the 16:23 send did not join. The Dining Fan and Heater sends are the test.
2. **Mac in Bluetooth range.** Is the Heater in range of the Mac? Add a log line for the Mac's nearby set, and check its 2.5 s connect timeout against the iPhone's 6 s.
3. **Power cycle.** One real test before "Switch it off at the wall" enters R8.
4. **Rejoin doc.** Done: `docs/tuya-wifi-rejoin.md` now records the 17:45 result.
5. **Fans read nothing over Bluetooth.** The Master fan returns 0 data points over Bluetooth. If the Dining Fan is the same product, a fan in S3 always shows "Unknown" or the cloud's kept value, and its control is R4 buttons.
6. **The Mac's Tuya reach is not logged.** `DeviceStore.swift:385` logs Briturn reach only; Tuya's `tuyaPath` logs nothing. Over 8 h, no Mac line names the Heater or Master fan. Add the line before the live check.
7. **Mac Bluetooth reads.** The Mac's `tuyaBLE` config has no `statusWindowSeconds` (it is optional, `TuyaBLERouter.swift:28`). Confirm what a Mac status read does without it before R7's on-demand reads rely on it.
8. **`MyHome-bridge.log`.** It was last written on 8 Dec (the removed Python bridge). Its "arp table unreadable" lines are stale and say nothing about today's Mac.

## 9. Build plan (after go-ahead)

1. **`HomeReach` target:** facts, states, R4–R6, wording keys, tests against the §7 table. No UI.
2. **iPhone/iPad:** tile, page order, R4 buttons, R7 (no background Bluetooth sweep).
3. **Mac:** remove the cloud-offline grey-out, tap tries every path, panel Connection section, Connect to Wi‑Fi when the Mac hears the device.
4. **Speakers, Cast, Briturn:** feed the same states.
5. **Phase 2 (optional):** share Bluetooth sightings over HomeSync.
6. **Live check** on the Heater and Dining Fan, with the Mac and iPhone side by side.

## 10. Your choices

1. **Tiles stop updating over Bluetooth by themselves (R7).** This trades live Bluetooth values on Home for reliable Connect to Wi‑Fi and taps.
2. **Share Bluetooth sightings between apps (HomeSync, phase 2).** The Mac could then say "Your iPhone reached it at 17:39".
3. **Hide from Home (S5).** Devices silent for a long time (Air filter, Study light, Main power ×2) can be hidden. They stay in Settings and come back by themselves when they report again.
4. **Go-ahead to build** (§9).
