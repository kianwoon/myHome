# Scheduler: every schedule of the home in one place

Goal (user, 2026-12-28): one place that shows all scheduled jobs of all devices, so the user is
fully aware of them and can adjust them there, instead of opening each device.

## What the home really holds (read live, 2026-12-28, nothing changed)

| Source | Where it lives | Found |
|---|---|---|
| Tuya device timers | Tuya cloud, per device | 20 on 10 devices (4 curtains, 6 plugs), 8 enabled, 12 disabled |
| Bulb timers | in each Briturn bulb (6 slots), LAN only | 12 bulbs hold 20 active timers; 8 bulbs hold one paused timer; 2 none; 4 did not answer |
| Scene times | the Mac app runs them (`SceneScheduler`) | none set today, but supported |
| Smart Life automations | Tuya cloud (`thing.m.linkage.rule.query`) | 1, weather-triggered, not timed: out of scope, reported to the user |
| Plug cycle / random timers | on the plug | none set: out of scope |

With one row per named light group this is 18 active and 18 paused rows. The clocks of the 22 bulbs that
answer are within 3 s of the Mac. All 20 Tuya timers carry zone Asia/Shanghai (UTC+8); none is a one-off.

## Facts the design rests on

- Bulb table `E0 06`; each record is index, flag, hour, minute, second, day mask, length, action bytes.
  Flag F0 = active, 0F = paused, 00 = empty (seen on real bulbs).
- iPhone and iPad: the Briturn cloud device list carries `localIP` (null for some lights, may be stale). Plain TCP and
  unicast UDP need only the local network permission; broadcast discovery needs an Apple-granted entitlement.
  A unicast discovery probe was answered by 8 of 8 bulbs from the Mac. Reaching a bulb from an iPhone is untested.
- The Mac turns a curtain's "Open" timer into "Close" on any edit, because its schedule value is a Bool.

## Decisions (after Fable's review, 2026-12-28)

Name: "Scheduler" (the user's word). Mac: sidebar row under Scenes. iPhone: a fifth tab between Scenes and
Voice. iPad: the same section in the sidebar.

- One row per time of one owner. The owner is a device or a named light group; groups are never merged with
  each other. Bulbs of a group that disagree give separate rows marked "1 of 2 lights".
- Order: "Next" line and read age; Active in clock order; Paused in clock order, always visible; Not read, by name.
- "No off time" shows on an active On row when a light behind it has no active Off, and only if all were read.
- A tap on a row opens its device or light group. Edit (time, days, action) and Delete are on the row: a "•••"
  menu on iPhone and iPad, a pencil and a trash button on the Mac. Delete asks first.
- The editor is the one the device pages use. The Mac light editor (`ScheduleEditorSection`) stays as it is.
- Light timers are paused, edited and deleted like the others, in every light behind the row. Their editor has no name
  and needs at least one day. A light with older firmware (no E0 table) stays view-only.
- The last read is kept and shown with its age. No light answering reads as "you may be away from home".
- Not in the first version: writes across several groups, editing scene times here, plug cycle and random timers,
  weather automations.
- An edit sends the action only when the user changed it.
- Open: Tuya timers are still saved with the editing device's time zone. They should use the home's, which
  `TuyaTimerEntry.normalise` drops today.
- The Mac schedule code leaves `DeviceStore.swift`; the new page has its own source types.

## Shared logic (`HomeSchedules`)

`OwnerSchedules` (one owner: its members, each read or not) becomes `ScheduleBoard` (rows, sections, next,
not read). Pure; each app maps its own sources into it. A row keeps the write handle of each member.

## Safety

- Reads never write. A bulb write re-reads the bulb first, changes one slot, and reads it back; "saved" is only
  said when the read-back matches. The bulb at the address must be the expected one (its MAC) before a write.
- A bulb takes a single `E0 05` slot frame and leaves the other five slots alone. Tried on one real bulb (firmware
  with the E0 table) on 2026-12-28: all six echoed, one paused, resumed, the table and the lamp as before.
- A change names the exact record that was read (its bytes are the handle), so a timer changed elsewhere is refused.
  When the read-back differs, all six saved slots are sent again. Changes and reads of one light queue, so a read
  never shows a state that is about to be put back. The queue is per app: two devices changing the same light within
  about 2 s can undo one of the changes.
- A group write reports which light did not take it. A failure stands on its row; when no row can carry it (the timer
  was changed elsewhere, or the light's earlier timers could not be put back) the page shows an alert, which lists the
  lost timers and can copy them.
- While a change runs, a spinner replaces the row's switch until every light is read back; after 15 s the row says it
  is still waiting. The light form closes on Save, because a silent light can take minutes to be given up.
- The Mac light panel writes a light's whole list, so it is locked during a Scheduler change and reloads after it,
  once its own save or read has ended. That read drops what was not saved, so the panel then names the lights concerned.
  For a group it reads every light into one list and writes each light only its own timers as edited there; a light
  that was not read is named and never written. A new timer goes to every light that does not hold the same one yet, so
  adding it again gives it to those that missed it. Save sends the records each light's list was read from, and a light
  that holds anything else by then is refused and keeps what it has; older firmware has no such records to compare,
  so a change made there meanwhile is still overwritten. There is no command that writes one list to a whole group.
