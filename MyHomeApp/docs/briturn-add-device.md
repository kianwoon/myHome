# Briturn: how the Android app adds a new light

Research only. Source: Briturn 1.0.23 (`com.briturn.light`, from the XAPK). No device was contacted and no cloud login was made. No credentials appear here.

Tags: [C] confirmed in decompiled code, [W] web / open source, [I] inferred.

Regenerate (scratch is ephemeral): unzip the XAPK, jadx the base `com.briturn.light.apk`, and run blutter (public tool) on `lib/arm64-v8a/libapp.so` from `config.arm64_v8a.apk`. Line numbers below are from the `blutter-out/asm` files of that run (`grep -n "static _ <name>"`). The Uptodown `.apk` in the repo is only the Uptodown store wrapper, not Briturn.

Decompile locations (scratch, not in repo), root `/private/tmp/claude-501/s/396276238711/scratchpad/briturn-apk/`:
- `D:` = `blutter-out/asm/` (Dart AOT, Dart 3.12.2). Cited as `D:<package>/<path>.dart` with the function name. Blutter output has no stable source line numbers, so the function name (and `0x` code address where useful) is the citation.
- `J:` = `jadx-base/sources/com/zengge/` (Java, R8-obfuscated except `com.zengge.*`). Line numbers are real.

The app is Flutter. Add-device UI and logic is Dart (fish_redux). BLE, Wi-Fi and AP transport is native Kotlin/Java behind Pigeon channels.

## 1. Add modes

| Mode | Status | Evidence |
|---|---|---|
| BLE-assisted Wi-Fi provisioning ("Wifi_Ble") | Primary, [C] | `D:magichome2_device/src/pages/device_bind/bind/router_setting/effect.dart:3065 _loadWifiList`, `bind_cloud/effect.dart:2917 _onLoopDeviceNetState` |
| Bluetooth local mode ("BLE", no Wi-Fi) | [C] | `router_setting/effect.dart:249 _onBleLocalTap`; `local_ble_bind/effect.dart`; `framework/effect.dart:2839 addLocalBleDevice` |
| SoftAP / hotspot (device AP "LEDnet*", "FluxNet*", "Armacost*") | Legacy, [I] (UI and SSID-prefix test [C]; flow not read) | `J:wifi/apAddDevice/ApSettingRouterActivity.java:99,153` (SSID prefix test); `J:magichome2/server/ap_bind/APBindServerImp.java`; `D:.../ap_bind/ap_bind_server.dart` |
| SmartConfig / ESP-Touch / EZ / AirKiss | No evidence, [C] | grep of `libapp.strings` and jadx found no esptouch, smartconfig, airkiss |
| QR | Not an add path, [I] | QR is only used for support KB links and a message-protocol package; no pair-by-QR flow seen |
| Matter commissioning | Exists, [I] (`libCHIPController`, `md_matter_help_*` strings); not examined |
| `quick_bind`, `batch_bind_v2` pages | Not examined |
| Mesh / SIG-mesh gateway | Out of scope here | `BindMode` has local_mesh, mesh_gateway, sig_mesh_gateway |

`BindMode` enum: BLE=0, Wifi_Ble=1, local_mesh=2, mesh_gateway=3, mesh_gateway_new=5, sig_mesh_gateway=6 [C] (`D:magichome2_device/src/utils/business_util.dart`).

Which modes a light offers comes from its advertised manufacturer id [C] (`business_util.dart` `getBindModes`):
- wifible manufacturer ids -> [Wifi_Ble, BLE], both available.
- ble-only ids -> [BLE].
- mesh ids -> mesh modes.
- Default sets (can be overridden at runtime by the cloud call `getAppEnableChips` in `initManufacturerList`):
  - wifible = 0x5A4C, 0x5A4D, 0x5A4E, 0x5A4F, 0x5A50, 0x5A52, 0x5A53
  - ble = 0x5A53, 0x5A54, 0x5A56, 0x5A57, 0x5A5A, 0x5A5B, 0x5A5C, 0x5A5D, 0x5A5E
  - useProtocol2 = 0x5A57, 0x5A61

Unknown: which set Briturn "LEDnetWF" lights (cloud entityType TCP_WF, product 95 in `docs/BriturnCloud.md`) fall into. Read the manufacturer id from a live advert [I].

## 2. User-visible flow (Wi-Fi add)

[C] unless noted. Order of pages:
1. Scan page (`scan/effect.dart` `_onBleDeviceScanResult`, `scan/data_logic.dart`). Android needs location permission and Bluetooth on. "The device is not found" tip plus a re-add page if nothing shows.
2. Reset guide pages (`guide/reset/*`, content fetched from cloud `/faq/product/guide/v2` with productId and entityType). The auto page can confirm the reset by connecting and reading cmd 7, checking `time` (error text "Time is out of range", dialog "device has not been restarted"). `reset_device_aotu/effect.dart`.
3. Router setting page (`bind/router_setting/effect.dart`): connect, ask the light for its Wi-Fi list (cmd 1), show it plus locally saved networks, password entry, "Other Network" for a manual SSID. Failure dialog: Retry / Skip / Cancel.
4. On this same page: "Bluetooth local mode" button -> confirm dialog -> local BLE add (section 5).
5. `_connectDeviceToRouter` then cloud bind loop (sections 3 and 4), then finish/rename page.

Strings [C]: `md_ble_mode_title` "Are you sure you wish to use Bluetooth local mode?"; `md_ble_mode_desc` "In Bluetooth local mode, cloud storage, remote control, automation, third-party voice control and app widgets are not available."

## 3. BLE transport (shared with control)

### 3.1 GATT [C]
- Service `0000ffff-0000-1000-8000-00805f9b34fb`, write `0000ff01-...`, notify `0000ff02-...` (`J:hagallbjarkan/handler/zghb/Service.java:8-10`).
- OTA service `0000fe00`, write `0000ff11`, notify `0000ff22` (not used for add).
- CCCD `00002902`. Notifications are enabled after `onMtuChanged`.
- Connect: `connectGatt(autoConnect=false, TRANSPORT_LE)`, `requestConnectionPriority(1)`. MTU request 512 when advert bleVersion >= 8, else 186 (`J:magichome2/server/device_bind/BleBindDeviceServer.java:146-176`, `ro/c.java e()/c()`). Writes are write-with-response, one segment at a time.
- Matches existing MyHome `BLECentralCore.swift` / `BLEManager.swift` (FFFF/FF01) [C+I].

### 3.2 Frame wrapper [C] (`J:hagallbjarkan/protocol/zgble/LowerTransportLayerEncoder.java:10`, `J:hagallbjarkan/handler/zghb/ZGHBWriteUtils.java:19-27`; cross-checked [W] with 8none1/lednetwf_ble `protocol_docs/04_connection_transport.md`)

Writer version = 1 if advert bleVersion >= 8 else 0 (`getWriteVersion`). Max packet = min(MTU, 255) for v0, min(MTU, 512) for v1.

v0 single frame:
`[ctrl 0x00][seq][0x80 0x00][total BE2][len+1 (1 byte)][cmdId][payload]`
- `total` = payload length. ctrl bits: 0-1 version, 2-3 type, 4 ack, 5 protect, 6 more-segments.
- Multi-segment: first `[ctrl|0x40][seq][0x00 0x00][total BE2][seglen+1][cmd][data]`, later `[ctrl|0x40][seq][segIdx BE2][len 1B][data]`, last segIdx has 0x8000 set.
v1 single frame: `[0x01][seq][0x80 0x00][total BE2][len+1 BE2][cmd][payload]` (9-byte header); sub-frames `[ctrl][seq][seg BE2][len BE2][data]`.

`seq` = `SequenceUtils.nextByteSeq(mac)`. Replies are matched to requests by `cmdId` only, seq is not checked [C].

Cross-check [W]: the open-source doc gives `00 05 80 00 00 02 03 07 22 22` as a "device query", which is exactly this wrapper with cmd 7 and payload `""` (the getDeviceNetState request below).

MyHome already builds the v0 frame for cmd 10/11 (`BLECentralCore.swift`). The add-device commands reuse the same wrapper with other cmdIds [I].

### 3.3 Encryption and keys [C, negative finding]
- No cipher is applied on the add path: `com.zengge.*` Java contains no `Cipher`/`AES`/`SecretKeySpec` use, the frame `protect` bit is only carried as a flag (`UpperTransportLayer.java:14-52`), and the Dart side hands raw JSON bytes to `writeData`. So the cmd 4 payload (SSID and Wi-Fi password) goes out as plaintext JSON over the BLE link [I from absence of any cipher; confirm with a sniffer or a live log].
- `aesVer`, `checkKeyFlag`, `encryptType` are only parsed from the advert / cmd 7 reply and forwarded into the cloud add bodies (`device_net_state.dart`, `ble_search_device.dart`, `activitor/business.dart`). They are not consumed by any BLE write [C]. What the cloud or the light does with them later is UNKNOWN.
- The `false` argument of `ZGHBWriteUtils.write(...)` in `BleBindDeviceServer.java:442-513` is not decoded here; it is the write-no-response flag (writes are with response) [I].
- Do not log SSID passwords or the mesh keys in cmd 7 (`mskey`, `mspwd`, `msltk`).

### 3.4 Replies and errors
- Provisioning replies are UTF-8 JSON `{"code":0,"payload":{...}}`; Dart `DeviceResult{code,payload}` [C]. JSON replies start with `{` [W].
- Request payloads for provisioning are UTF-8 JSON (hex-encoded only because Pigeon `writeData(cmdId, hex, haveRsp, timeOut)` takes a hex string) [C] (`BleBindDeviceServer.java:442-513`).
- Default response timeout 15000 ms; connect timeout default 10000 ms natively, Dart uses 20 s with 2 tries and 0.5 s gap (`ble_bind_help.dart:2337 checkConnectDevice`) [C].
- Native error codes: -1 unknown, 2 connection occupied, 3 not connected, 4 write failed, 5 not found, 6 connect failed, 7 response timeout, -10 missing permission [C].

## 4. Advert: recognising a new / unbound light

### 4.1 Layout [C] (`J:hagallbjarkan/device/ZGHBDevice.java:82 newDevice`)
Requires raw record >= 32 bytes and a name AD (type 9). Manufacturer-data block `b` (after the company id) or service-data block:
- b[0] = `sta`
- b[1..2] = manufacturer id (company id 0x5A.. region); AD 0xFF block of length 29 accepted when data[1] is 0x5A or 0x5B
- b[3] = bleVersion
- b[4..9] = MAC
- b[10..11] = productId (BE)
- b[12] = firmwareVer low byte, b[13] = ledVersion
- bleVersion >= 6: firmwareVer = ((b[14]>>2)<<8)|b[12]
- bleVersion >= 5: checkKeyFlag = b[14]&3, firmwareFlag = b[15]&31, 11 state bytes at b[16..26]
- `sta == 255` means OTA mode

MyHome's `BLECentralCore.swift:332-345` decodes the "v7" block but only for power/colour (state offset 3 when service data and b[1]>=7, else 14); it does not expose `sta`, `manufacturer`, `bleVersion`, `productId`, `firmwareVer`, `ledVersion` [I].

### 4.2 What "new" means
- The Android scan filter (`scan/data_logic.dart`, closure at `0x28072b0`) keeps adverts with `sta == 0 or sta == 7`, and `manufacturer` in `supportManufacturer` [C for structure, I for the exact reading of the compiled bool: the machine code is `cbz sta -> false; cmp sta,7; ne -> true; eor 0x10`, so the polarity could be inverted]. Treat the exact sta values as UNCONFIRMED until read from a live advert.
- Already-added lights are removed: `filterMacs` = MACs in the user's home (`getUserHomeDevices`) [C].
- Sorted by RSSI [C]. There is no name filter in the generic scan (`ap/d.java` accepts any parseable ZGHBDevice, de-duplicated by MAC) [C].
- The advert itself carries no explicit "bound/unbound" bit that is documented. `sta` is the candidate [I].

## 5. Wi-Fi provisioning over BLE (Wifi_Ble)

All commands use the section 3.2 wrapper. Source: `D:magichome2_device/src/pages/device_bind/bind/ble_bind_help.dart` (getWifiList :2900, configRouter :3220, setNetType :2133, getDeviceNetState :2030, getConfigRemoteData :3844, loopCloud :1208) [C].

| Step | cmdId | Request payload | Reply / notes |
|---|---|---|---|
| Connect | - | - | `checkConnectDevice`: disconnect any prior link, 20 s, 2 tries |
| Extended attrs | 30 | none | TLV: 2-byte type, 2-byte length, data (`parserExpandAttr`) |
| Supported cmds | 31 | none | list of supported cmdIds |
| Net state | 7 | `""` (bytes 22 22) | JSON `DeviceNetState` (below); `code` must be 0 |
| Wi-Fi list | 1 | `""` | list of maps with keys a, r, b, s (s = SSID, b = BSSID; a and r unknown) |
| Disconnect Wi-Fi | 2 | - | used on some error paths |
| Set router | 4 | JSON `{"ssid":..,"password":..,"bssid":..?}` (BSSID with ':' removed, optional), no reply expected | |
| Poll Wi-Fi state | 3 | `""`, timeout 10 s | JSON `payload.state`; state 4 or 6 = success; up to `loopCount` (default 30) times, 2 s apart; else -16 timeout |
| Set remote server | 5 | JSON `{"ip":..,"port":<int>,"uuid":"<hex32>","app":..}` | tells the light which cloud server to use |
| Poll net state | 7 | `""` | loop until success |
| Factory reset | 8 | - | `resetDevice` |
| Net type | 9 (or 28) | `{"netType":2}`; manufacturers in useProtocol2 use cmd 28 with raw byte `0x02`, no reply | "BLE local" marker, section 6 |

Order for add (`_connectDeviceToRouter` in `framework/effect.dart:6606`): connect -> `disconnectWifi` (cmd 2) -> wait 3 s -> `configRouter` (cmd 4, then cmd 3 poll). Then `bind_cloud/effect.dart`: `getConfigRemoteData` -> cmd 5 -> poll cmd 7 -> cloud add -> poll cloud for online (below).

`DeviceNetState` keys [C] (`bind_cloud/device_net_state.dart`): MAC, ip, MID, MACID, LANcode, WANcode, uuid, lver, time, aesVer, iconFlage, meshProv, hasSubDevice, mskey, mspwd, msltk, omos, burnData, CIDList. `time` > 300 is rejected by the legacy `ZGHBDeviceProvisionHandler` (seconds since power-on; used as the "just restarted" check) [C]. Mesh keys (mskey, mspwd, msltk) are secrets: never log or persist them.

Remote server details [C]:
- `getConfigRemoteData` calls the cloud `getWifiBindRemoteUrl` (`/app/device/wifi/server`, response keys `server` and `serverOld`), splits the url on ",", parses "ip,port". `uuid` is conditional: a fresh `Uuid.v4()` with '-' removed is sent only when a number parsed from `substring(22)` of the device string is >= 11 (compiled `cmp #0xb; b.lt -> Null`, `0x26c5308-0x26c5368`); otherwise `uuid` is null [C]. The `"AK001-ZJ21"` `startsWith` test (`0x26c52ac`) picks between `server` and `serverOld` [I which one]. The server value is cached in prefs key `cache_svc_sock`.
- There is no user id, token or region in any BLE frame. The only identity pushed to the light is the server ip/port plus a random uuid. The account link is made afterwards by the cloud `add` call using the phone's own login [C].

Error mapping (`framework/effect.dart:5001 _onConfigRouterFailed`) [C structure, I meaning; the only state strings in the constant pool are `wifi_state_idle` and `wifi_state_disconnect`, used for the generic dialog]:
- native 3 -> "disconnected from the device" dialog
- 8 -> `disconnectWifi` then a dialog (wrong password / cannot reach router likely)
- 9 -> another dialog
- otherwise -> "wifi_state_idle | wifi_state_disconnect" dialog
Exact state to meaning table for cmd 3 `state` (other than 4 and 6 = success) is UNKNOWN.

Cloud completion [C] (`framework/effect.dart:745 _checkDeviceServerOnline`, `ble_bind_help.dart:1208 loopCloud`): polls `/app/device/wifi/add` every 5 s for `loopCount` iterations until the response says online, then `/app/device/get`. Failure dialogs: "Remote bind failed", "Device cannot connect to the server", "Domain name resolution error", FAQ entity "TCP_WF".

Firmware gate [C]: `_checkDeviceFirmwareVersion` (`framework/effect.dart:5833`) has a list of firmware strings that need OTA before binding (e.g. `35_244_20240531_ZG-BK38-BP101/102`, `1E_270_20241223_ZIL-BK38-...`, `93_51_20241031_ZG-BK38-SURP`, `97_52_20241108_ZG-BK38-SURPH`). Compare with the light's firmware string from cmd 7 / advert.

## 6. Bluetooth-only add (no Wi-Fi): possible

Yes, by the app's own design [C], subject to a gate. Gate: the Wi-Fi page only enables the "Bluetooth local mode" button after `_onLoadDeviceInfo` (`router_setting/effect.dart:5154`, `0x2801658-0x2801894`) reads the cmd 7/30/31 detail and evaluates a condition: a `firstWhereOrNull` whose test is `int.tryParse(<string>, radix).== 9`-like (compiled `cmp #0x12` = Smi 9, radix constant 32 = Smi 16) followed by a comparison with the string "1", then `onUpdateLocalBleState`. Best reading [I]: "cmd 9 appears in the light's supported-cmd list (cmd 31, hex strings) and the matching extended attribute is 1". If so, a light whose firmware does not list cmd 9 cannot go BLE-local. Verify with a live cmd 31 reply. Path (`framework/effect.dart:2839 addLocalBleDevice`):
1. Connect (3 tries).
2. `getDeviceDetailInfo` (3 tries) = cmd 7 net state + cmd 31 + cmd 30.
3. `setNetType(2)`: cmd 9 `{"netType":2}` (or cmd 28 byte 0x02 for useProtocol2 chips). Value 2 meaning "BLE local" is [I].
4. Build `BleBindDevice` with `encryptType` = "TYPE_1" if manufacturer in wifible set else "TYPE_2".
5. Cloud `POST /app/device/ble/add` -> `deviceId`, `homeDisplayOrder`; then `/app/device/get`.

Before step 1 the app checks the device is not already in the home (`local_ble_bind/effect.dart`, "repeat bind" tip pointing to Reset Device) and that it is supported.

Consequences [C from the app's own text, I for the rest]:
- Control is BLE only. Cloud commands, remote control, automations, voice and widgets are unavailable for that device.
- The account is still needed: the `ble/add` call goes through the same authenticated HTTP layer as other cloud calls [I] and returns the cloud `deviceId`. A pure no-account BLE add is possible technically (MyHome already controls lights over BLE without any bind) but the light would still read as "unbound" to the Android app [I].
- Whether the light also needs to leave factory-new state before BLE control works: MyHome already controls bound lights over BLE, so no. Whether an unbound light needs an auth step is UNKNOWN (the `checkKeyFlag` advert bits hint at one, but nothing on the BLE path reads it, section 3.3) [I].
- An entityType "BLE" cloud record may not show in the existing `BriturnCloudClient.syncDevices` (it was built for TCP_WF, product 95). Verify live [I].

User goal "adding never blocked by weak Wi-Fi": the BLE-local path (section 6) needs no Wi-Fi at all. A hybrid is also possible [I]: add via section 6, then later send cmd 4 / 5 to upgrade to cloud. The app does not offer that upgrade without reset (it calls `setNetType` for BLE; the Wi-Fi path does not call it), so the upgrade is UNTESTED.

## 7. Cloud endpoints used while adding

All POST JSON, same host/signing/`token` header scheme as the existing client (`docs/BriturnCloud.md`, `BriturnCloudClient.post` with query signature and `token`) [I that no extra header is needed; the add calls go through the same `postResponseJsonObject` HTTP layer, `D:magichome2_home_data_provide/src/device/activitor/business.dart`]. Response envelope `{code, data, ...}`; `code != 0` is an error, same as `BriturnCloudClient` [C].

| Path | Body keys | Response | Use |
|---|---|---|---|
| `/app/device/wifi/server` | none seen | `server`, `serverOld` | server ip,port for cmd 5 |
| `/app/device/wifi/add` | homeId, name, entityType "TCP_WF", macAddress, productId, version, securityId, moduleId, firmwareVer, attributes, uuid, iconFlag (key shown as `iconDevice` in AP path), extend, icType | online, deviceId, homeDisplayOrder | Wi-Fi bind + online poll |
| `/app/device/ble/add` | homeId, entityType "BLE", name, macAddress, productId, version, securityId, moduleId, firmwareVer, attributes, encryptType ("TYPE_1"/"TYPE_2"), iconFlag, uuid, aesVer, extend, icType | deviceId, homeDisplayOrder | BLE-only bind |
| `/app/device/get` | deviceId, homeId | device record | after add |
| `/app/device/bind/state` | entityType, uuid, macAddress | bool "already bound" | pre-check (`checkDeviceAlreadyBind`) |
| `/app/device/property` | entityType, productId, version, iconFlag, moduleId | product props | AP bind |
| `/app/device/reset` (+ `/reset/mesh`), `/app/device/bind/tip`, `/app/device/update/info` | not decoded | | reset / tips |
| `/faq/product/guide/v2` | productId, entityType | title, content, resource | reset guide text |
| `/app/home/list`, `/app/device/list` | as in existing client | | already used by MyHome |

Field sources for the add bodies are UNCONFIRMED [I]: productId, moduleId (MID), macAddress, firmwareVer, version (lver), aesVer, iconFlag (`iconFlage`), uuid from the cmd 7 reply and/or advert; `attributes`/`extend` from cmd 30 TLV; `icType` via a `toIcTypeFormat` helper not decoded; `securityId` unknown source; `name` from default-name logic (`DeviceBindBiz.getDefaultDeviceName`). The existing `BriturnCloudDevice` fields (product 95, TCP_WF) give the shape of the final record.

AP-path bind (`APBindServerImp.bindDeviceToCloud`) uses keys productId, moduleId, mac, macId, firmwareVer, version, deviceTypeConfigData, bindModel, bindData{configCommands[{type,cmd,result}], deviceInfo} [C]; the device is configured by AT-style config commands supplied by the cloud (`getBindData`, params server/serverOld/ip). Not decoded further; legacy Wi-Fi modules only.

## 8. Reset / new-device detection and already-bound lights

[C]
- Factory reset over BLE is cmd 8 (`resetDevice`). The app also teaches a manual reset (power-cycle pattern, text from cloud `/faq/product/guide/v2`; not in the APK).
- Reset confirmation: after reset the light reports a small `time` in cmd 7 (restart-since check); otherwise the "not restarted" dialog appears (`reset_device_aotu/effect.dart`).
- Already in this home: hidden from scan (`filterMacs`), or "repeat bind" tip with a Reset Device shortcut (`local_ble_bind/effect.dart`).
- `/app/device/bind/state {entityType, uuid, macAddress}` returns a bool; `reset/router/effect.dart nextPage` calls it with entityType "BLE" to decide the next page.
- Bound to ANOTHER account: no dedicated error string or branch was found in the decompiled add paths. Expected cloud behaviour (reject `add`, or accept after reset) is UNKNOWN. A reset light gets a fresh uuid (cmd 5 sends a new uuid every time), which is how a reset light can be re-added [I].

## 9. Cross-check with open source [W]

- 8none1/lednetwf_ble (`protocol_docs/04_connection_transport.md`): same transport header, v0 and v1 formats, segmentation and header bits, cmd 0x0A/0x0B, JSON replies detected by `{`. Matches section 3.2.
- Its `17_device_configuration.md` and file listing contain no Wi-Fi/SSID/cloud provisioning; the note that "BLE-WiFi devices" use a different Dart stack matches this app.
- No open-source implementation of the cmd 1/3/4/5/7/8/9/28/30/31 provisioning was found, so sections 5 and 6 rest on the APK alone. Read: 8none1 `protocol_docs` files 04 and 17 only. Searched but not surfaced by search and NOT read: rabidpaperclip/magichome2-ble, Home Assistant led_ble source, 8none1 files 02/03/19 (manufacturer data, device identification, IOTBT families), which may confirm the advert byte layout and the meaning of `sta`.

## 10. Implementation sketch for MyHome (inferred)

1. Scan: reuse `BLECentralCore`. Surface `sta`, `manufacturer`, `bleVersion`, `productId`. Candidate list = adverts with `sta` in the "new" set and MAC not in cloud `/app/device/list`.
2. Connect with MTU 512 when bleVersion >= 8. Send cmd 7 (and 30, 31) with the v0/v1 wrapper chosen by bleVersion.
3. Mode choice in the UI: "Bluetooth only" (section 6) always available and never blocked by Wi-Fi; "Wi-Fi" (section 5) when the user wants cloud control.
4. Cloud adds via the existing `authenticatedPost` (add `/app/device/ble/add` and `/app/device/wifi/add`, `/app/device/wifi/server`, `/app/device/bind/state`).
5. Keep all literal values (UUIDs, cmdIds, timeouts, retry counts, manufacturer sets, server paths) in config, per the no-hardcode rule; take the manufacturer sets from the cloud `getAppEnableChips` call if possible.

## 11. Open questions for a live test (need a real light; no device was touched)

1. Real `sta` values for factory-new vs bound vs bound-elsewhere lights; and the manufacturer id of a Briturn LEDnetWF.
2. Exact byte output of cmd 7 and cmd 30 for a Briturn light (fields feeding the add bodies).
3. Does cmd 9 `{"netType":2}` vs cmd 28 apply to this chip, and does a BLE-local light still accept cmd 4 / 5 afterwards (upgrade to Wi-Fi without reset)?
4. Cmd 3 `state` values other than 4 / 6, and meaning of errors 8 / 9.
5. Cloud error for `add` of a light bound to another account; is `/app/device/bind/state` the pre-check (response shape).
6. Field sources for `securityId`, `icType`, `attributes`, `extend`; whether `/app/device/ble/add` devices appear in `/app/device/list` and can be controlled via `/app/command/custom`.
7. Whether the light needs an auth key (`checkKeyFlag` bits) before accepting cmd 4 / 5 / 9.
8. SoftAP mode: only needed for legacy Wi-Fi modules; not examined in depth.
