# Port the desktop's Python bridge to Swift

Goal: the macOS app stops spawning `bridge.py` (repo root) and its bundled Python runtime (done
2026-12-08, see Seam and milestone F). Local LAN control is kept and ported. Decided with the user 2026-12-08.

## Seam

`HomeBridge.request([String: Any]) -> [String: Any]` (Sources/MyHomeCore/HomeBridge.swift) is the
seam. The native backend implements the command surface and reply shapes the Python bridge had, so
DeviceStore and its callers did not change. The backend was switched by ONE config value (not per
command: devices.json, per-device locks and the App API session must have one owner).
**Status 2026-12-08: the Python runtime is removed (milestone F).** `BridgeClient` and the switch
are gone; `HomeBridgeFactory` builds the native bridge only, and on a missing or invalid config it
logs an error and returns `UnavailableBridge`, which answers every request
`{"ok": false, "error": <NativeBackend.unavailableText>}`.

## Command surface (what Swift sends; bridge.py line anchors)

| cmd | bridge.py | transport | Swift port |
|---|---|---|---|
| ping | :3932 | none | trivial |
| list | :756 | devices.json | store |
| status | :521 | LAN → IoT Core getstatus → App API | TuyaLocal + TuyaCloud |
| set | :596 | LAN → IoT Core sendcommand → App API publish | TuyaLocal + TuyaCloud |
| rename | :658 | IoT Core → App API, mirror to store | TuyaCloud renameDevice |
| setroom | :716 | devices.json only | store |
| rescan | :777 | cloud roster + LAN UDP discovery + ARP | TuyaCloud + TuyaLocal discovery |
| cloudsync | :2151 | roster identity merge, prune after 2 misses, rooms | TuyaCloud devices/roomMap + store |
| cloudstatus | :3047 | getconnectstatus → App API | TuyaCloud deviceOnline |
| specs / codemap | :2945 / :3033 | spec fetch, writes codes/spec | TuyaCloud productSpecs |
| schedules, schedadd/edit/del/toggle | :3442–3817 | timers | TuyaCloud timer* |
| dplast | :3419 | App API | TuyaCloud dpLastChange |
| config / setconfig | :2734 / :2785 | tinytuya.json (masked; validates creds) | store + IoT Core (open question) |
| appapi_signin | :2556 | App API email code | TuyaCloud Auth |
| briturnscan | :973 | UDP 48899 `HF-A11ASSISTHREAD` | BriturnLAN |
| briturnset / group / setgroup | :1239 / :1359 / :1393 | TCP 5577 Zengge packets | BriturnLAN |
| briturntimers / timerset / timersetgroup | :1790 / :1879 / :1919 | TCP 5577 E0 timer slots | BriturnLAN |

Dead to the desktop (not ported): `briturnstatus`, `gh_list`, `gh_states`, `gh_action` (Google Home).

## Behaviour that must be kept

- **Concurrency:** one lock per device id held for the whole exchange; at most 8 requests in
  flight (bridge.py:4020-4048). The status sweep relies on this throttle.
- **Errors:** keep the tinytuya codes and texts for 901/905 (connect) and 914 (key/version).
  `Control/WriteRetryPolicy.swift:93-108` and `Control/DeviceController.swift:545` match on them.
- **Set:** never resend to the same IP. Retry only after the device's MAC is found at a new IP.
  A device echo is the confirmation. With no echo, do one status readback; a failed readback still
  returns `ok` with `confirmed:false`.
- **Status:** a local failure falls back to the cloud, but the reply carries the ORIGINAL local
  error. A cloud success adds `via`.
- **local_health.py:** devices with a recent 914 go cloud-first, with backoff (default 300 s, max 3600 s).
- **lan_recovery.py:** on 901/905, look the MAC up in `arp -an`, persist the new IP and retry
  within a 3 s budget. Unknown MAC → one background sweep (300 s cooldown).
- **tuya_probe.py:** off by default, so not ported.
- **Store:** `devices.json` keeps the same format, so a rollback to Python still works. Writes are
  atomic (temp file + fsync + replace), 0600, field-level merge by id. Data dir is
  `~/Library/Application Support/MyHome` (or `MYHOME_DATA_DIR`).
- **Sessions:** reuse `appapi-session.json` so the user is not asked for a new email code.
- **No hardcode:** ports, timeouts, backoffs and broadcast subnets come from config. Protocol
  mandates (frame markers, command ids, the UDP discovery key) may be named constants.

## Device scope (2026-12-08)

47 devices: 26 Briturn (Zengge LAN), 13 Tuya v3.5, 4 Tuya v3.4, and 4 with no IP (cloud only).
Tuya LAN therefore needs v3.4 (55AA framing, session key, HMAC) and v3.5 (6699 framing, AES-GCM)
only. Older versions are out of scope and go to the cloud.

## Milestones (each has an offline acceptance check)

- **A. TuyaLocal** (new target):
  - Scope: framing, crypto and session negotiation for 3.4/3.5; a status/set exchange per socket;
    no heartbeat or persistence.
  - Nonces come from an injected source.
  - Acceptance: golden vectors generated from the repo's tinytuya with fake keys, plus a live
    exchange against `tools/fake-v35-device.py`.
- **B. Exchange layer:** per-device locks, the 8-request cap, error codes, set and readback rules,
  local_health and lan_recovery.
- **C. BriturnLAN** (new target):
  - Scope: UDP discovery, TCP 5577 packet builders and parsers, E0 timers. Read bridge.py:908-1960
    directly.
  - Acceptance: byte fixtures produced by the Python builders.
- **D. Store and discovery:** devices.json store (atomic, merge, 0600); Tuya UDP discovery and decrypt.
- **E. Native backend:** dispatch every command above onto A–D plus TuyaCloud, with the same
  reply shapes. Acceptance: shapes pinned by scrubbed recordings of read-only bridge commands.
- **F. Switch (done):**
  - Flip the config value; check the Mac app's local-network usage string and entitlements.
  - Live check with status reads only. A real `set` needs the user to name the device.
  - **Python runtime removed 2026-12-08:** `build-standalone.sh` no longer fetches
    python-build-standalone, copies bridge.py/tinytuya or pip-installs; `BridgeClient`, the
    `enabled` switch and every `bridge.py`/`bridge-runtime`/`.venv` path are gone from the app. The
    repo-root Python files stay: the repo is the tinytuya library and the test-vector generators
    import them.

## Decisions (user, 2026-12-08)

- **Local first:** "We can't solely rely on cloud." Local LAN control stays the primary path for
  every Tuya and Briturn device that has one.
- **IoT Core kept:** Tuya IoT Core (OpenAPI, apiKey/apiSecret) stays as a fallback, ported as the
  `TuyaOpenAPI` target.
- **Bluetooth first (user, 2026-12-10):** a Tuya `set` goes over Bluetooth LE before everything
  else when the device was heard nearby (the `TuyaBLE` target: `TuyaBLERouter` listens for adverts,
  serializes per device, keeps the link for an idle time). Only a write the device itself reports
  back counts (reply `via: "bluetooth"`, `confirmed: true`); any miss falls through to the order
  below unchanged. Status reads never use it. Off unless `tuyaBLE` is in the backend config
  (`NativeBackend.config.backend.tuyaBLE` in Xcode/Info.plist; the iPhone app reads the same
  section as top-level `tuyaBLE` in its plist). A dp whose product-spec type is missing, raw or
  bitmap is never sent over Bluetooth.
- **Fallback order** (same as bridge.py), after the Bluetooth step above:
  1. Local LAN.
  2. IoT Core.
  3. Smart Life App API.
