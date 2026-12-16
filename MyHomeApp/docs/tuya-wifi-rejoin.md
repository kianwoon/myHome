# Tuya Android SDK 5.17.2 - sending NEW Wi-Fi credentials to an already-bound combo device (protocol 3)

Scope: static reading of jadx output only. Nothing was run, no Tuya account or device was contacted. `[C]` = confirmed in
decompiled code, `[I]` = inferred, `[?]` = not in the artifacts (firmware behaviour, app UI/BizBundle logic).
Companion to `tuya-ble-activation.md` (protocol-4 / PlugPlay trace). Section 1 lists corrections to that file's section 11.

Artifacts (Tuya maven `https://maven-other.tuya.com/repository/maven-releases/com/thingclips/smart/`, all version **5.17.2**, AAR
`classes.jar` decompiled with jadx; scratch copy lived in `/private/tmp/claude-501/s/082073744520/scratchpad/tuya-sdk/dec/`, which is
ephemeral): `thingsmart-bluetooth`, `thingsmart-hardware`, `thingsmart-device`, `thingsmart-device-api`, `thingsmart-baselib`,
`thingsmart-bluetooth-api`, `thingsmart-bluetooth-business-api`, `thingsmart-hardware-api`, `thingsmart-hardware-business-api`,
`thingsmart-network`, `thingsmart-mqtt`, `thingsmart-homelib`, `thingsmart-cache-business`. The activator plugin that holds the
iOS-style entry points is inside `thingsmart-hardware` (package `sdk.hardware`). Names are obfuscated; role names come from the
`/* compiled from: X.java */` comment.

Path shorthand: `HW` = `thingsmart-hardware/.../sdk/hardware/`, `BLE` = `thingsmart-bluetooth/.../sdk/bluetooth/`,
`BLEC` = `thingsmart-bluetooth/.../sdk/ble/core/`, `DEV` = `thingsmart-device/.../sdk/device/`, `BASE` = `thingsmart-baselib/.../android/device/utils/`.

Search coverage behind every "no other path" claim: grep over all 13 decompiled artifacts for `sendWifiInfo`, `sendActivateInfo`,
`sendChannel`, `revChannel`, `"ssid"`, `resume`, `backup`, `wifiEnable`, `plugPlay`, `parseBleDeviceCapability`, `combosFlag`,
`ApiParams(` names containing wifi/net/reset/bind/token/env/active. The Tuya app's own BizBundle UI flows (which decide what to call when)
are NOT in these AARs; claims about "what the app does" are [?] unless stated.

## 0. Bottom line

> **Live result, 2026-12-16, overrides the "no non-destructive path" conclusion below.**
> - **What happened.** The Master fan is protocol 3, Wi‑Fi-first, bound and offline since Dec 7. It rejoined Wi‑Fi after one cmd 28 send over Bluetooth:
>   - sent 17:45:23, reply status 0;
>   - no cmd 34 or 30 change while the link was held;
>   - link released 17:46:23;
>   - found online, LAN 192.168.4.40, around 17:50.
> - **Why is still unproven.** A send at 16:23 also got status 0 and had not joined by 16:28. What differed is unknown: the password was not logged then, and background Bluetooth reads were competing for the link. Releasing the link at once (now the default) is a guess, not a proven cause.
> - **Next test:** the Dining Fan and Heater sends.

1. For a protocol-3 combo (deviceType 301/304/305/306/307, any 3xx) the BLE session class is `P2SecurityProtocolDelegate` (`BLE/bqbqbdd`),
   not the protocol-4 class the old spec traced. [C `BLE/qqdqqpq.java:10-43`]
2. **Command 28 (`sendWifiInfo`) has exactly one caller in the whole SDK: `PlugPlayActivator.startWifiEnable` (sendChannel 1002).**
   [C: `HW/pdpbbqb.java:454` is the only `1002`; `BLE/qqqbbbd.java:1600-1606` is the only dispatcher; no other `sendWifiInfo` call site].
   It is a Plug-and-Play "turn the Wi-Fi radio on" command for BLE-first products, whose success test is the cloud meta key `wifiEnable`.
   Our fans have no `wifiEnable` meta key (SDK state 0), i.e. the cloud never treated them as Wi-Fi-enable devices.
3. The device's reply byte to cmd 28 is only a transport ack. The SDK reads it as `status` and **only logs it**
   (`BLE/bqbqbdd.java:566-571`, `BLE/pbpdbqp.java:1180-1184`) [C]. "Device replied 0" is therefore not evidence the firmware acted on it.
4. There is **no SDK path** that re-sends Wi-Fi credentials to a *bound, offline* combo device over BLE other than cmd 28 (PlugPlay) and the
   activation resume (which needs an activation session and an activation token). Backup-network switching goes over cloud MQTT and needs the
   device to answer, i.e. online. The SDK's only "make it pairable again" tools are cmd 5 (unbind), cmd 6 (reset) and cmd 20 (force unbind
   with a cloud reset key), followed by the normal activation (cmd 33 with token). [C for each; "nothing else" is [C within the searched jars]]

Confidence: high that no SDK-visible alternative exists; medium-low on *why* the firmware ignores cmd 28 (firmware is not in the SDK).

## 1. Corrections to `tuya-ble-activation.md` section 11

| Old claim | Correction | Cite |
|---|---|---|
| `parseBleDeviceCapability` "is `[?]`, not in the jars" | Now present. `bytes[2 - idx/8] >> (idx%8) & 1` on a 3-byte hex string, idx 0..24. **`080120` -> bytes `08 01 20` -> bits 5, 8, 19 set, nothing else.** | `BASE/ThingBleUtil.java:9-17` [C] |
| bit 8 => PSK path 1007 | True only on the protocol-4 delegate (`slFlag` set at `BLE/qbqbqbb.java:714-718`). The base class and the protocol-3 delegate return `getDeviceSecurityFlag() == false`, level -1, so **on our fans `sendChannel` takes the plain 1002 branch** (`HW/pdpbbqb.java:447-466`: PSK only if flag true). Also `DeviceInfoRep` parses `securityLevel` only for pv >= 4.4 | `BLE/dpdbqdp.java:1631-1639`; `BLEC/packet/bean/DeviceInfoRep.java:255-261` [C] |
| progress arrives as 0x801F subcode 4 | That is the protocol-4 receiver. The protocol-3 delegate delivers Wi-Fi join progress as a **device->app command 34** (`WiFiConfigResultRep`, 1 byte `type`: 0 ok, 1 data format, 2 router not found, 3 bad password, 4 router connect, 5 DHCP, 6 network, 7 get-url, 8 active error, 9 active success) and the SDK **acks it with cmd 34 payload `00` on the same flag**. Command 30 = device net status (1 byte). A watcher that only listens for 0x801F would see "nothing" on a protocol-3 fan | `BLE/bqbqbdd.java:595-604, 572-588, 705-707`; `BLEC/packet/bean/WiFiConfigResultRep.java` [C] (qbqbqbb also handles 34 at `BLE/qbqbqbb.java:936-945`, so 34 is the common channel) |
| `plugPlayFlag` | DEVICE_INFO flag byte bit 5 (`b & 32`) is copied into `DeviceInfoRsp`/`ControllerBean` and **never read by any SDK logic** (`DeviceInfoRep.java:157`, `BLE/dpdbqdp.java:707`, `BLE/pbpdbqp.java:1463`). It is a hint for the app, not a gate | [C] |
| session flag 5 | Confirms: `getSessionFlag()` = 15 if `isNewSecurity \|\| isSecurityNeedUpdate`, else **5**. cmd 28/5/6 use it; cmd 26/27/33 use `getWifiActivatorFlag()` = 15/12 (new security) or **2** (legacy) | `BLE/dpdbqdp.java:1289-1298` [C] |

## 2. (a) `resumeConfigBLEWifiDevice` equivalent = `IMultiModeActivator.resumeActivator(ResumeActivatorBean)`

Android has no method literally named that. The matching API is `ResumeActivatorBean{uuid, resumeType, ssid, pwd}` with
`RESUME_TYPE_WIFI = 0`, `RESUME_TYPE_BLE = 1` (`thingsmart-device-api/.../ResumeActivatorBean.java`). [C]

Dispatch: `MultiModeActivatorManager.resumeActivator` looks up the activator **object cached under `uuid` in an in-memory map**; if none, returns -1
(`HW/qpqddpb.java:250-257`). The map entry is created only by `startActivator`/`startBleActivator`/`startWifiEnable`, and is removed by
success/failure/stop (`qpqddpb.java:100-170`). A "pause" callback (`onActivatorStatePauseCallback`, Wi-Fi join error from the device) does NOT remove it,
which is what makes resume possible. [C]

What each class does:
- Base `AbsMultiModeActivator.resumeActivator`: logs "not support", returns -1 (`HW/pppbppp.java:688-695`). [C]
- `BleWiFiActivator` (`HW/qdddbpp.java:251-265`), used for deviceType 101/301/306/307/401/414/415 (and 304/305/404/405 when PnP is off/frozen, `qpqddpb.java:397-436`): returns -1 unless uuid and ssid are non-empty, `resumeType == 0`,
  BLE plugin present. Then re-arms timers, overwrites `ssid/pwd` in the **stored activation bean**, and calls the same routine as the first send:
  `getDeviceSecurityFlag` -> `sendChannel(uuid, 1001, {token, mac, ssid, pwd})` (or 1006 PSK) (`qdddbpp.java:213-229, 391-415`). `token` is the activation token of the
  original `startActivator` call (`qdddbpp.java:236-248`). [C]
- `PlugPlayActivator` (`HW/pdpbbqb.java:292-317`): type 0 re-runs its own `dpdqppp()` (same wifi-enable send), type 1 re-runs `activateByBle` (revChannel 2001). [C]
- Android returns -1 where iOS returns 3 for "lacks capability"; there is no capability bit test in resume. [C]

Action types, BLE codes, payloads: 1001 = **cmd 33**, JSON `{"token","ssid","pwd","mac"}` + `00`, key flag = `getWifiActivatorFlag()` (`BLE/bqbqbdd.java:951-955`); 1006 = cmd 27 sub-packets (PSK, protocol 4 only).
Preconditions: a live BLE controller (`bpdppdp.sendChannel` returns silently with "controller is null" otherwise, `BLE/bpdppdp.java:303-311`), a prior `startActivator` in this process, an activation token.
**Applies to a bound device that lost Wi-Fi? No** [C+I]: (i) it needs the activator object from an earlier activation run in the same process; (ii) the activation entry point only accepts devices
in the scan cache's *unbound* list (`BLE/bqpqbqb.java:136`, `BLEC/manager/DeviceScanCache.java:16`); (iii) the scanner deliberately drops an advert whose `isBind` is true when the uuid is already in the
account's own device list (`BLEC/manager/bdpdqbp.java:188-189`), so an own-bound device is never offered for (re)activation.

## 3. (b) Every code path that sends Wi-Fi credentials over BLE

| # | Path | Command / transport | Device state it targets | Bound device? | Cite |
|---|---|---|---|---|---|
| 1 | Activation, BleWiFiActivator (types 101/301/306/307/401/414/415) | preConnect connectType 2 (PAIR with all-zero keys), then **cmd 33** `{token,ssid,pwd,mac}`+`00` flag 2 (legacy) / 12 (new sec) | unbound, pairing mode | No | `HW/qdddbpp.java:391-415`; `BLE/bqbqbdd.java:847-880, 951-955` |
| 2 | Same, PSK variant | 1006: cmd 27 sub-packets (+`reg` object from `thing.m.device.security.config`) | unbound, protocol 4 | No | `qdddbpp.java:397-410`; `BLE/qqqbbbd.java:1618-1621` |
| 3 | Resume Wi-Fi | re-run of #1 / #2 with new ssid/pwd and the old token | activation in progress (paused) | No | section 2 |
| 4 | **PlugPlay `startWifiEnable`** | **cmd 28** `{ssid,pwd,env,region}`+`00`, session flag (5 for us). PSK: 0x801B `00 02`+JSON, protocol 4 only | **bound**, BLE-first product, cloud meta `wifiEnable:false` | **Yes** | `HW/pdpbbqb.java:234-266, 440-470`; `BLE/bqbqbdd.java:958-963`; `BLE/pbpdbqp.java:1180-1184, 1214-1253` |
| 5 | Backup / new-network switch | cloud MQTT protocol 22 (device answers on 23), not BLE | bound **and online** | Yes | section 5 |
| 6 | `BleExpandControl.activateExtModule` | **cmd 81** `[emt][01][varint len][json]` where json = cloud `thing.m.ble.ext.module.report` 2.0 reply + `ssid`,`pwd` from the caller map, only when `emt == 2` (Wi-Fi expansion module of a BLE-activated P4 device) | bound, protocol 4 only: `getExpandDeviceInfo` casts to `qbqbqbb` | Not applicable to P3 | `BLE/bqpdqdp.java:140-160`; `BLE/qpbpqpq.java:29`; `BLE/pqqbdqp.java:350, 385`; `BLE/pdbbqdp.java:321` |
| 7 | `NormalActivator` (`BLE/ppbbppb.java:39`), P1 delegate (`BLE/dpqqqbp.java:252-260`) | legacy protocol-1 single-BLE/Wi-Fi | not P3 | n/a | [C] |

Required capability bits per path (decode of `080120` = bits 5, 8, 19):

| Path | Bit tests in SDK | Our `080120` |
|---|---|---|
| 1, 3 | none on the bluetoothCapability; uses `combosFlag & 4` only for the optional log fetch (`qdddbpp.java:267-270`) | n/a |
| 4 (cmd 28) | **none**. `sendWifiInfo` only checks the four keys are present (`BLE/pbpdbqp.java:1214-1253`, `BLE/dpdbqdp.java:1330-1345`). Product-level `ProductBean.capability` bits (bit 0 = Wi-Fi, bit 10 = BLE) are used for statistics classification only (`BLE/bpbbpdd.java:79-100`, `DEV/pqpbdqq.java:160-190`) | no gate |
| 6 | DEVICE_INFO expand block (emt) | P4 only |

Meaning of the bits the SDK does test (so we know what ours lacks): 0 = may control during OTA (`qqqbbbd.java:1740`), 2 = beacon/local-online (`qqqbbbd.java:1323, 2262`; `DEV/ppqqqpb.java:145`),
3 and 6 = bond/pairing behaviour (`BLEC/manager/BluetoothBondManager.java:330, 620, 687`), 4, 7 (needs "link" step, `qbqbqbb.java:719`), 8 = security level present, 9, 15 = follower, 17 = boot OTA,
19 = struct DP. **Bit 5 has no consumer anywhere in the 13 artifacts** [C by exhaustive grep of `parseBleDeviceCapability`]. Note the `080120` meta string is *written by the phone SDK itself*
at connect/activation time (`BLE/qqqbbbd.java:2255-2268, 2385-2396`, `thing.m.device.meta.save`), not by the device-side Wi-Fi flow.

**A command that must precede the credentials?** For cmd 28: none in the SDK. `startWifiEnable` fetches `thing.m.env.get` 1.0 first (the `env` value), then sends (`pdpbbqb.java:440-470`; `HW/qqqpdpb.java:48`). It registers the status listener before sending (`pdpbbqb.java:446`).
It never sends "enter config mode"/"reset Wi-Fi". The only SDK commands that change the device's pairing state are cmd 5, cmd 6, cmd 20 (section 7). `recoverDeviceStatus` (cmd 5 under the wifi-activator flag, `BLE/bqbqbdd.java:1049-1051`) is called only on failure of an activation run, on unbound sessions.

## 4. (c) How cmd 28 is used and what the firmware is expected to do

- Only in PlugPlay flows (`startWifiEnable`, `resumeActivator` on a PlugPlay object). Selection of the PlugPlay class: `qpqddpb.java:397-436` for types 304/305/404/405 only when `bleActive`, PnP not frozen, `ThingSmartNetWork.isSupportPlugPlay()`; but `startWifiEnable` itself **instantiates `PlugPlayActivator` with no deviceType test** (`qpqddpb.java:211-219`), so the SDK will happily send cmd 28 to any device. The gate is in the Tuya app, [?].
- Wire format [C]: code 28, one logical frame, `JSON{ssid,pwd,region,env}`+`00`, key = `getSecretKey(getSessionFlag())`, no sub-packets (`BLE/bqbqbdd.java:958-963`). Same bytes our app sends.
- Success definition [C]: cloud `thing.m.device.get` 4.1 shows `meta.wifiEnable == true` (state 2); progress is optional (cmd 34 types, section 1); the SDK ends with error 207007 otherwise (`pdpbbqb.java:98-115, 392-400`; `DEV/dpqqbqd.java:366-375`).
- Firmware expectation: the meaning of `env` + `region` is a self-activation of a device whose Wi-Fi radio is disabled (BLE-first activation, then "wifiEnable"): the device uses the env secret instead of a phone-minted activation token. [I]
- **Is it ignored by an already-activated Wi-Fi-first device?** The SDK cannot answer; no code distinguishes the two. Evidence that points to "yes, ignored/non-applicable": (i) the only caller is the BLE-first flow; (ii) the cloud meta of our fans lacks `wifiEnable`, which the SDK treats as "state 0" and the cloud writes when the BLE-first flow registers the device; (iii) the ack byte is transport-level. [I]
- Protocol-3 note: P3 uses the unrelated transport flag 5 for 28 but flag 2 for 26/27/33; flag 2 is derived from the device's DEVICE_INFO `authKey`/`srand`, not from the local key (`BLE/bqbqbdd.java:400-408`). So cmd 33 can be framed on a bound session even though cmd 28 uses the local-key key. Whether firmware accepts 33 outside a connectType-2 session is [?].

## 5. (d) Backup network switching (`ThingDeviceNetworkManager` / `getWifiBackupManager`, `getWifiSwitchManager`)

Android API: `IThingWifiBackup.setBackupWifiList`, `IThingWifiSwitch.switchToNewWifi(ssid, pwd)`, `switchToBackupWifi(hash)`, base `getCurrentWifiInfo`, `getBackupWifiList`
(`thingsmart-device-api/.../wifibackup/api/*.java`; factories `DEV/ThingDevicePlugin.java:222-228`).

- **Transport: cloud MQTT, not BLE.** Every request is `IThingMqttChannel.sendDeviceMqttMessage(devId, json, protocol 22)` -> `MqttControlModel` -> `getMqttServerInstance().publishDevice` with the device's `pv` and local key (`DEV/bpbqqdq.java:268-271`; `DEV/bddqdbd.java:96-118`; `DEV/qqbbddb.java:44-78`). Replies are MQTT protocol **23** matched by a 16-char `tId`, `reqType` in `{wifiInfo, wifiList, wifiSecure, wifiSwitchBackup, wifiSwitchNew, wifiSettingNew, wifiSettingBackup}` (`DEV/bpbqqdq.java:57-120`, `DEV/bdbbqbd.java`). [C]
- Credentials for a new network: an ECDH handshake (`wifiSecure`, secp256r1) -> HMAC-SHA256 of the local key -> AES-CBC of `{"ssid","passwd"}` + HMAC (`bpbqqdq.java:196, 258-266`; `qqbddbq.java:30-40`; `pdpbbpd.java:34-45`). The device must answer `wifiSecure` first. Results: `resCode == 1` for switch, `== 0` for setting (`qqbddbq.java:59-64`, `pdpbbpd.java:64-69`). [C]
- **Needs the device online**: publishing has no online check (`DEV/bddqdbd.java:96-118` returns only if the device is missing from cache), but every operation needs a device reply (`wifiSecure` precedes any credential), so an offline device cannot complete it. [C for no check, I for the consequence]
- Capability gate: **none in the SDK**; no bit test, no `ProductBean` flag, no meta key was found in the 13 artifacts (grep `backup`, `wifibackup`, `dualWifi`, `canSwitch`). The iOS `canSwitchWifiNetwork` equivalent is therefore app/firmware-answer-based (`wifiInfo` reply has `network`, `version`, `hash`; `CurrentWifiInfoBean`), [?].
- Conclusion: backup Wi-Fi only helps while the device is still reachable (online, or reachable via cloud). It does not help a device that already lost its router. [I]

## 6. (e) Cloud APIs around a bound device's network (name, version)

| API | ver | Purpose | Cite |
|---|---|---|---|
| `thing.m.device.get` | 4.1 (from old spec) | read `meta.wifiEnable`, online | old spec 11.5 |
| `thing.m.env.get` | 1.0 | `env` for cmd 28 | `HW/qqqpdpb.java:48` |
| `thing.m.device.security.config` | 1.0 | PSK config, protocol 4 only | `HW/qqqpdpb.java:37`; old spec |
| `thing.m.device.token.create` / `s.m.gw.token.create` / `thing.m.device.list.token` | - | activation token for cmd 33 | `HW/qqqpdpb.java:32-45` |
| `m.thing.device.active.token.renewal` | 1.0 `{token}` | extend an activation token while waiting | `HW/qqqpdpb.java:38, 76-80` |
| `thing.m.device.register` | 1.0 / 3.0 (gid, uuid, encryptedAuthKey, productKey, mac, ability 5) | BLE-first register (new keys) | `BLE/pdbbqdp.java:66-87` |
| `thing.m.device.bind.status.get` | 1.1 / 2.0 (uuid, mac, encryptValue) | is this advertising device bound | `BLE/pdbbqdp.java:104-124` |
| `m.thing.device.bind.status.get.batch` | - | batch bind status (reset scan) | `BLE/pdbbqdp.java:58` |
| `m.thing.device.reset.key.get` | 1.0 (uuid, mac, encryptedValue) / 2.0 (shortUrl, encryptedValue) | reset key for the BLE force-unbind (cmd 20) | `BLE/pdbbqdp.java:172-186` |
| `m.thing.device.keys.get.create` | 1.0 `{devId}` | (re)create local key + secKey | `BLE/pdbbqdp.java:136-141`; `HW/qqqpdpb.java:113-118` |
| `thing.m.device.reset` | 3.0 `{devId, resetFactory}` | cloud remove / factory reset request | `DEV/qbpppdb.java:48, 275-282` |

**No cloud API in the SDK is named for "reconfigure the network of an offline device".** The only Wi-Fi reconfiguration APIs are the MQTT wifi* messages (section 5). [C within searched jars]

## 7. What the SDK offers to get a bound combo back to pairable (all destructive)

Confirmed commands on the protocol-3 delegate (`BLE/bqbqbdd.java`): cmd **5** unbind (`:997-1000`, session flag), cmd **6** reset (`:1002-1005`, session flag), cmd **26** fetch Wi-Fi dev info (`:979-983`, wifi flag), cmd **33** activation (`:951-955`).
Cmd **20** force-unbind (for a device bound elsewhere and in pairing mode): `BLE/pqqpdpp.java:255-270, 281` plus `m.thing.device.reset.key.get`, supported device types include 301/304/305/306/307 (`pqqpdpp.java:140-150`); it needs the advert's short URL / pid, i.e. the device must already be advertising in pairing mode.
Scan side: an advert that says "bound" and belongs to my account is not offered for re-activation (section 2), so the app expects the device to advertise *unbound* after a physical or BLE reset.
Whether cmd 5 / cmd 6 on a Wi-Fi combo also clears the router credentials and re-enters EZ/AP/BLE pairing, and whether the cloud keeps the same `devId` and issues a new local key on re-activation, is [?] (firmware + cloud, not SDK).

## 8. Recommended route for our fans

1. **Stop retrying cmd 28 as a rejoin mechanism.** It is a PlugPlay wifi-enable command with no SDK precedent for a Wi-Fi-first, `wifiEnable`-less device.
2. **Cheap, non-destructive probes first** (all read-only on the existing bound session, none changes the device):
   a. After sending cmd 28, log every device->app frame code, not only 0x801F. Expect cmd 34 (type 0..9, ack it with cmd 34 `00` on the same flag) and cmd 30 (net status). If cmd 34 types appear, the firmware does act on 28 and the SDK error table in section 1 tells why the join fails.
   b. Read DEVICE_INFO fully and record: protocol version (pv 3.7+ carries `combosFlag`, `BLEC/packet/bean/DeviceInfoRep.java:234-238, 259-261`), flag byte bit 5 (`plugPlayFlag`), `combosFlag` bits 0/1/2. If `combosFlag & 2`, the SDK can fetch the device's stored activation status (0x801E, `FetchActivateStatusInstruction`, `BLEC/protocol/request/FetchActivateStatusInstruction.java:56-60`) which reports `{stage,status}` of the last join attempt; `& 1` allows a Wi-Fi list scan; `& 4` a device log. These are the closest thing to a ground-truth for "why not joined". [C; whether our fans set them is [?]]
   c. Check the router side: if the fan still holds the OLD credentials it may keep retrying and ignore a new set until it fails for long enough; the SDK has no command to clear that.
3. **The one SDK-endorsed way back online is reset + re-activate**, which **removes the working binding of a real home device**: BLE cmd 6 (or hardware reset), wait for an *unbound* advert, then the normal activation (cmd 33 with a fresh token, `thing.m.device.token.create`). Do this on ONE fan first and only with the user's explicit approval; record the cloud `devId` and local key before and after to learn whether re-activation keeps them (expect the key to change, [I]).
4. Do not bother with backup-network APIs unless the fan is online (then they are the clean way to add a second router).

## 9. What only a live test can settle

1. Whether the fans emit cmd 34 / cmd 30 after cmd 28 (and with what type), and whether the firmware needs the cmd 34 ack.
2. DEVICE_INFO contents on a fan: pv, flag byte, `combosFlag`, `authKey` present, `isNewSecurity` (confirms flag 5/2 vs 15/12).
3. Whether cmd 33 framed under flag 2 is accepted by a bound session (it is encryptable, section 4; firmware acceptance unknown). It would carry an activation token and could re-key the device; treat as an experiment on one fan only.
4. Whether cmd 5 vs cmd 6 returns the fan to a pairable/unbound advert, and whether cloud keeps `devId`/home membership across re-activation.
5. Whether `thing.m.device.get` meta `wifiEnable` ever appears after a cmd 28 (it would mean the firmware did process it).
6. Firmware handling of a bound device that still holds old Wi-Fi credentials: does cmd 28 only apply when the radio is off?
