# RELEASE NOTES

## Unreleased

### MyHome app
* Fix: choosing a KEF speaker's input in a scene or by voice wakes a speaker that is in standby, on that input (iPhone, iPad, Mac). Before, the step was refused without anything being sent, so a scene that switches the speaker's plug on and then picks its input always failed: the speaker starts up in standby. The step ends once the speaker reports that it is on (about 6 s). Volume and mute still need the speaker on.
* Fix: turning on a KEF speaker that is already on no longer takes it off its input (iPhone, iPad, Mac). Before, a scene that turns the speaker on and picks AUX could leave a speaker that was already playing from AUX on another source. Turning it on now sends nothing when the speaker is on, or already waking, whichever device woke it.
* Fix: a KEF speaker that was switched off a few seconds ago can be turned on, or woken on an input, again (iPhone, iPad, Mac). Before, it ignored the command while it was still going to standby; MyHome now waits until it can take one.
* Fix: a KEF speaker that has just been turned on can be turned off again (iPhone, iPad, Mac). Before, it ignored an "off" for about 10 s after it started to wake, stayed on, and MyHome said it was off. Turning it off now ends once the speaker is in standby (about 5 s; 9 to 15 s just after a wake), and is sent a second time if the speaker ignored it. On iPhone and iPad, turning a room off by voice or in a scene now includes a speaker that is still turning on.
* Fix: locking the iPhone or iPad right after a tap no longer stops a KEF speaker command halfway: MyHome asks iOS for the time to finish it, also for "Turn all off" and for a whole room. A KEF command that still does not fit is dropped; it is not sent when the app is opened again. A KEF "on", "off" or input change whose check of the speaker takes longer than 12 s is not sent late on the Mac either.
* Fix: turning a room off, or everything, switches the plugs off after the KEF speakers, so that a speaker on one of them is off before it loses power (iPhone and iPad; on the Mac for a spoken or typed command and for "Turn Room Off").
* Fix: on the Mac, "Turn Room Off" and the icon on the speaker's tile now switch a KEF speaker. Before, both sent it nothing.
* New: on the Mac, an off for a room or for everything leaves on what is set to Keep on (marked on the iPhone or iPad, and received through the sync): "Turn Room Off", a spoken or typed command, and whatever a model (housekeeper or planner) picks. The dialog and the answer name what stays on. A direct command that names the device, its own switch and a scene's steps still switch it off. The Mac follows the list only while it syncs: "Stop syncing" drops it there (it asks first, and names what would no longer stay on), and choosing the folder again brings it back. When everything that is on in a room is set to Keep on, "Turn Room Off" says so instead of being greyed out. Known limit: a light group with several lights, and any request the housekeeper has to interpret, is refused when it is set to Keep on even if you named it, as the assistant on the iPhone does.
* Fix: an off for a room or for everything goes by the newest Keep on list iCloud has delivered to the device (iPhone, iPad, Mac): a typed or spoken command, Siri, a scene on iPhone and iPad, "Turn Room Off" and "Turn All Off" first read the sync file. Before, a mark just made on another device was missed until the app next synced. The off waits for that read for at most 3 s (`MyHomeSyncRequestWaitSeconds`, looking again every `MyHomeSyncRetrySeconds` while iCloud is still downloading the file), then goes by the last list the device had. An on never waits. On the Mac a direct command that names one device, its own switch and a scene's steps don't either; an off a model picks does. On iPhone and iPad every off through Siri, the assistant or a scene waits, because a kept item is refused there even when named; a scene reads the list again after each wait step and each time it asks an item that did not answer. Known limits: something turned on during that wait can still go off with the room (on the Mac, and a light group on iPhone and iPad), and a mark iCloud has not announced to this device yet is still missed.
* Fix: a speaker's progress indicator no longer stops early when a second change to the same control starts before the first has ended, and a replaced speaker command on the Mac no longer always says it was a volume request (KEF and Cast).
* Fix: a scene waits for each Briturn light's own answer before it says "done" (iPhone, iPad). Before, a command sent over Bluetooth counted as done the moment it was queued, so a light that never took it was neither retried nor reported. A light that does not answer now goes into the scene's 90 s retry, and is reported as "didn't respond" if it stays silent. A scene started by a tap also asks iOS for background time, as a Siri run did already, so locking the phone right after the tap no longer cuts it off at once; when that time runs out the scene stops. A Bluetooth command that was frozen together with the app is no longer resent through the cloud when the app wakes, which could switch a light hours later. Known limit: in a whole-room step a light that stays silent ends as sent, not confirmed.
* Fix: Siri and the voice assistant find a device named with its room (iPhone, iPad): "study room fan" is the "Study Fan" in the "Study room". Before, only the exact name or a part of it matched, so the request ended in "I couldn't find a device". The room also picks between two devices of the same name. The Mac already did this. The example `agent.systemPrompt` now asks for a problem only when a tool result reports one: the on-device model added "I couldn't find…" to requests that had worked. An existing `TuyaCloud.plist` needs the same line.
* Fix: a scene no longer skips a device that was just powered on (iPhone, iPad, Mac): speakers, Tuya devices, Briturn lights and, on the Mac, Cast devices. It runs its other steps, keeps checking the silent device for about 90 s (`speakerWakeWindowSeconds`; speakers every 5 s, `speakerWakeRetrySeconds`; others every 15 s, `sceneRetryDeviceSeconds`), then runs that device's steps in order. Checking only reads; the step is sent again only once the device answers, and not when the device already shows the wanted state. In a light group, and in a room step on iPhone and iPad, only the silent members are retried. Only silence is retried: a device that refuses, can't do it, is busy, is kept on or has been silent for weeks is reported at once, and switching off something already off the network never waits. The first answer says "still trying Fan"; on the Mac a device that fails after that is announced for voice runs and scheduled runs. On iPhone and iPad Siri answers after 25 s at the latest (`sceneSiriAnswerSeconds`) and the scene goes on in the background. Known limits: iOS may end that background run before the 90 s are over, and a scene with a device that is unplugged for good takes the full 90 s to finish until that device counts as silent for weeks.
* New: the Mac has the wallpaper picker too (Settings > Wallpaper, or View > Change Wallpaper…): the day and night gradients, your own photo (choose a file or drop it on the card), or Apple's wallpapers. One picture runs behind the sidebar, page, details panel and command bar, and stays still when the details panel opens. Each device keeps its own choice. `MyHomeApp/scripts/make-apple-wallpapers.swift` now also makes the Mac's larger set in the gitignored `Config/AppleWallpapersMac`; a Mac build bundles it when it is there
* New: scenes are shared between the iPhone, iPad and Mac. The Mac joins the iPhone's sync through one file in iCloud Drive (Settings > General > Sync; pick the same folder on each device, once). It shares its scenes, follows the Keep on list, and passes the other apps' favourites, Keep on, rooms and light names on untouched. Each app runs what it can, says which step it can't run, and keeps that step for the others. The iPhone and iPad can now set a speaker's input, volume and mute in a scene (the speaker must be on for volume and mute); the Mac can run steps saved there as a data point, such as opening a curtain. Every app now counts a scene's actions the same way, without its waits. Known limits: white and colour light steps and whole-room steps made on the iPhone or iPad don't run on the Mac; a scene's times are still kept by the Mac, which picks up edits when it opens, comes forward or wakes. The scene layout is in `MyHomeApp/Sources/HomeSync/SharedSceneFormat.swift`; the sync file is now version 2, which earlier builds leave alone.
* Fix: a Tuya device is in the same room on every device (iPhone, iPad, Mac). The Tuya account now decides. Adding a device again over Bluetooth puts it back in its earlier room; picking a room on the Mac moves the device in the account instead of only on that Mac, and says so when the account refuses; and a remembered room is dropped once a complete read of the account's rooms no longer has it. Before, a re-added fan showed its old room on the iPhone and Mac and "Other" on the iPad.
* Fix: the small secondary words on glass (a tile's "On", a room card's contents) stand out from the wallpaper behind the glass (iPhone, iPad, Mac). The system grey took on the colour behind clear glass, 2.5:1 to 4.9:1 on Apple's wallpapers; they now use the main ink at `glassSubtextOpacity` (0.9). By Night a picture wallpaper is darkened more (`photoNightScrimOpacity`, 0.6), because even pure white fell short on bright pictures. Known limit: by Day on the clearest glass, two dark pictures (Sonoma Horizon, Radial Sky Blue) stay a little under 4.5:1.
* New: Apple's wallpapers in the wallpaper picker (iPhone, iPad; Accounts > Wallpaper). iOS gives apps no public way to read the system's wallpapers, so `MyHomeApp/scripts/make-apple-wallpapers.swift` copies the still ones from this Mac and Xcode's iOS runtime into the gitignored `Config/AppleWallpapers`, and the build bundles them when they are there. Those with a light and a dark version follow day and night. Live and layered wallpapers are not pictures and are not offered. A picture in the picker is now cropped to its card; a wide "Your photo" used to spill over its neighbour. The pictures are Apple's artwork: for your own devices only.
* Fix: the app's glass follows the Liquid Glass slider (iPhone, iPad; iOS and iPadOS 27, Settings > Appearance > Liquid Glass). The controls in a light's card and the full light page keep their own dark look. White fills painted on glass vanished at Tinted: the chosen sidebar row and segment, the microphone, and quiet buttons. They now use the system fill, and a surface's main button (talk, send, Run, Connect) is black by day and white by night. A disabled button dims its symbol, not its glass. Screen titles stay white on the wallpaper, and their bar buttons are the same glass as the rest.
* Fix: the iPad sidebar takes taps under a photo wallpaper. The photo was laid out over the whole window and caught every tap meant for the sidebar. The photo now also fills the window to its top and bottom edges.
* Fix: the assistant keeps working with Command Code's Provider API, which refuses requests without a conversation id from 2026-12-23 00:00 UTC (`session_id_required`). Every cloud-model request (housekeeper, planner, tool probe; Mac, iPhone and iPad) can now carry one stable id per conversation in a header whose name is configuration only: `plannerConversationHeader` in the Mac app's settings, `agent.conversationHeader` in `TuyaCloud.plist` on iPhone/iPad. Unset sends nothing. On the Mac a conversation lasts as long as the housekeeper's memory, and every tool round shares its id. On iPhone/iPad it lasts until the Voice screen is cleared; Siri requests are one-offs.
* Fix: a voice command is no longer read as a language you don't speak (Mac). On 2026-12-21 "speaker" came back as German "Schwieger". It uses the Latin alphabet, so the script guard let it through. When Qwen3-ASR (MLX) reports a language outside `speechQwenExpectedLanguages` (default English, Chinese), the clip is decoded again in the voice locale's language, or dropped. The guard's log line is now kept in the system log.
* Fix: the wake word no longer goes deaf for good (Mac). On 2026-12-20 a virtual-mic driver install restarted coreaudiod and the wake word stayed armed but heard nothing for hours. The capture now reopens when the audio server restarts, and restarts when its buffers stop. When the default input sends only digital silence for 30 s (a virtual mic whose app stopped), voice input (wake word and command) moves to a real microphone. It moves back once the default input has sound again. The system default input is never changed. See the Self-rescue bullet in `docs/MyHomeAssistant.md`.
* Fix: honest multi-device control. Each Tuya write now carries its own outcome (`SetDpsResult`), so concurrent writes can no longer report another device's error, and a device with no address is refused with a clear reason ("no Bluetooth control path for this device type") instead of a silent failure. Timeouts and connection errors from Tuya, Briturn, KEF and Cast count as unknown outcomes rather than rejections. An idempotent command whose outcome is unknown is read back and retried once, but only while at least 4 s of the device's 20 s budget remain. That covers fast errors and a full 6 s bridge timeout. A definite rejection, and play or resume, are never retried. The reply says how many tries were made ("… it may not have changed (tried 2 times)"). Different devices, including the clauses of a compound voice command, are written in parallel (3 by default). Writes to the same device stay in order. Every device has its own time budget inside one overall budget, so one slow device no longer holds up the rest. Settings (Settings → Assistant shows the first two): `controlRetryMax` (1), `controlRetryBackoffSeconds` (1.5), `controlParallelDevices` (3), `controlPerDeviceBudgetSeconds` (20), `controlGlobalBudgetSeconds` (40). Also fixes `Deadline.run` hanging forever when its caller was already cancelled.
* New: Google Home / Nest Mini (Google Cast) speakers — local control through the pure-Swift [SwiftCast](https://github.com/CreatureSurvive/SwiftCast) sender (`MyHomeCore/Cast`): discovery over Bonjour, volume and mute in the unified control layer and voice, play/pause/stop on the running session, and cards in the Speakers category. **The app now requires macOS 14** (SwiftCast's floor). See [docs/Cast.md](docs/Cast.md).
* New: music on Google Home / Nest speakers — saved radio stations, any audio URL, and audio files from the Mac (local file server), with voice ("play jazz on the study room speaker", pause/resume/stop). The Mac holds a connection open while playing.
* New: "play jazz music on the study room speaker" — with no saved station, the phrase searches YouTube (unofficial, anonymous) and plays the first regular video.
* New: YouTube links as saved stations or via Play URL on Google Home / Nest speakers, through the YouTube receiver (unofficial lounge API; regular videos play, 24/7 live streams are refused by the speaker).
* New: KEF LS50 Wireless II support — a native LAN adapter (`MyHomeCore/KEF`), a Speakers category with card, detail panel and menu controls, and power/volume/mute/input in the unified control layer, voice grammar and assistant. Protocol shapes are reference-derived and pending hardware qualification; see [docs/KEF.md](docs/KEF.md).
* Fix: a KEF speaker showed **Offline** after its router gave it a new IP address. When a saved speaker stops answering (or another device answers at its old IP), MyHome now re-scans Bonjour (at most every 2 min, `kefRediscoveryCooldownSeconds`; the speaker Refresh button bypasses), and if the same speaker — matched by MAC — answers elsewhere, updates the saved address and keeps its name and room.

## v1.20.0 - Monitor Reliability, Security & Bug Fixes

Release rollup. The **Monitor reliability** changes below ship in this PR; the
**session crypto hardening** and **bug-fix** bullets come from their own PRs and
are listed here so the release changelog is complete.

### Voice, Siri and natural-language control (MyHome app)
* Fix: voice commands were often answered "Sorry, I didn't understand that" because the first word was lost — Silero VAD already opens a segment ~0.3 s before detection, and the pre-roll prepended at detection repeated that audio, so both offline engines dropped the verb ("Set the study fan…" → "The study fan…"). Pre-roll is now aligned to the segment start and audio is segmented per VAD window even when the tap coalesced. The parser also accepts Qwen3-ASR spelled numbers ("fifty percent", "twenty five"), SenseVoice's glued "to2", and a leading "off/on" when the verb was clipped. A reply that cannot be matched now shows what was heard (`I heard "…" but couldn't match it to a command`), and an empty session says "I didn't hear anything." Engine, decode time and mic start-up latency are logged at .info; the transcript only at .debug, marked private.
* New unified device-control layer in `MyHomeCore/Control` (`DeviceCommand`, `CapabilityMap`, `DeviceResolver`, `DeviceController`): every interaction path resolves a device by name/room/group/kind (ambiguity is surfaced, never guessed), checks policy (control path, reachability, capability), writes through the existing `DeviceStore` paths and verifies against the store's published state with a configurable timeout — no new device polling. Results carry per-device outcomes and a spoken summary.
* Dashboard command bar with typed and push-to-talk voice commands (`turn off the bedroom lights`, `set the study fan to 50%`, `open the study curtain`, `is the study fan on`), spoken replies, confirmation for multi-device requests and a choice when several devices match. On macOS 26 with Apple Intelligence, free-form requests are planned by the on-device Foundation Model; the plan is confirmed before it runs, and the app falls back to the direct grammar elsewhere. Settings → Assistant.
* Optional cloud planner for free-form requests (Settings → Assistant): Anthropic API or any OpenAI-compatible server (editable base URL, free-text model, Keychain-stored API key, timeout, max tokens, Test connection). Default is no model; Apple on-device planning is now opt-in. Plans are always confirmed first; only names/kinds/capabilities and the command are sent. The on-device planner no longer overflows its 8,192-token window (compact budgeted catalogue, fresh session per request, one smaller retry), planner/command awaits are time-bounded with a Cancel button, and spelled-out numbers ("to two") are understood by the rule parser. See `docs/MyHomeAssistant.md`.
* Test connection now recognises an OpenRouter **provisioning key**: on a 401/403 from `openrouter.ai` (Jev decider or the cloud planner) it makes one follow-up `GET /api/v1/key` with the same key (https, no redirects, no retries, timeout from settings, body never logged) and reports "PROVISIONING key — create a normal API key", "normal key the service does not accept", or "invalid or deleted"; any other failure keeps the original message, and non-OpenRouter hosts make no extra request. See `docs/MyHomeAssistant.md`.
* Voice input no longer uses Apple Speech: push-to-talk now runs offline on sherpa-onnx (pinned 1.13.8) with Qwen3-ASR as the primary engine and SenseVoice as the fallback, Silero VAD endpointing, a permission-handshake watchdog, bounded model-load/flush timeouts and a dead-engine restart — the design of the Pop app's speech layer. Models installed by Pop are reused read-only; otherwise Settings → Assistant → Speech engine installs them (~1 GB). Device and room names bias Qwen3-ASR as hotwords. See `docs/MyHomeAssistant.md`.
* App Intents for Siri/Shortcuts (`Set Device Power`, `Set Device Level`, free-text `Control Home`) over the same store, plus a checked-in Xcode project (`MyHomeApp/project.yml` → `MyHome.xcodeproj`) that builds a signed bundle with usage strings, entitlements and App Intents metadata. `scripts/build-standalone.sh` gains the microphone and speech usage strings. See `docs/MyHomeAssistant.md`.

* User-configurable global hold-to-talk shortcut (Settings → Assistant, unset by default): press and hold anywhere to listen, release to run the command through the same assistant path as the command bar, even with every window closed. Carbon hot key (key-down and key-up, no Accessibility permission), validated bindings (modifier required, system combos warned), live re-registration, conflict errors, and a non-activating floating HUD with the transcript, result and Yes/No for pending confirmations. See `docs/MyHomeAssistant.md`.

* Opt-in "Hey Home" wake word (Settings → Hotkey → Wake word, off by default): an offline sherpa-onnx keyword spotter (zh-en zipformer, ~33 MB one-time download) on its own microphone engine hands off to the same recogniser and assistant path as hold-to-talk, with a chime and the HUD. The mic is released while a command is heard, the assistant works or a reply is spoken, while the hotkey is held and during sleep; a 90 s watchdog frees a lost pause. Tuned on a real voice: a fresh keyword stream per arm/detection (sherpa's stream reset decays detection), threshold 0.1, 4 trailing blanks (rejects "Hey Homer"), 16 paths. The phrase is user-editable (English words, Chinese characters or pinyin such as 小家小家 / hei1 hou3), validated against the model on Save. A wake-phrase-only utterance is ignored, a leading wake phrase is stripped, and a wake waits up to 10 s for the command (`wakeNoSpeechTimeoutSeconds`) before ending silently; once the user is talking the clock is off, and 3 s of quiet (`wakeHangoverSeconds`) ends the command, so a thinking pause mid-sentence no longer cuts it. Saying just "ignore", "dismiss", "cancel", "never mind", "算了" or "取消" (`voiceDismissWords`) ends any voice session silently instead of reaching the assistant. Also fixes spoken replies whose last utterance never cleared `isSpeaking`. See `docs/MyHomeAssistant.md`.
* Fix: after a spoken question ("which fan?", "… Go ahead?") the assistant now listens for the answer. Once the question has been read out, the mic reopens on its own and the question stays on the HUD; silence ends it quietly, at most 3 questions in a row (`voiceFollowUpMaxTurns`, `voiceFollowUpEnabled`). Saying "never mind" / "算了" now also drops the open question or plan.

* Speakers are muted (or ducked, Settings → Assistant → While listening; default Mute, or Off) while the microphone is open for hold-to-talk or the command-bar mic, so music and video do not interrupt listening. The exact previous mute/volume is restored on release, cancel, error, quit and sleep and before the spoken reply; an already-muted output stays muted, a changed default device is left alone, and a persisted record recovers a mute left by a crash on next launch. Outputs with no mute control fall back to volume, or report "Cannot mute this output". See `docs/MyHomeAssistant.md`.

* New **Jev decider** provider (Settings → Assistant → Natural language): when the rule parser cannot settle a request, OpenRouter's decisions endpoint is asked which device (Stage A, from the compact device catalogue) and which of that device's supported actions (Stage B); values come from the transcript. A match is accepted only at `probabilities[choice]` ≥ the threshold (default 0.7, never below the 0.3 floor) and is always confirmed before it runs; below-gate, unmeasured or failed answers fail open and ask "Jev wasn't sure — did you mean …?". Settings: endpoint, model, Keychain key (or `OPENROUTER_API_KEY`), threshold, per-attempt timeout, Test connection. Plain commands never leave the Mac. See `docs/MyHomeAssistant.md`.

### Briturn Cloud account (MyHome app)
* Settings → Cloud now includes Briturn email/password sign-in with US/Europe/China server selection, masked account status, Keychain session storage and local sign-out. Passwords are not saved. Signed-in Briturn devices now sync into the dashboard/menu by MAC identity, with cloud status and power/RGB/brightness/CCT control for the verified Wi-Fi lighting model, local transport fallback, batch group commands, and readback verification. See `docs/BriturnCloud.md` for protocol and validation details.
* Briturn cloud is now the base for Briturn lights: the dashboard lists exactly the cloud's lights (bridge-only lights are kept and logged, BLE-only cards are dropped once synced), and group names/membership come from the cloud, overriding local groups. Group editing for cloud lights is disabled with a message; local group data is retained as an offline fallback.

### Dashboard ordering (MyHome app)
* Every dashboard category — Fans, Curtains, Lights, Plugs, Climate, Briturn and Other, including active room/group filters — now lists ON devices first, then unknown-state devices, then OFF. Intra-class order stays name/id stable, so status polls only move a tile when its ON/OFF class changes.

### Sidebar rooms (MyHome app)
* The sidebar now pairs the type categories with a "Rooms" section derived from the roster's non-Briturn `room` metadata. Selecting a room shows every category mixed together, ON-first like every other list; selecting a category leaves the room view. The Plugs-internal room filter remains and resumes when returning to Plugs.

### Local rooms (MyHome bridge/app)
* Tuya devices can now be assigned a free-text room (for example "Study Room") from the app. The bridge's `setroom` command writes the local roster's `room` field only — separate from Briturn's fixture `group` — so rooms are never pushed to Tuya Cloud and never collide with Briturn grouping. On every cloudsync the bridge also pulls the cloud home's room→device map and overwrites `room` for mapped devices; manual assignments remain the fallback for devices the cloud does not place in a room. The dashboard filters plugs by room and shows a room badge on each tile. Applies to any non-Briturn roster device, and an empty room clears the assignment.

### Cloud fallback (MyHome bridge)
* When a Tuya device's local LAN exchange fails (timeout, or a firmware rejection such as tinytuya error 914), the bridge now transparently retries the request through the Tuya cloud — the same path the official mobile app uses. Status replies keep the local `dps` shape by translating cloud codes through the device's `codes` map (`{"ok": true, "dps": {...}, "via": "cloud"}`), and sets map dps back to cloud codes before sending; devices with no or partial `codes` map still return raw codes / report the unmappable dps. If the cloud is unconfigured or also fails, the original local error is returned unchanged. Applies to every device, not a specific one.

### Monitor (experimental) reliability
* **Monitor now owns reconnection.** Monitored devices are forced to fail fast on send errors (`socketRetryLimit = 0`) so a broken connection can no longer (a) block the single reactor thread inside the device's own retry/connect loop for tens of seconds, stalling every other monitored device, or (b) silently open a replacement socket the selector never watches — which previously caused a device to stop delivering updates with no disconnect ever reported (Linux/epoll) or spin in an error-log loop (Windows/select). See [#713](https://github.com/jasonacox/tinytuya/issues/713).
* Heartbeat and queued-command send failures are now detected (vanished socket) and routed through the disconnect → auto-reconnect path.
* Command dispatch is gated on selector registration state rather than `device.socket`, closing a race where a queued command could be sent on a socket the connector thread was still mid-handshake on.
* The auto-reconnect connector thread uses an interruptible wait for its backoff, so `stop()` returns promptly instead of blocking up to `reconnect_backoff` seconds, and can no longer let a duplicate connector thread start.
* Devices are unregistered from the selector by their stored fd (not the possibly-closed socket), and the command proxy only injects `nowait=True` for methods that accept it. Retry limits are restored when a device is removed or the Monitor is stopped.
* Added the first offline unit tests for `Monitor` (fail-fast retry ownership, disconnect detection, command gating, proxy `nowait` handling).
* **Note:** marshalling `add()`/`remove()` selector mutations onto the reactor thread remains a known follow-up for the [#713](https://github.com/jasonacox/tinytuya/issues/713) refactor.

### Session crypto hardening (see security PR)
* AES-GCM message nonces and the v3.4/v3.5 session-key client nonce now use `os.urandom` instead of a time-derived/constant value, eliminating nonce/IV reuse under a session key. Wire-compatible.
* 6699/GCM frames that fail their authentication tag are rejected instead of being passed on as raw ciphertext.

### Bug fixes (see bug-fix PR)
* Cloud token-refresh retry preserves the query string; Cloud helpers return error dicts instead of raising on failed/empty responses.
* `set_timer()` selects the timer DP numerically; timeout errors report `ERR_TIMEOUT`; `received_wrong_cid_queue` is bounded; truncated frames raise `DecodeError`; `error_json()` handles unknown codes; `BulbDevice` rgb8 hue offset fixed; scanner no longer mutates caller dicts; and more.

## v1.19.0 - Monitor Class, IPv6, and Community Fixes

* **New Feature: `Monitor` class** — Single-thread, multi-device status monitoring using `selectors` (`select`/`poll`/`epoll`). Watch any number of Tuya devices on one OS thread with callback-driven updates (`on_status`, `on_connect`, `on_disconnect`), automatic heartbeats, gateway/cid routing, thread-safe command queue, and optional `auto_reconnect`. No `asyncio`, no per-device threads, no new dependencies. See `examples/monitor_example.py` and `examples/monitor_poll_example.py`. Implements the [proposal by @3735943886](https://github.com/jasonacox/tinytuya/pull/649#issuecomment-4628381086) via [#712](https://github.com/jasonacox/tinytuya/pull/712) by @jasonacox-sam. **Note:** `Monitor` is an experimental class. See [#713](https://github.com/jasonacox/tinytuya/issues/713) for feedback and future refactoring plans.
* **IPv6/NAT64 support**: Device connection addresses now support IPv6 and NAT64 translations. Fixes connection failures on IPv6-only or dual-stack networks via [#718](https://github.com/jasonacox/tinytuya/pull/718) by @Kasoo.
* **Cloud API fix**: `PUT` and `DELETE` requests now use the correct HTTP method instead of being sent as `POST`. Fixes Cloud API calls that silently failed on certain endpoints via [#717](https://github.com/jasonacox/tinytuya/pull/717) by @vladulus.
* **BulbDevice fix**: `set_brightness_percentage()` and `set_colourtemp_percentage()` now call `detect_bulb()` before reading `value_max`, preventing `AttributeError` on newly created `BulbDevice` instances. Adds regression test via [#714](https://github.com/jasonacox/tinytuya/pull/714) by @jasonacox-sam.
* **API server**: Updated `server.py` with improvements via [#715](https://github.com/jasonacox/tinytuya/pull/715) by @mkerni.
* **Contrib: FloorFanDevice**: New device class for Comfort Zone floor standing tower fan (CZTF423S) via [#711](https://github.com/jasonacox/tinytuya/pull/711) by @cmoates.
* **Contrib**: Updated `testcontrib.py` and `Contrib/README.md` to use the preferred import pattern.

## v1.18.1 - IR Learn Frame Fix

* core: Added `MAX_PAYLOAD_LENGTH` constant (default 1440 bytes) in `tinytuya/core/const.py` to replace the hardcoded 1000-byte ceiling in `parse_header()`. Enables local IR learn frame capture from devices with larger payloads such as AC IR blasters. Fixes [#708](https://github.com/jasonacox/tinytuya/issues/708) via [#709](https://github.com/jasonacox/tinytuya/pull/709) by @ostjen.

## v1.18.0 - Format Handling and UX Improvements

* `devices.json` format: All loading paths (library, CLI, scanner, wizard, API server) now support both a flat `[{...}]` list and the `{"devices": [{...}]}` wrapped-dict format via a new centralized `load_devicefile()` helper. Fixes [#532](https://github.com/jasonacox/tinytuya/issues/532) via [#700](https://github.com/jasonacox/tinytuya/pull/700) by @uzlonewolf and @jasonacox.
* API server: Added `isRegistered()` / `deviceError()` helpers to distinguish "Device offline" from "Device ID not found" in error responses.
* Cloud: Preserve device mappings on transient Cloud API failure in `getdevices()` so a temporary outage no longer wipes the local device map by @jasonacox in [#692](https://github.com/jasonacox/tinytuya/pull/692).
* IRRemoteControlDevice: Raise `RuntimeError` on undetected `control_type` in `send_command()` instead of silently failing by @jasonacox-sam in [#698](https://github.com/jasonacox/tinytuya/pull/698).
* Contrib: New examples for `IRRemoteControlDevice` by @uzlonewolf in [#699](https://github.com/jasonacox/tinytuya/pull/699).
* Contrib: Revert deprecated `Contrib/__init__.py` by @uzlonewolf in [#686](https://github.com/jasonacox/tinytuya/pull/686).
* Docs: Clarify `set_version()` example — 3.3 is not the required version by @jasonacox-sam in [#695](https://github.com/jasonacox/tinytuya/pull/695).
* Scanner: Improved messaging for devices with no IP address — now clearly indicates the device may be battery-powered or sleeping and that local control is not supported, instead of the generic "Error: No IP found" by @jasonacox in [#689](https://github.com/jasonacox/tinytuya/pull/689).
* Wizard: When the Tuya Cloud API returns a "permission deny" error (or error code 1010), the wizard now prints a targeted hint suggesting the user check their IoT Core service subscription at https://iot.tuya.com by @jasonacox in [#689](https://github.com/jasonacox/tinytuya/pull/689).
* README: Added troubleshooting notes clarifying battery-powered device limitations and warning against aggressive polling intervals that can cause devices to drop or reset their connection.
* CLI: Refactored device-control functions into a new `cli.py` module to keep `__main__.py` focused on argument parsing and dispatch by @uzlonewolf in [#689](https://github.com/jasonacox/tinytuya/pull/689).
* CLI: New `monitor` command — connects to a device with a persistent socket, prints the initial status, then listens for async updates with a heartbeat every 12 s and a full status refresh every 30 s by @uzlonewolf in [#689](https://github.com/jasonacox/tinytuya/pull/689).
* CLI: New `version` subcommand — `tinytuya version` prints the installed TinyTuya version.
* CLI: New `help` subcommand — `tinytuya help` prints a detailed usage summary with examples for all commands. Running `tinytuya` with no arguments also shows the full help.
* CLI (`on`, `off`, `set`, `get`, `monitor`): `--id` and `--name` are now mutually exclusive and one is **required** (previously both were optional). `--version` omitted now triggers an auto-scan instead of silently defaulting to v3.3 by @uzlonewolf in [#689](https://github.com/jasonacox/tinytuya/pull/689).
* CLI (`on`, `off`, `set`, `get`, `monitor`): Improved handling of device local keys that contain special shell characters (`$`, `#`, `=`, `:`, `!`) - re: [#688](https://github.com/jasonacox/tinytuya/issues/688) by @jasonacox in [#689](https://github.com/jasonacox/tinytuya/pull/689):
  * If `--key` is omitted and the key is not found in `devices.json`, the CLI now **prompts interactively** for the key. Input at a terminal prompt bypasses shell interpretation entirely, so no quoting or escaping is needed.
  * Added **key length validation** — Tuya local keys are always exactly 16 characters. If the resolved key is the wrong length (the most common symptom of a shell-escaping problem), a clear error is printed with platform-specific quoting tips for Linux/Mac and Windows CMD.

## v1.17.6 - RFRemoteControlDevice Bug Fixes

* Contrib: Fix `RFRemoteControlDevice` - three bugs that each independently caused `rfstudy_send` commands to be silently ignored by the device by @kongo09 in https://github.com/jasonacox/tinytuya/pull/684:
  * `rf_decode_button`: fix missing `()` on `base64.b64decode` call — previously always returned `None`.
  * `send_command`: build correct `rfstudy_send` payload (`feq` as int instead of `study_feq` as string, add `mode`/`rate` fields, inject `ver` into each key dict); study/exit commands are unaffected.
  * `rf_send_button`: do not forward `study_feq` into `feq`; `feq=0` tells the device to use the frequency embedded in the code itself.
* Adds regression tests for all three fixes.

## v1.17.5 - CLI Device Control

* Extended the command line interface with new device control and listing commands.
  * `list` – List all devices from `devices.json` as a formatted table (default) or JSON (`--json`).
  * `on` / `off` – Turn a device switch on or off, with optional `--dps N` to target a specific switch index (default: 1).
  * `set` – Write a value to a DPS index (`--dps N --value VALUE`).
  * `get` – Read device status; omit `--dps` for full status JSON or supply `--dps N` to retrieve a single plain scalar value.
* All control commands (`on`, `off`, `set`, `get`) accept `--id ID` or `--name NAME` to identify the target device. When `--name` is used, the device ID is resolved via a case-insensitive lookup in `devices.json`.
* Missing credentials (`--key`, `--ip`, `--version`) are automatically filled in from the matching `devices.json` entry.
* Updated `API.md` and `README.md` to document all new commands and flags.

* Contrib: Add `SoriaInverterDevice`, a new community-contributed module to support SORIA solar micro-inverters by @Markourai in https://github.com/jasonacox/tinytuya/pull/680

* CoverDevice: Major rewrite to support 8 different device command types with automatic detection (credit for discovery: @make-all):
  * Type 1: `["open", "close", "stop", "continue"]` - Most curtains, blinds, roller shades (DEFAULT)
  * Type 2: `[true, false]` - Simple relays, garage doors, locks
  * Type 3: `["0", "1", "2"]` - String-numeric position/state
  * Type 4: `["00", "01", "02", "03"]` - Zero-prefixed numeric position/state
  * Type 5: `["fopen", "fclose"]` - Directional binary (no stop)
  * Type 6: `["on", "off", "stop"]` - Switch-lexicon
  * Type 7: `["up", "down", "stop"]` - Vertical-motion (lifts, hoists)
  * Type 8: `["ZZ", "FZ", "STOP"]` - Vendor-specific (Abalon-style, older standard)
* Added `continue_cover()` method for device types that support it (Types 1 and 4)
* Added `set_cover_type(type_id)` method to manually override auto-detection
* Added `DEFAULT_COVER_TYPE` constant set to Type 1 (most comprehensive)
* Device type is automatically detected on first command using priority ordering based on real-world frequency:
  * Priority: Type 1 (most common) → Type 8 (second most common, older standard) → Type 3 → others
  * Common DPS IDs: 1 (most common), 101 (second most common), 4 (dual-curtain second curtain)
* Defaults to Type 1 if detection fails for best compatibility

## v1.17.4 - Cloud Config

- Cloud: Add `configFile` option to the Cloud constructor, allowing users to specify the config file location (default remains 'tinytuya.json') by @blackw1ng in https://github.com/jasonacox/tinytuya/pull/640

## v1.17.3 - Colorama Optional

* This update makes the colorama dependency optional for the tinytuya library, allowing it to function without colorama while gracefully disabling color output. This will help with memory lor dependency limited platforms. Update by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/637. 

## v1.17.2 - BulbDevice Fix

* Add Singapore datacenter, update BulbDevice for non-bulb devices again by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/625

## v1.17.1 - Fix BulbDevice

* Fix BulbDevice for non-bulb devices. This will allow BulbDevice to be used even for non-bulb devices, e.g. turn_on() & turn_off(), by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/620.

## v1.17.0 - BulbDevice Rewrite

* Rewrite BulbDevice and rework set_multiple_values() @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/617
* Tool updates: pcap parse fix, new broadcast relay by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/612
* Fix initialization bug with python2 (embedded devices) by @Ircama in https://github.com/jasonacox/tinytuya/pull/615

BulbDevice Example Usage

```python
import time
import random
import tinytuya

d = tinytuya.BulbDevice(DEVICEID, address=DEVICEIP, local_key=DEVICEKEY, version=DEVICEVERS, persist=True)

# BASIC FUNCTIONS
print('Basic Tests')
d.set_colour(255,127,63)           # Set to orange
d.set_white_percentage(100.0, 0.0) # 100% brightness, 0% colour temperature
d.set_brightness_percentage(100)   # 100% brightness

# MUSIC MODE
print("Music Mode")
d.set_mode('music')
d.set_socketPersistent( True )
# Devices respond with a command ACK, but do not send DP updates.
# Setting the 2 options below causes it to wait for a response but
#   return immediately after an ACK.
d.set_sendWait( None )
d.set_retry( False )
for x in range(100):
    red = random.randint(0,255)
    green = random.randint(0,255)
    blue = random.randint(0,255)
    if (x % 6 == 0):
        # extend every 6 beat
        d.set_music_colour( d.MUSIC_TRANSITION_FADE, red, green, blue )
        time.sleep(2)
    else:
        # Jump!
        d.set_music_colour( d.MUSIC_TRANSITION_JUMP, red, green, blue )
        time.sleep(0.1) # the bulbs seem to get upset if updates are faster than 0.1s (100ms)

# SCENE MODE
if d.bulb_has_capability(d.BULB_FEATURE_SCENE_DATA):
    d.set_mode('scene')
    print('String based scenes compatible smartbulb detected.')
    # Example: Color rotation 
    print('Switch to Scene 7 - Color Rotation')
    d.set_scene( 7, '464602000003e803e800000000464602007803e803e80000000046460200f003e803e800000000464602003d03e803e80000000046460200ae03e803e800000000464602011303e803e800000000')
```

## v1.16.3 - Cloud Error Handling

* Add error handling in Cloud getdevices() function for edge case where old devices.json has corrupt or malformed device entries.
* Server p14 update: Add main loop logic to try to recover when exception occurs.

## v1.16.2 - Invalid JSON Handling

* Handle invalid binary data in the JSON from the device better by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/607 re: #606

## v1.16.1 - Scanner Error Handling

* Adds error handling for cases when the scanner broadcasts fails by @x011 in https://github.com/jasonacox/tinytuya/pull/585 and @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/587

## v1.16.0 - Code Refactoring

* This update refactors core.py by splitting it up into smaller, more logical files. It puts it in a `core` directory, so existing code that imports from `tinytuya.core` should be unaffected.
* Add Contrib support for Electric Blankets such as Goldair GPFAEB-Q by @leodenham in https://github.com/jasonacox/tinytuya/pull/528
* Add IoT core service renewal info to the setup wizard in the README by @lorumic in https://github.com/jasonacox/tinytuya/pull/558
* Contributing with a new device ColorfulX7Device by @CheAhMeD in https://github.com/jasonacox/tinytuya/pull/568
* Add WiFi Dual Meter device by @ggardet in https://github.com/jasonacox/tinytuya/pull/569
* Refactoring: split up core.py by @tringenbach in https://github.com/jasonacox/tinytuya/pull/575
* fix: update tests.py to pass, add to github workflow by @tringenbach in https://github.com/jasonacox/tinytuya/pull/576

## v1.15.1 - Scanner Fixes

* Fix scanner broadcast attempting to bind to the wrong IP address, introduced in v1.15.0

## v1.15.0 - Scanner Fixes

* Fix force-scanning bug in scanner introduced in last release and add broadcast request feature to help discover Tuya version 3.5 devices by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/511.
* Server p12 updates:
    * Added "Force Scan" button to cause server to run a network scan for devices not broadcasting.
    * Minor updates to UI for a cleaner title and footer to accommodate button.
    * Added logic to allow settings via environmental variables.
    * Add broadcast request to local network for version 3.5 devices. 
    * Fix bug with cloud sync refresh that was losing device mappings.
    * Added "Cloud Sync" button to poll cloud for updated device data.

## v1.14.0 - Command Line Updates

* PyPI 1.14.0 rewrite of main to use argparse and add additional options by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/503
* Add support for `pipx install tinytuya` as raised by @felipecrs in https://github.com/jasonacox/tinytuya/issues/500 allowing for easier CLI use.
* Note possible breaking change: Running `tinytuya` by itself will now produce a "Usage" page instead of running a scan.  Use `tinytuya scan` or `python -m tinytuya scan`.
* Updated docs to explain timeout as raised by @GamerPeggun in https://github.com/jasonacox/tinytuya/issues/501

## v1.13.2 - Contrib Updates

* Add example for XmCosy+ RGBW patio string lights by @bikerglen in https://github.com/jasonacox/tinytuya/pull/445
* Fix case when the number of colors in the colors list is not exactly six by @bikerglen in https://github.com/jasonacox/tinytuya/pull/446
* Adding support for Presence Detector Device by @mrioan in https://github.com/jasonacox/tinytuya/pull/451
* Makes some tweaks to the recently-added Contrib/PresenceDetectorDevice by @mrioan and Deprecates `Contrib/__init__.py` by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/466
* Add a note about QR code scanning with Dark Reader to the README [#463](https://github.com/jasonacox/tinytuya/issues/463) by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/466
* Add option to specify port in XenonDevice class by @unit-404 in https://github.com/jasonacox/tinytuya/pull/468

## v1.13.1 - Cryptography Version

* PyPI 1.13.1
* Require pyca/cryptography>=3.1 or fallback to PyCryptodome
* Add `tools/fake-v35-device.py` script to tools
* Allow pyca/cryptography to GCM decrypt without the tag (makes it match PyCryptodome) by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/424

## v1.13.0 - Crypto Library Update

* PyPI 1.13.0
* Updates AESCipher() to make it a bit easier to add additional crypto libraries. It also adds pyca/cryptography as the default. By @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/423
* Fixes issue with tinytuya.find_device() for v3.1 devices and the infinite loop in Contrib/IRRemoteControlDevice.py (Closes #403).
* Officially removes Python 2.7 support.

## v1.12.11 - Bug Fix for _get_socket()

* PyPI 1.12.11
* Fix local variable collision in `_get_socket()` exception handling for device offline conditions.

## v1.12.10 - Various Updates

* PyPI 1.12.10
* Various updates inspired by recent issues by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/397 - Updates to scanner, added error code and helpful troubleshooting messages, make connection/key errors more descriptive, added socketRetryLimit (`connection_retry_limit`) and socketRetryDelay (`connection_retry_limit`) to Device constructor args.
* [[MQTT Gateway for Server](https://github.com/jasonacox/tinytuya/blob/master/server/mqtt/mqtt_gateway.py)] Fixed endless loop causing 100% cpu usage by @michaelmittermair in https://github.com/jasonacox/tinytuya/pull/390


## v1.12.9 - Import Issue with urllib3

* PyPI 1.12.9
* Add graceful handling of issue where urllib3 v2.0 causes `ImportError: urllib3 v2.0 only supports OpenSSL 1.1.1+` error. See https://github.com/jasonacox/tinytuya/issues/377 & https://github.com/jasonacox/tinytuya/pull/379.
* Fix bug in Cloud getdevices() that can error with older `devices.json` versions as raised in https://github.com/jasonacox/tinytuya/issues/381 & https://github.com/jasonacox/tinytuya/pull/382
* [[Server](https://github.com/jasonacox/tinytuya/tree/master/server)] Mapping for DP IDs by @mschlenstedt in https://github.com/jasonacox/tinytuya/pull/353 and https://github.com/jasonacox/tinytuya/pull/363
* [[MQTT Gateway for Server](https://github.com/jasonacox/tinytuya/blob/master/server/mqtt/mqtt_gateway.py)] by @mschlenstedt in https://github.com/jasonacox/tinytuya/pull/364, https://github.com/jasonacox/tinytuya/pull/367 and https://github.com/jasonacox/tinytuya/pull/366
* Add Contrib support for Inverter Heat Pump such as Fairland IPHR55 by @valentindusollier in https://github.com/jasonacox/tinytuya/pull/368

## v1.12.8 - Device DP Mapping

* PyPI 1.12.8
* [[Server](https://github.com/jasonacox/tinytuya/tree/master/server)] - Use {DeviceName} instead of {DeviceID} alternatively for API commands by @mschlenstedt in https://github.com/jasonacox/tinytuya/pull/352
* Wizard - New Cloud functions to download DP Name mappings by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/356

Example device from UPDATED `devices.json` showing new *"mapping"* data:

```json
    {
        "name": "Smart Plug",
        "id": "01234567890abcdef012",
        "key": "abcdef0123456789",
        "mac": "aa:bb:cc:dd:33:11",
        "uuid": "01234567890abcdef012",
        "category": "cz",
        "product_name": "WP1-Smart Socket",
        "product_id": "iXfg9AQVUPhlfyGw",
        "biz_type": 18,
        "model": "WP1/10A/\u5e26\u8ba1\u91cf/gosund",
        "sub": false,
        "icon": "https://images.tuyaus.com/smart/icon/1472009231_0.png",
        "mapping": {
            "1": {
                "code": "switch",
                "type": "Boolean",
                "values": {}
            },
            "4": {
                "code": "cur_current",
                "type": "Integer",
                "values": {
                    "unit": "mA",
                    "min": 0,
                    "max": 30000,
                    "scale": 0,
                    "step": 1
                }
            },
            "5": {
                "code": "cur_power",
                "type": "Integer",
                "values": {
                    "unit": "W",
                    "min": 0,
                    "max": 50000,
                    "scale": 1,
                    "step": 1
                }
            },
            "6": {
                "code": "cur_voltage",
                "type": "Integer",
                "values": {
                    "unit": "V",
                    "min": 0,
                    "max": 5000,
                    "scale": 1,
                    "step": 1
                }
            },
            "2": {
                "code": "countdown_1",
                "type": "Integer",
                "values": {
                    "unit": "s",
                    "min": 0,
                    "max": 86400,
                    "scale": 0,
                    "step": 1
                }
            }
        },
        "ip": "10.20.30.40",
        "version": "3.1"
    }
```

## v1.12.7 - Status Bug Fix

* PyPI 1.12.7
* Fix bug in `detect_available_dps()` to resolve issue where `status()` call for smartbulbs would randomly cause devices to turn off by @xgustavoh in https://github.com/jasonacox/tinytuya/pull/345

## v1.12.6 - Minor Fixes

* PyPI 1.12.6
* Cloud - Bug Fix KeyError: 'has_more' by @Liborsaf in https://github.com/jasonacox/tinytuya/pull/342
* Add Contrib support for IR+RF devices such as the S11 by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/343

## v1.12.5 - Scanner Update

* PyPI 1.12.5
* Remove requirement for PyCryptodome in scanner (allows pyaes for devices < 3.5) by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/332
* Added AES library details to debug output.
* README update - Add link to Moonraker support project by @teejo75 in https://github.com/jasonacox/tinytuya/pull/335
* Misc minor updates by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/336: Normalize ability/ablilty in scanner https://github.com/jasonacox/tinytuya/issues/333 - Fix examples/getstatus.py - Cloud device list and Content-Type update https://github.com/jasonacox/tinytuya/issues/324 - Rework examples/async_send_receive.py

## v1.12.4 - Wizard Scan for ID

* PyPI 1.12.4
* Adds option allowing wizard to scan for a Device ID by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/331 - Related to Tuya IoT permission denied issue https://github.com/jasonacox/tinytuya/issues/330 and https://github.com/jasonacox/tinytuya/issues/323

## v1.12.3 - Fix Cloud Device List

* PyPI 1.12.3
* Fix fan_run_time typo in Contrib/ThermostatDevice by @elockman in https://github.com/jasonacox/tinytuya/pull/326
* Cloud device list and Content-Type update by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/324 Bug Fix for https://github.com/jasonacox/tinytuya/issues/323

## v1.12.2 - Gateway/Sub-device Update

* PyPI 1.12.2
* Gateway/sub-device updates, payload_dict reworked, and `subdev_query()` added by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/308
* Add [tools/pcap_parse.py](https://github.com/jasonacox/tinytuya/tree/master/tools) by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/311
* [[Server](https://github.com/jasonacox/tinytuya/tree/master/server)] Formatted data into tables and added version information.

## v1.12.1 - Cloud & Wizard Updates

* PyPI 1.12.1
* [[tinytuya.Cloud](https://github.com/jasonacox/tinytuya#tuya-cloud-access)] Added cloud `sendcommand()` parameter for URI by @Syrooo in https://github.com/jasonacox/tinytuya/pull/303
* Wizard and [tinytuya.Cloud](https://github.com/jasonacox/tinytuya#tuya-cloud-access) - Fetch the device list a 2nd time to make sure we have the local key by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/306 - Updated internal `_get_all_devices()` and  `_update_device_list()`

## v1.12.0 - Zigbee Gateway Updates

* PyPI 1.12.0
* Improve detect_available_dps() function by @nyok92 in https://github.com/jasonacox/tinytuya/pull/294
* Tighten up parent device detection in the Wizard by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/296
* Updates for Zigbee Gateway sub-device usage by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/298

## v1.11.0 - Cloud Device Listing

* PyPI 1.11.0
* Simplification and cleanup of math functions in core and IRRemoteControlDevice by @gstein in https://github.com/jasonacox/tinytuya/pull/291
* Rework Cloud device list fetching by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/289 includes new `tuya-raw.json` (backward compatible).

Additional data in tuya-raw.json:

```json
    "file": {
        "name": "tuya-raw.json",
        "description": "Full raw list of Tuya devices.",
        "account": "xxxxxxxxxxxxxxxxxxxx",
        "date": "2023-03-04T19:50:08.879865",
        "tinytuya": "1.11.0"
    }
```

## v1.10.3 - Cloud Updates

* PyPI 1.10.3
* Fix params leak in getdevicelog() as discovered by @klightspeed and @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/219
* Log message formatting by @johnno1962 in https://github.com/jasonacox/tinytuya/pull/285
* Add Cloud IR example, updated docs, and allow an optional initial token to Cloud by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/288


## v1.10.2 - Bug Fix for ThermostatDevice and Misc. Cleanup

* PyPI 1.10.2
* Fix Contrib.ThermostatDevice.SetSetpoint() by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/273
* Added command line -debug flag and code cleanup based on pylint by @jasonacox in https://github.com/jasonacox/tinytuya/pull/276

## v1.10.1 - Bug Fix for BulbDevice and Zigbee Devices

* PyPI 1.10.1
* Fix _process_message() missing parameters discovered via issue https://github.com/jasonacox/tinytuya/issues/266 by @jasonacox in https://github.com/jasonacox/tinytuya/pull/267
* Removed bulb attribute conditional blocking in BulbDevice set_colour(), set_hsv() and set_colourtemp() as some devices do not correctly report capabilities. Conditional provides debug warning message instead by @jasonacox in https://github.com/jasonacox/tinytuya/issues/265

## v1.10.0 - Tuya Protocol v3.5 Device Support / Scanner Rewrite

* PyPI 1.10.0
* Tuya Protocol v3.5 Support by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/256 https://github.com/jasonacox/tinytuya/pull/257 & https://github.com/jasonacox/tinytuya/pull/259
* [[tinytuya.Cloud](https://github.com/jasonacox/tinytuya#tuya-cloud-access)] Updated getdevicelog() to handle fetching more when "has_next" is True by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/236
* [[Server](https://github.com/jasonacox/tinytuya/tree/master/server)] Added delayed-off & help function to server by @cowboy3d in https://github.com/jasonacox/tinytuya/pull/242 & https://github.com/jasonacox/tinytuya/pull/243
* [[Server](https://github.com/jasonacox/tinytuya/tree/master/server)] Added ability to modify device dps using web browser by @cowboy3d in https://github.com/jasonacox/tinytuya/pull/244
* Added nowait parameter to status() and split message parsing into separate function by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/253
* [[Scanner](https://github.com/jasonacox/tinytuya#network-scanner)] Complete rewrite of the scanner for speed improvements and allowing force-scanning of IP ranges by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/252 https://github.com/jasonacox/tinytuya/pull/254 https://github.com/jasonacox/tinytuya/pull/261 & https://github.com/jasonacox/tinytuya/pull/262

```
TinyTuya [1.10.0]

Usage:

    python -m tinytuya <command> [<max_time>] [-nocolor] [-force [192.168.0.0/24 192.168.1.0/24 ...]] [-h]

      wizard         Launch Setup Wizard to get Tuya Local KEYs.
      scan           Scan local network for Tuya devices.
      devices        Scan all devices listed in devices.json file.
      snapshot       Scan devices listed in snapshot.json file.
      json           Scan devices listed in snapshot.json file [JSON].
      <max_time>     Maximum time to find Tuya devices [Default=18]
      -nocolor       Disable color text output.
      -force         Force network scan for device IP addresses.  Auto-detects network range if none provided.
      -no-broadcasts Ignore broadcast packets when force scanning.
      -h             Show usage.
```

## v1.9.1 - Minor Bug Fix for Cloud

* PyPI 1.9.1
* Fix logging for Cloud `_gettoken()` to prevent extraneous output. #229

## v1.9.0 - Zigbee Gateway Support

* PyPI 1.9.0
* Add support for subdevices connected to gateway by @LesTR in https://github.com/jasonacox/tinytuya/pull/222
* Rework Zigbee Gateway handling to support multiple devices with persistent connections by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/226
* Add support for newer IR devices, and several IR format converters by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/228
* Rework Cloud log start/end times, and update documentation by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/229

```python
import tinytuya

# Zigbee Gateway support uses a parent/child model where a parent gateway device is
#  connected and then one or more children are added.

# Configure the parent device
gw = tinytuya.Device( 'eb...4', address=None, local_key='aabbccddeeffgghh', persist=True, version=3.3 )

print( 'GW IP found:', gw.address )

# Configure one or more children.  Every dev_id must be unique!
zigbee1 = tinytuya.OutletDevice( 'eb14...w', cid='0011223344556601', parent=gw )
zigbee2 = tinytuya.OutletDevice( 'eb04...l', cid='0011223344556689', parent=gw )

print(zigbee1.status())
print(zigbee2.status())
```

## v1.8.0 - Expanded Cloud Functions

* PyPI 1.8.0
* Add AtorchTemperatureController by @Poil in https://github.com/jasonacox/tinytuya/pull/213
* Add new Cloud functions to fetch device logs from TuyaCloud (`getdevicelog(id)`), make generic cloud request with custom URL and params (`cloudrequest(url, ...)`) and fetch connection status (`getconnectstatus(id)`) by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/219
* Update README for new Cloud functions, and tighter deviceid error checking by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/220

```python
import tinytuya
import json

c = tinytuya.Cloud()
r = c.getdevicelog( '00112233445566778899' )
print( json.dumps(r, indent=2) )
```

## v1.7.2 - Fix Contrib Devices Bug

* PyPI 1.7.2
* Restore reference to 'self' in __init__() functions by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/207
* Misc updates to find_device(), wizard, and repr(device) by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/196
* Added socketRetryDelay as parameter instead of fixed value = 5. by @erathaowl in https://github.com/jasonacox/tinytuya/pull/199


## v1.7.1 - Auto-IP Detection Enhancement

* PyPI 1.7.1
* Add Climate device module and simple example for portable air conditioners by @fr3dz10 in https://github.com/jasonacox/tinytuya/pull/189 and https://github.com/jasonacox/tinytuya/pull/192
* Constructor and documentation updates by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/188
* Get local key from devices.json if not provided by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/187
* Rework device finding for auto-IP detection, and unpack_message() retcode fix by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/186
* Standardize indentation for code snippets in the README by @TheOnlyWayUp in https://github.com/jasonacox/tinytuya/pull/184

```python
d = tinytuya.OutletDevice( '0123456789abcdef0123' )
```

## v1.7.0 - Tuya Protocol v3.4 Device Support

* PyPI 1.7.0
* Add support for v3.4 protocol Tuya devices by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/179
* API change with `_send_receive()` - now takes care of the packing and encrypting so it can re-encode whenever the socket is closed and reopened, and _get_socket() now takes care of negotiating the session key (v3.4)
* Optimize detect_available_dps() by @pawel-szopinski in https://github.com/jasonacox/tinytuya/pull/176
* Update ThermostatDevice by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/174
* Add Pronto/NEC/Samsung IR code conversion functions to IRRemoteControlDevice by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/173
* Added DoorbellDevice by @JonesMeUp in https://github.com/jasonacox/tinytuya/issues/162 
* Added ability to set version on constructor for more intuitive use:

```python
d = tinytuya.OutletDevice(
    dev_id='xxxxxxxxxxxxxxxxxxxxxxxx',
    address='x.x.x.x',
    local_key='xxxxxxxxxxxxxxxx',
    version=3.4)

print(d.status())
```

## v1.6.6 - Updated Payload Dictionary and Command List

* PyPI 1.6.6
* Added support for v3.2 protocol Tuya devices
* Added SocketDevice by @Felix-Pi in https://github.com/jasonacox/tinytuya/pull/167
* Skip DPS detection for 3.2 protocol devices if it has already been set by @pawel-szopinski in https://github.com/jasonacox/tinytuya/pull/169

```python
# Example usage of community contributed device modules
from tinytuya.Contrib import SocketDevice

socket = SocketDevice('abcdefghijklmnop123456', '172.28.321.475', '1234567890123abc', version=3.3)

print(socket.get_energy_consumption())
print(socket.get_state())
```

## v1.6.5 - Updated Payload Dictionary and Command List

* PyPI 1.6.5
* Reworked payload_dict and realigned the command list to match [Tuya's API](https://github.com/tuya/tuya-iotos-embeded-sdk-wifi-ble-bk7231n/blob/master/sdk/include/lan_protocol.h) by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/166
* Changed socket.send() to socket.sendall() in _send_receive() by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/166
* Created TuyaSmartPlug-example.py by @fajarmnrozaki in https://github.com/jasonacox/tinytuya/pull/163 and https://github.com/jasonacox/tinytuya/pull/165

## v1.6.4 - IRRemoteControlDevice and Read Improvements

* PyPI 1.6.4
* Separates read retries from send retries by @uzlonewolf #158
* IRRemoteControlDevice - New community contributed device module for IR Remote Control devices by @ClusterM in https://github.com/jasonacox/tinytuya/pull/160 - See example: [examples/IRRemoteControlDevice-example.py](https://github.com/jasonacox/tinytuya/blob/master/examples/Contrib/IRRemoteControlDevice-example.py)

```python
# Example usage of community contributed device modules
from tinytuya import Contrib

ir = Contrib.IRRemoteControlDevice( 'abcdefghijklmnop123456', '172.28.321.475', '1234567890123abc' )
```

## v1.6.2 - Cloud, TuyaMessage & ThermostatDevice Improvements

* PyPI 1.6.2
* Add getconnectstatus() function to Cloud class by @Paxy in https://github.com/jasonacox/tinytuya/pull/151
* Improve TuyaMessage Header processing for mulit-payload messages by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/153
* More verbose debug logging on decode error by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/155
* Add schedule editing to [Contrib/ThermostatDevice](https://github.com/jasonacox/tinytuya/blob/master/tinytuya/Contrib/ThermostatDevice.py) and various fixes by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/157

## v1.6.1 - ThermostatDevice - User Contributed Device Module

* PyPI 1.6.1
* Cloud - Fix bug in `getdevices()` to import device mac addresses (same as wizard).
* Break the Outlet/Cover/Bulb/Cloud modules out into separate files by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/142
* Fix logging calls in XenonDevice.detect_available_dps by @pkasprzyk in https://github.com/jasonacox/tinytuya/pull/144
* [TinyTuya API Server](https://github.com/jasonacox/tinytuya/tree/master/server#tinytuya-api-server) - Add Cloud API syncing with auto-retry by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/147
* [TinyTuya API Server](https://github.com/jasonacox/tinytuya/tree/master/server#tinytuya-api-server) - List registered but offline devices via `/offline` and web UI.
* ThermostatDevice - First community contributed device module ThermostatDevice by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/146 - See example: [examples/ThermostatDevice-example.py](https://github.com/jasonacox/tinytuya/blob/master/examples/Contrib/ThermostatDevice-example.py)

```python
# Example usage of community contributed device modules
from tinytuya import Contrib

thermo = Contrib.ThermostatDevice( 'abcdefghijklmnop123456', '172.28.321.475', '1234567890123abc' )
```


## v1.6.0 - Colorama for Terminal Color

* PyPI 1.6.0
* Add [colorama](https://github.com/tartley/colorama) terminal color capability for all platforms including MS Windows and stdout redirects
* Fix to allow setting socket options to existing open sockets by @uzlonewolf in https://github.com/jasonacox/tinytuya/pull/140
* BETA: Started standalone TinyTuya API Server ([see here](https://github.com/jasonacox/tinytuya/tree/master/server#tinytuya-api-server)). No change to core library.

## v1.5.0 - Add 'nowait' Option to Commands

* PyPI 1.5.0
* Added an optional 'nowait' boolean setting (True/False) to functions to allow sending commands without waiting for a device response. (Issue #74)
* Clean up code to address pylint warnings. (PR #135)

```python
# Example use of nowait option
d.turn_on(nowait=True)
d.set_colour(r, g, b, nowait=True)
d.set_value(201, '9AEmAvQBJgL0ASYCQAYmAkAGJgJABiY', nowait=True)  # send IR command
d.set_value(25, '010e0d0000000000000003e803e8', nowait=True)      # set scene
```

## v1.4.0 - Updated Scanner Functions

* PyPI 1.4.0 - Minor Update to APIs (additional arguments and elements)
* Debug - Updated debug output for payloads to formatted hexadecimal (pull request #98)
* Scan - Terminal color fix for 3.1 devices.
* Error Handling added for `set_timer()` function (Issue #87)
* Add wizard capability to pull mac addresses from TuyaPlatform in devices.json (Issue #117)
* Add wizard `-force` option to perform network scan for device IP addresses (Issue #117)
* Separated scan functions into `scanner.py` file.
* NEW: Added command line functions for scanning:
    * `devices` - Display and poll all registered devices for status (using devices.json). This will force a network scan for IP address changes and will create snapshot.json.
    * `snapshot` - Display and poll all devices as listed snapshot.json. This assume IP address are the same as the last snapshot.
    * `json` - Same as snapshot but respond with a JSON payload.

```bash
# Run wizard using brute force scan for IP addresses
python -m tinytuya wizard -force

# New Interactive Command Line Options
python -m tinytuya devices
python -m tinytuya snapshot

# Non-Interactive poll with JSON response
python -m tinytuya json

```

## v1.3.1 - TuyaCloud API Support

* PyPi Version 1.3.1
* Added TuyaCloud token expiration detection and renewal logic (Issue #94)

## v1.3.0 - TuyaCloud API Support

* PyPi Version 1.3.0
* Code format cleanup and readability improvements (pull request #91)
* Upgrade - Add TuyaCloud API support and functions (#87 #95)

```python
import tinytuya

c = tinytuya.Cloud(
        apiRegion="us", 
        apiKey="xxxxxxxxxxxxxxxxxxxx", 
        apiSecret="xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx", 
        apiDeviceID="xxxxxxxxxxxxxxxxxxID")

# Display list of devices
devices = c.getdevices()
print("Device List: %r" % devices)

# Select a Device ID to Test
id = "xxxxxxxxxxxxxxxxxxID"

# Display DPS IDs of Device
result = c.getdps(id)
print("DPS IDs of device:\n", result)

# Display Status of Device
result = c.getstatus(id)
print("Status of device:\n", result)

# Send Command - This example assumes a basic switch
commands = {
	'commands': [{
		'code': 'switch_1',
		'value': True
	}, {
		'code': 'countdown_1',
		'value': 0
	}]
}
print("Sending command...")
result = c.sendcommand(id,commands)
print("Results\n:", result)
```

## v1.2.11 - Updated Scan and Wizard Retry Logic

* PyPi Version 1.2.11
* Added retries logic to `wizard` and `scan` to honor value set by command line or default to a value based on the number of devices (if known):

```bash
# Explicit value set via command line
python3 -m tinytuya wizard 50   # Set retry to 50 
python3 -m tinytuya scan 50     

# Use automatic computed value
python3 -m tinytuya wizard      # Compute a default
python3 -m tinytuya scan        

# Example output
TinyTuya (Tuya device scanner) [1.2.11]

[Loaded devices.json - 32 devices]

Scanning on UDP ports 6666 and 6667 for devices (47 retries)...
```

## v1.2.10 - Wizard Update for New Tuya Regions 

* PyPi Version 1.2.10
* Added ability to disable device auto-detect (default vs device22) via `d.disabledetect=True`.
* Wizard: Added new data center regions for Tuya Cloud: (Issues #66 #75)

Code | Region | Endpoint
-- | -- | --
cn | China Data Center | https://openapi.tuyacn.com
us | Western America Data Center | https://openapi.tuyaus.com
us-e | Eastern America Data Center | https://openapi-ueaz.tuyaus.com
eu | Central Europe Data Center | https://openapi.tuyaeu.com
eu-w | Western Europe Data Center | https://openapi-weaz.tuyaeu.com
in | India Data Center | https://openapi.tuyain.com

## v1.2.9 - Edge Case Device Support

* PyPi Version 1.2.9
* Added Error Handling in class Device(XenonDevice) for conditions where response is None (Issue #68)
* Added edge-case handler in `_decode_payload()` to decode non-string type decrypted payload (Issue #67)

## v1.2.8 - BulbDevice

* PyPi Version 1.2.8
* Added additional error checking for BulbDevice type selection
* Added TinyTuya version logging for debug mode
* Fix bug in scan when color=False (Issue #63)

## v1.2.7 - New Tuya Cloud IoT Setup Wizard

* PyPi Version 1.2.7
* Updated setup `wizard` to support new Tuya Cloud signing method (Issue #57)
* Added Bulb type C and manual setting function `set_bulb_type(type)` (PR #54)
* Wizard creates `tuya-raw.json` to record raw response from Tuya IoT Platform
* Fixed device22 bug on retry - Now returns ERR_DEVTYPE error, status() includes auto-retry (#56)

## v1.2.6 - Improved Error Handling

* PyPi Version 1.2.6
* Added `wizard` handling to capture and display Tuya API server error responses (PR #45)
* Added better error handling for BulbDevice `state()` function to not crash when dps values are missing in response (PR #46)
* Added async examples using `send()` and `receive()`
* Updated scan output to include device Local Key if known (PR #49 #50)
* Fixed print typo in examples/devices.py (PR #51)

## v1.2.5 - Send and Receive Functions

* PyPi Version 1.2.5
* Added raw mode `send()` and `receive()` function to allow direct control of payload transfers. Useful to monitor constant state changes via threads or continuous loops.  This example opens a Tuya device and watches for state changes (e.g. switch going on and off):

```python
import tinytuya

d = tinytuya.OutletDevice('DEVICEID', 'DEVICEIP', 'DEVICEKEY')
d.set_version(3.3)
d.set_socketPersistent(True)

print(" > Send Initial Query for Status < ")
payload = d.generate_payload(tinytuya.DP_QUERY)
d.send(payload)

while(True):
    # See if any data is available
    data = d.receive()
    print('Received Payload: %r' % data)

    # Send a keyalive heartbeat ping
    print(" > Send Heartbeat Ping < ")
    payload = d.generate_payload(tinytuya.HEART_BEAT)
    d.send(payload)
```

## v1.2.4 - DPS Detection and Bug Fixes

* PyPi Version 1.2.4
* Added detect_available_dps() function
* Fixed bug in json_error() function
* Updated instruction for using Tuya iot.tuya.com to run Wizard
* Added option to disable deviceScan() automatic device polling
* Added better error handling processing Tuya messages (responses) Issue #39
* Fixed display bug in Wizard device polling to show correct On/Off state

## v1.2.3 - Dimmer and Brightness Functions

* PyPi Version 1.2.3
* Added `set_dimmer()` to OutletDevice class.
* Added `set_hsv()` to BulbDevice class.
* Updated `set_brightness()` in BulbDevice to handle *white* and *colour* modes. Issue #30
* BulbDevice determines features of device and presents boolean variables `has_colour`, `has_brightness` and `has_colourtemp` to ignore requests that do not exist (returns error).

## v1.2.2 - Bug Fix for Bulb Functions

* PyPi Version 1.2.2
* Fix bug in set_white_percentage(): added missing self. PR #32
* Fixed set_white_percentage: colour temp was incorrectly computed for B type Bulbs. PR #33
* Moved setup **Wizard** out of module init to standalone import to save import load.

Command line mode is still the same:
```python
python3 -m tinytuya wizard
```

Import now requires additional import to run Wizard programmatically:
```python
import tinytuya
import tinytuya.wizard

tinytuya.wizard.wizard()

```

## v1.2.1 - Bug Fix for Command 0x12 UpdateDPS

* PyPi Version 1.2.1
* Fixed header for 0x12 Update DPS Command (see issue #8)

## v1.2.0 - Error Handling and Bug Fixes

* PyPi Version 1.2.0
* Now decrypting all TuyaMessage responses (not just status)
* Fixed `set_colour(r, g, b)` to work with python2
* Fixed `set_debug()` to toggle on debug logging (with color)
* Added handler for `device22` to automatically detect and `set_dpsUsed()` with available DPS values. 
* Added `set_socketTimeout(s)` for adjustable connection timeout setting (defaults to 5s)
* Added `set_sendWait(s)` for adjustable wait time after sending device commands
* Improved and added additional error handling and retry logic
* Instead of Exceptions, tinytuya responds with Error response codes (potential breaking change):

Example

```python
import tinytuya

tinytuya.set_debug(toggle=False, color=True)

d = tinytuya.OutletDevice('<ID>','<IP>','<KEY>')
d.set_version(3.3)
d.status()
```
```
{u'Payload': None, u'Err': u'905', u'Error': u'Network Error: Device Unreachable'}
```


## v1.1.4 - Update DPS (Command 18)

* PyPi Version 1.1.4
* Added `updatedps()` command 18 function to request device to update DPS values (Issue #8)
* Added `set_debug()` function to activate debug logging 
```python
import tinytuya
import time

tinytuya.set_debug(True)

d = tinytuya.OutletDevice('DEVICEID', 'IP', 'LOCALKEY')
d.set_version(3.3)

print(" > Fetch Status < ")
data = d.status()
time.sleep(5)

print(" > Request Update for DPS indexes 18, 19 and 20 < ")
result = d.updatedps([18, 19, 20])

print(" > Fetch Status Again < ")
data2 = d.status()

print("Before %r" % data)
print("After  %r" % data2)
```

## v1.1.3 - Automatic IP Lookup

* PyPi Version 1.1.3
* Updated device read retry logic for minimum response payload (28 characters) (Issue #17)
* Feature added to do automatic IP address lookup via network scan if _None_ or '0.0.0.0' is specified.  Example:
```python
    import tinytuya
    ID = "01234567890123456789"
    IP = None
    KEY = "0123456789012345"
    d = tinytuya.OutletDevice(ID,IP,KEY)
    d.status()
```

## v1.1.2 - Bug Fix or 3.1 Devices

* PyPi Version 1.1.2
* Bug Fix for 3.1 Devices using CONTROL command - updated to hexdigest[8:][:16]
* See Issue: #11


## v1.1.1 - BulbDevice Class Update

* PyPi Version 1.1.1
* Updated BulbDevice Class to support two types of bulbs with different DPS mappings and functions:
        - Type A - Uses DPS index 1-5 and represents color with RGB+HSV
        - Type B - Uses DPS index 20-27 (no index 1)
* Updated Colour Support -  Index (DPS_INDEX_COLOUR) is assumed to be in the format:
         - (Type A) Index: 5 in hex format: rrggbb0hhhssvv 
         - (Type B) Index: 24 in hex format: hhhhssssvvvv 
* New Functions to help abstract Bulb Type:
        - `set_white_percentage(brightness=100, colourtemp=0):`
        - `set_brightness_percentage(brightness=100):`
        - `set_colourtemp_percentage(colourtemp=100):`
        - `set_mode(mode='white'):`       # white, colour, scene, music
* Example Script https://github.com/jasonacox/tinytuya/blob/master/examples/bulb.py 

## v1.1.0 - Setup Wizard

* PyPi Version 1.1.0
* Added TinyTuya Setup Wizard to help users grab device *LOCAL_KEY* from the Tuya Platform.
* Added formatted terminal color output (optionally disabled with `-nocolor`) for interactive **Wizard** and **Scan** functions.

```python
python3 -m tinytuya wizard
```
s
## v1.0.5 - Persistent Socket Connections

* PyPi Version 1.0.5
* Updated cipher json payload to mirror TuyAPI - hexdigest from `[8:][:16]` to `[8:][:24]`
* Added optional persistent socket connection, NODELAY and configurable retry limit (@elfman03) #5 #6 #7
```python
    set_socketPersistent(False/True)   # False [default] or True
    set_socketNODELAY(False/True)      # False or True [default]	    
    set_socketRetryLimit(integer)      # retry count limit [default 5]
```
* Add some "scenes" supported by color bulbs (@elfman03) 
```python
    set_scene(scene):             # 1=nature, 3=rave, 4=rainbow
```

## v1.0.4 - Network Scanner

* PyPi Version 1.0.4
* Added `scan()` function to get a list of Tuya devices on your network along with their device IP, ID and VERSION number (3.1 or 3.3):
```
python3 -m tinytuya
```

## v1.0.3 - Device22 Fix

* PyPi Version 1.0.3
* Removed automatic device22 type selection.  The assumption that 22 character ID meant it needed dev_type device22 was discovered to be incorrect and there are Tuya devices with 22 character ID's that behave similar to default devices.  Device22 type is now available via a dev_type specification on initialization:
```
    OutletDevice(dev_id, address, local_key=None, dev_type='default')
    CoverDevice(dev_id, address, local_key=None, dev_type='default')
    BulbDevice(dev_id, address, local_key=None, dev_type='default')
```
* Added Tuya Command Types framework to definitions and payload dictionary per device type.
* Bug fixes (1.0.2):
    * Update SET to CONTROL command
    * Fixed BulbDevice() `__init__`

## v1.0.0 - Initial Release

* PyPi Version 1.0.0
