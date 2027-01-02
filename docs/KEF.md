# KEF LS50 Wireless II in MyHome

Native Swift adapter (`MyHomeApp/Sources/MyHomeCore/KEF/`) that controls a KEF LS50 Wireless II over its local HTTP API: power (On/Standby), volume, mute and input. Spec: `docs/plans/2026-11-07-kef-ls50-wireless-ii-design.md` (MYHOME-KEF-001).

## Status: protocol pending device qualification

Request/response shapes below come from **open-source reference clients** (pykefcontrol's `KefConnector`, the same `getData`/`setData` API KEF Connect uses). **Nothing has been verified on real hardware yet.** Hardware acceptance remains an open release criterion.

| Operation | Request | Value |
|---|---|---|
| Read | `GET /api/getData?path=<path>&roles=value` | JSON array; first element typed, e.g. `{"type":"i32_","i32_":35}` |
| Write | `POST /api/setData` `{"path","roles":"value","value":{"type":T,"T":V}}` | |
| Volume | `player:volume` | `i32_` 0…100 |
| Mute | `settings:/mediaPlayer/mute` | `bool_` (**from the spec; the reference client fakes mute with volume 0 — confirm on device**) |
| Input | `settings:/kef/play/physicalSource` | `kefPhysicalSource`: `wifi`, `bluetooth`, `tv`, `optic`, `analog`, `usb` |
| Power | same source path | write `powerOn` to wake, `standby` to sleep |
| Power readback | `settings:/kef/host/speakerStatus` | `kefSpeakerStatus`: `standby` / **`powerOn`** (observed; reference clients say `poweredOn`, both accepted) |
| Identity | `settings:/releasetext` (`<MODEL>_<fw>`; `modelName` is a hardware code like `SP4025`, so the model comes from releasetext), `settings:/system/primaryMacAddress` | `string_` |
| Volume ceiling | `settings:/kef/host/maximumVolume` | `i32_`, optional |

Waking is a *source write*, so choosing an input in standby wakes the speaker on that input: one write, no `powerOn` first. Scenes and the assistant do that; the input pickers on screen stay disabled in standby. MyHome still refuses volume and mute in standby (in the store, not only the UI).

## Hardware findings (LS50 Wireless II, firmware 420.390…, qualified 2026-11-07)

* Mute write/readback, volume write/readback and input write/readback all work, unauthenticated, via the endpoints above. Mute does not change volume.
* **Volume is per input**: each source remembers its own level (observed 8, 30 and 95 on different inputs). Switching input changes the reported volume.
* **Power is slow and asymmetric**: after `standby`, `physicalSource` flips at once but `speakerStatus` stays `powerOn` for several seconds; `powerOn` takes 3–6 s to show. MyHome derives standby from `physicalSource == standby`, treats `powerOn` as a wake marker (not an input), and polls power readback up to `KEFConfig.powerSettleTimeout` (12 s).
* **A wake sent too early is ignored** (2027-01-02): after `standby` the status turns `standby` within about 4 s, and a wake (`analog` or `powerOn`) written at that moment was ignored in most runs, leaving the new source on show and the speaker asleep. Written 0.5 s later it worked. `KEFClient.isAwakeOnceSettled` therefore waits for the status and then `KEFConfig.standbySettle` (1 s) before a wake.
* **An "off" sent too early is ignored too** (2027-01-02, seven runs): `standby` written from the start of a wake until about 4 s after `speakerStatus` turns `powerOn` (about 10 s in all) shows as the source at first, then the source returns to the input and the speaker stays on. `KEFClient.switchOff` therefore lets a wake end first, sends `standby`, waits until the speaker is in standby, and sends it once more if the input comes back. An "off" so takes as long as the speaker needs.
* **`powermanager:target` shows a wake at once** (2027-01-02): `powerTarget.target` is `online` while the speaker is on and within 0.2 s of an accepted wake, about 6 s before `speakerStatus`; asleep, or after an ignored wake, it is `networkStandby`. It also reads `online` for the first 3.5 s of entering standby, when the source is already `standby`.
* **An input write wakes the speaker** (2027-01-02): `analog` written in standby showed in `physicalSource` at once and as `speakerStatus` `powerOn` after about 6 s, with the volume unchanged. After its mains power comes back the speaker starts up in standby.
* **`powerOn` written to a speaker that is on takes it off its input** (2027-01-02): a speaker playing from `analog` read back `powerOn` as its source and was still there 8 s later.
* **`powerOn` written while the speaker wakes on an input** (2027-01-02) took the source off `analog` for about 7 s; then it read `analog` again. `KEFClient.setPower(true)` therefore sends nothing when the source is not `standby` and the power target is `online`: the speaker is on, or waking, whichever app or device woke it. Not measured: what the source and target read just after mains power returns.
* State is readable in standby.

## Setup

1. Settings → Speakers → **Add Speaker…** (or Speakers sidebar → Add Speaker). MyHome scans the network (Bonjour `_kef-info._tcp`, instance name `<mac>@LS50WII`) and lists verified speakers; click **Add**. Each candidate is confirmed by a read-only identity fetch whose MAC must match the advertisement. Optional name/room can be typed first.
2. If nothing is found (speaker off, different VLAN, mDNS blocked), use **Enter address manually** → address → **Test Connection** → **Add Speaker**.
3. Re-adding the same speaker (same MAC) updates its address and keeps its name and room. Removing a speaker only deletes MyHome's local record.

`swift run KEFProbe discover` runs the same scan from the command line. macOS shows a Local Network prompt on first scan; the app declares `NSBonjourServices` for it.

## Qualification procedure (read-only first)

```bash
cd MyHomeApp && swift run KEFProbe <speaker-ip>
```

`KEFProbe` issues `getData` reads only. Record firmware and observed shapes here (no real MAC/IP in git). Then qualify writes one at a time at a low listening level: power, volume, mute/unmute without a level reset, each input, unreachable address, reconnect, app restart, packaged app.

### Validation record

| Item | Result |
|---|---|
| Firmware / model | Read-only probe 2026-11-07: releasetext `LS50WII_V41192`, hardware code `SP4025`, firmware `420.390.390.070.0000` |
| Authentication required | None: all reads returned HTTP 200 unauthenticated (`webserver:addUser` not implemented) |
| Mute path/type | `settings:/mediaPlayer/mute` → `bool_`, read and write confirmed |
| Inputs present on LS50W2 | `analog` observed as current source; others assumed, pending |
| State readable in standby | Yes |
| Volume limit path | `maximumVolume` = `i32_` (95 observed); `volumeLimit` is a `bool_` flag, not a number |

## Behaviour

* Refresh rides the existing poll cycle: 15 s for speakers on screen, ≥ 60 s otherwise; 3 s request timeout; one exchange per speaker; failures back off 30/60/120 s capped at 300 s; manual Refresh bypasses once. Defaults are `KEFConfig` (UserDefaults overrides, clamped).
* Writes are never replayed. After a write one readback decides the outcome; HTTP 200 alone is never "confirmed". Rapid volume changes coalesce (last intent wins) and stay ordered around power/input.
* A stale reading is labelled **stale**, never shown as current. Offline ≠ standby.
* **Address changes heal themselves**: when a refresh fails (unreachable, or another device now answers at that IP), MyHome runs one shared Bonjour scan (detached from the poll cycle; at most once per `KEFConfig.rediscoveryCooldown`, 120 s, UserDefaults `kefRediscoveryCooldownSeconds` clamped 30…3600; the detail panel's Refresh button bypasses). If the same speaker — discovery verifies its MAC — answers at a different address, the record's address is updated (name/room kept) and it is read once. A record edited or removed during the scan is left alone.
* **A scene waits for a speaker that is starting up** (`SceneRetry`, the rule all three apps use for every device type): its steps are held while the scene's other steps run, and the speaker is read again, 5 s after each failed read, until about 90 s have passed (one read of a silent address can itself take up to 30 s; UserDefaults `speakerWakeRetrySeconds` 1…60, `speakerWakeWindowSeconds` 0…300; other devices are checked every `sceneRetryDeviceSeconds`, 15 s, 1…60). It counts as up once a read also gives its power state. A power-off step is not held. On the Mac the wait runs after `SceneRunner.start` returns, like a "Wait" step, so voice never blocks on it.
* Assistant: "turn on the living room speakers", "set KEF volume to 30 percent", "mute the speakers" / "unmute KEF", "switch KEF to TV", "what volume are the speakers at?".

## Troubleshooting

* *Needs Setup*: the speaker answered 401/403 — authentication is not implemented yet; record the response here and file the finding.
* *Offline*: speaker unreachable on the LAN. A changed DHCP address is picked up automatically within one scan (see Behaviour); if mDNS is blocked between the Mac and the speaker, re-add it by address — name/room are kept. A DHCP reservation for the speaker avoids the move entirely.
* *Unsupported model*: only LS50 Wireless II is in scope.
