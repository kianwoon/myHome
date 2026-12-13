# Tuya Android SDK 5.17.2 - BLE activation of an UNBOUND device (protocol 4 / FD50, Security V2)

Scope: static reading of jadx output only (nothing run, nothing downloaded). Package root:
`jx-ble/sources/com/thingclips/sdk/`. Names are obfuscated; the readable role name is taken from the
`/* compiled from: X.java */` comment. [C] = confirmed in code, [I] = inferred, [?] = not in the decompiled
jars (`ConnectParam`, `ConnectOpt`, `SupportType`, `ThingBleUtil`, `ModuleBusiness`, `ApiParams` internals are NOT
present in jx-ble/jx-core).

Key classes (role -> obfuscated):
- BleDeviceController -> `bluetooth/qqqbbbd` (activation orchestration, cloud calls)
- BLEBusiness (cloud API wrappers) -> `bluetooth/pdbbqdp`
- AbsProtocolDelegate -> `bluetooth/dpdbqdp` (connect, key schedule hooks, generic flow)
- P4SecurityProtocolDelegate -> `bluetooth/qbqbqbb` (protocol 4: device-info, pair, key table, Wi-Fi cmds)
- DeviceInfoRep parser -> `ble/core/packet/bean/DeviceInfoRep`; PairRep -> `.../PairRep`
- Advert parser (FD50/mfr data) -> `bluetooth/dpqdqbp` (`pdqppqb(BLEScanDevBean, byte[] mfr, byte[] scanRecord)`)
- Packet encrypt -> `bluetooth/ppqdbpp.bdpdqbp(key, flag, iv, data)`, X2Request -> `bluetooth/bbqbbqq`
- Helpers: `ppbdqqp` (hexToBytes=`bdpdqbp(String)`, bytesToHex=`pbddddb`, concat=`bdpdqbp(a,b)`, utf8=`bppdpdq(String)`),
  `ppqdbpp.pdqppqb(byte[])` = MD5 (line 210), `qpdqppb` = AES/CBC/NoPadding.
- Beacon2 batch activator `bluetooth/dbqqppp` + `qpbdppq` (`blu.preactive` / `blu.active` / `beacon.active`) is a
  DIFFERENT path (advert-only "beacon" devices, deviceType 500/501, `mBeaconActivateManager`). It is NOT used for a
  connected P4 device. So `blu.*` is irrelevant to the fan. [C] (`bpdppdp.activator()` routes 500/501 to it only)

## 0. Two delivery mechanisms, selected by deviceType (core of Q1/Q6)

Routing is `bluetooth/bqpqbqb` (ConfigBridge.configThingBleDevice), keyed on `BLEScanDevBean.deviceType`
(`ble/core/manager/DeviceType`; NOT the same as `category`, see Sec 7): [C]
- deviceType in {100,102,200,300,**400**,500} -> `IThingDeviceActivatorPlugin.newBleActivator().startActivator(BleActivatorBean)`
  = `bpdppdp.activator()` -> `qqqbbbd.activator()` -> `dpdbqdp()` = **ConnectOpt connectType 1**, delegate
  `qqqbbbd$qddqppb` (Protocol4RequestDelegate). **Mechanism A, "BLE activator": the phone does register+active against the
  cloud and delivers the keys inside the PAIR request** (Sec 1, 4). 400 = SINGLE_BLE_P4.
- deviceType in {101,301,303,304,305,**403,404,405,413**} -> `newMultiModeActivator().startActivator(MultiModeActivatorBean
  {ssid,pwd,token,homeId,phase1Timeout=60s,timeout=120s,flag})`. **Mechanism B, multi-mode (Wi-Fi + BLE)**. The
  orchestrator class lives in the activator plugin: NOT IN THE SUPPLIED INPUT. What this jar shows of it: `bpdppdp.preConnect()`
  -> `qqqbbbd.preConnect()` -> `bpbbqdb()` = **connectType 2** (PAIR with all-zero keys, no register/active), then
  `sendChannel` / `revChannel` commands, then `updateControllerBean(devId, loginKey, secretKey, deviceBound)` which switches the
  connection to type 0 with keys the HOST obtained from the cloud (`updatePreConnectToNormal(0)`).
- deviceType 401 (WIFI_BLE_P4), 414, 415, 302, 402 ... -> ConfigBridge answers error 213 (not handled by this bridge).
- `qqqbbbd.activator()` itself has NO deviceType gate, and contains a branch for non-single types (`if (!qdddbpp()) product.info.get`,
  line ~1559, and `qdddbpp()` guards `versions.update`/`BleConfigStat`). So the controller expects `activator()` to be
  invoked on Wi-Fi-class deviceTypes (404/405 "SINGLE_BLE_FOR_WIFI_P4_PLUS[_BLE_FIRST]" are the likely users, i.e. BLE-first
  activation). [I] Mechanism B's host code (not supplied) is what decides when A is used for them.
- `pdqbdbq` controller factory: every deviceType outside 10000..12000 -> the same `qqqbbbd`. [C]
- No code in the supplied jars retries over BLE when Wi-Fi provisioning fails. Whether the plugin's MultiModeActivator does
  is **not in supplied input** (not "SDK has none").
- connectType 0 = normal reconnect of a bound device (our existing code).

## 1. Ordered flow: unbound P4 device, connectType 1, Security V2 (advert level 2)

```
SCAN      advert -> BLEScanDevBean{uuid, productId, flag bits, deviceType, protocolVersion, isBind}   (Sec 7)
activator()
 a [cloud, non-fatal]  thing.m.product.info.get 1.0 {productId, uuid?, mac?}      stats only; only when deviceType is NOT 100/102/200/300/400
 b GATT connect (service FD50, write 0x...0001 / notify 0x...0002 per pqbdpdb), MTU
   mGattMTU = mtu - 3   (dpdbqdp.connectSuccess)
 c [cloud] auth key for the pre-bind session  (needRequestAuthKey()==true):
       level 2 or 1 (isNewSecurity||isSecurityNeedUpdate): requestNewKey11
            -> m.thing.device.auth.key.get 3.0 {uuid, mac}        -> securityRaw.key11 = encryptedAuthKey, .key11iv = random
       level 0:  thing.m.device.auth.key.get 2.0 (gid=homeId) {uuid, mac} -> key1 / key1 iv
 d BLE DEVICE_INFO request  code 0, flag 11 (V2) / 1 (legacy), key=hex(encryptedAuthKey), IV=hex(random)   (Sec 2)
 e DEVICE_INFO reply parsed (DeviceInfoRep)  -> srand, authKey, isBind, devId(old), flags, capability   (Sec 3)
 f security-flag match check (checkSecurityUpdateMatch): advert level 2 requires reply flag2 bits 1&2 (pv>=4.0)
       else error 205239 "security flag not match"
 g IF reply flag byte bit1 (v4NeedAuth): device-certificate auth, codes 21/22/23 + 4 cloud calls   (Sec 9)
 h activatorToCloud(deviceInfo)  -> qqqbbbd.pdqppqb(isBind, needBeaconKey):
       if oldDevId (reply bytes 55..76) non-empty -> skip register, devId = oldDevId   [C]
              (if bleFilterBoundDevice && isBind && !isShare -> error, no cloud call)
       else  [cloud] thing.m.device.register  3.0 (newAuthKey) / 1.0           -> BLERegisterBean.devId (virtual devId)
 i [cloud] thing.m.device.active 4.1 (newAuthKey) / 2.0                          -> BLEActiveBean
       on NOT_EXISTS / DEVICE_HAS_RESET_FACTORY with oldDevId set: clear oldDevId and redo from h (register)
       on DEVICE_ALREADY_BIND -> abort (105); GUEST_NOT_SUPPORT_STRONG_BIND -> abort (124)
 j set connectParam.localKey / secKey; mark qbqddpp=true ("cloud has the device, not yet delivered")
 k [cloud, only if capability string non-empty] thing.m.device.meta.save 1.0 {devId, metas:{bluetoothCapability, beaconEnable?}} (failure ignored)
 l [cloud] queryDev(devId)  (ModuleBusiness, [?] API name)  - failure aborts with 116 BEFORE pairing  [C]
 m BLE PAIR request code 1, flag 12 (V2) / 2, carrying localKey, secKey, devId, verify "sign", beaconKey (Sec 4)
 n PAIR reply byte0 in {0,2} => paired (0 = paired now, 2 = already). Then (cap bit 4) fetch expand-info, ppdpppq():
       qbqddpp=false, upload meta/versions (thing.m.device.versions.update), send time. Session now flag 15.
 ROLLBACK: any error after j while qbqddpp==true -> ModuleBusiness.removeDevice(devId) (qqqbbbd.qdpppbq) [C]
```
`thing.m.device.token.create` is NOT part of this flow. It only exists in jx-ble for mesh (`qbdppqb.createMeshToken`).
The Wi-Fi activation token API is not in the decompiled jars. [C]

## 2. Keys / flags for an UNBOUND device (connectType 1 and 2)

Flag table (`qbqbqbb.getSecretKey`, flag byte = first byte of the encrypted body, `ppqdbpp.bdpdqbp`):

| flag | key bytes | IV | used for |
|---|---|---|---|
| 1 | hexdecode(auth.key.get v2 `encryptedAuthKey`) | hexdecode(`random`) | legacy unbound DEVICE_INFO |
| 2 | md5( (newAuthKey ? key1 : md5(utf8(deviceAuthKey))) \|\| srand ) | random per frame | legacy unbound session (pair etc.) |
| 4 | md5(utf8(localKey)) *(ConnectParam loginKey - first 6 chars in your code)* | random | bound legacy DEVICE_INFO |
| 5 | md5(utf8(loginKey) \|\| srand) | random | bound legacy session |
| **11** | **hexdecode(`encryptedAuthKey` from `m.thing.device.auth.key.get` 3.0)** (16 B) | **hexdecode(`random`) fixed IV** | **V2 unbound DEVICE_INFO** |
| **12** | **md5( key11 \|\| srand )** | random per frame | **V2 unbound session: cert steps 21-23, PAIR, Wi-Fi cmds 26/33** |
| 14 | md5(utf8(localKeyComplete + secKey)) | random | V2 bound DEVICE_INFO (yours) |
| 15 | md5(utf8(localKeyComplete + secKey) \|\| srand) | random | V2 bound session (yours); also the post-activation session |

- Frame body on the wire: `[flag][iv 16][AES-128-CBC/NoPadding(zero-padded inner frame)]`; flag 0 = plaintext
  `[0][data]`. Inner frame: `sn(4,BE) ack_sn(4) code(2) len(2) payload CRC16` - same as yours. [C]
  (`ppqdbpp.bdpdqbp` builds `[flag] + iv + AES`; with an explicit IV the IV is still sent in the frame.)
- **`encryptedAuthKey` is NOT decrypted by the app.** It is hex-decoded and used directly as the AES key
  (flag 11) - [C] `getSecretKey11()=hexToBytes(securityRaw.qpppdqb)`; no decrypt call anywhere. The name is vestigial:
  the cloud derives a per-device pre-bind key from (uuid/mac + factory authorization) and the device holds the same.
  `random` is the fixed IV for the flag-11 DEVICE_INFO request only (`getSecretKey11Random`). `resetKey`
  (AuthKeyBean.resetKey) is unused in the activation path (only factory-reset code `ResetDeviceManager`). [C]
- srand for key 12 is the 6-byte `srand` of the DEVICE_INFO reply. [C]
- The device answers DEVICE_INFO under flag 11 (receiver resolves the key from the received flag via
  `pppbbdd.bdpdqbp(flag)->getSecretKey(flag)`). [C]
- connectType 0 (your path) is unchanged: 14 for DEVICE_INFO, 15 for session, key = md5(localKey+secKey[+srand]).
  This confirms your existing keys exactly (`getSecretKey14/15`, pairDevice type-0 branch). [C]
- DEVICE_INFO request payload = 2-byte BE `mGattMTU` (`ppbdqqp.pdqppqb(mGattMTU)`), code 0. [C]

## 3. DEVICE_INFO reply (`DeviceInfoRep.parseRep`), offsets in the decrypted payload (pv = major*10+minor; fan is 4.8 = 48)

| off | len | field | use |
|---|---|---|---|
| 0-1 | 2 | device (sv) version major,minor | `sv` in active (`dv`) |
| 2-3 | 2 | protocol version | `pv` in active; selects layout |
| 4 | 1 | **flag**: b0 hw-version-long, b1 `v4NeedAuth`, b2 dev-version-long, b3 `v4NeedServerAuth`, b4 `needBeaconKey`, b5 `plugPlayFlag`, (pv 3.x only: b6 supportSecurityUpdate, b7 enableSecurityUpdate) | gates cert flow, beacon key |
| 5 | 1 | `isBind` (==1) | your bound check; SDK uses it in step h |
| 6-11 | 6 | **srand** | key 12 / 15 |
| 12-13 | 2 | hw version | |
| 14-45 | 32 | **authKey** (device's own authorization key) | pv>=3.3: hex string (64 chars), sent to cloud as first 32 hex chars; older: ASCII, sent md5-base64 |
| 46-48 | 3 | long device version | if flag b2 |
| 49-51 | 3 | long hw version | if flag b0 |
| 52-53 | 2 | unknown (read, unused) | |
| 54 | 1 | **flag2**: b0 hasLinked; pv>=4.0: b1 supportSecurityUpdate, b2 enableSecurityUpdate, b3 beingBootOTA | security match check (your log "byte54") |
| 55-76 | 22 | **devId** zero-terminated ASCII (kept only if it passes `qddqppb.pdqppqb` ASCII check) | `oldDevId` -> skips register |
| 77-79, 80-82 | 3+3 | mcu version, mcu hw version | `mcuVer` in active |
| 83 | 1 | compatEZFlow (pv>=3.3, if remaining) | |
| 84 | 1 | skipped (pv>=4.2) | |
| 85-87 | 3 | **deviceCapability** (hex string) | bit tests via `ThingBleUtil.parseBleDeviceCapability(str,bit)` [?] bit order unknown |
| 88 | 1 | adrType | unused in SDK |
| 89-94 | 6 | **bleMacAddr** (raw 6 bytes) | parsed but UNUSED in SDK (`qpppdqb` utf8-decodes it; likely a latent SDK bug) |
| 95.. | 1+n | fwKey; then 1+n zigbeeMac | |
| then pv>=4.3 | 1+n | OTA channel list (3-byte entries id,ver3) | |
| then pv>=4.4 | 1+n | packetMaxSize (hex int); if capability bit 8: securityLevel (1+n); then combosFlag (1+n: b0 Wi-Fi list scan, b1 activate-status fetch, b2 device log) | |

(offsets after 83 assume pv>=4.2 and no truncation; your payload[54] log matches flag2. [I] for exact offsets > 83.)

Capability bits the SDK tests (index semantics [?]): 2 beaconEnable, 4 "em"/post-pair expand-info (also
`options.em=1` in register/active), 7 needLink (wait for external "link" before continuing), 8 securityLevel field,
9 accessories/"fittingEnable", 15 follower, 17 bootOTA, 19 struct-DP (PAIR trailer `01 01`).

## 4. PAIR for an unbound device, and key delivery (this IS the key delivery) [C `qbqbqbb.pairDevice`]

There is no separate "deliver keys" command in the connectType-1 flow. The localKey/secKey/devId reach the device in
the PAIR request (code 1), encrypted with the session key of the connect type (flag 12 for type 1/2 + V2).

Payload (connectType 1, V2) concatenated:
```
uuid16        = ASCII uuid, right-padded with 0xFF to 16 B (20-char uuid is hex-decoded first)   [bqbqqqd]
loginKey 6    = ASCII localKey first 6 chars (ConnectParam.loginKey) [?]
devId 22      = ASCII virtual devId from REGISTER (not BLEActiveBean.devId), zero padded
beacon        = 00                      | 10 + beaconKey(hexdecode, 16 B, zero padded)  if needBeaconKey && beaconKey present
01
localKey 16   = ASCII localKeyComplete (BLEActiveBean.localKey)
secKey 16     = ASCII BLEActiveBean.secKey
verify 4      = hexdecode(BLEActiveBean.sign) (only when key flag==12); else 00 00 00 00
[01 01]       = only if capability bit 19 (struct DP)
```
- Your captured Smart Life pair (`00 05 | lk | sk | 00 00 00 00 02 00 01`) differs from this 5.17.2 layout
  (`00 01 | lk | sk | verify | [01 01]`): marker byte 0x05 vs 0x01 and trailer `02 00 01` vs `01 01`. A newer app/firmware
  revision; **copy the captured layout, and fill the 4 "verify" bytes with hexdecode(sign) for the unbound case**. [I]
- connectType 0 (bound, yours): flag 15, verify = 0000 0000. connectType 2 (Wi-Fi combo pre-connect): loginKey, devId,
  lk, sk, verify, beacon all ZERO (`new byte[16]` etc.), flag 12. [C]
- PAIR reply: `byte0 == 0` (paired) or `2` (already paired) = success. [C `PairRep`]
- After success: activation session continues on flag 15 (`getSessionFlag()`, key md5(lk+sk+srand)). [I] that the
  device switches immediately; the SDK just sends later traffic with flag 15.
- Also at ConnectParam level `secretKey = BLEActiveBean.secKey` only exists if `options.btScyChannel.enable=1` was sent
  (enableSecurity = level>=1). Always send it for a V2 device.

## 5. Cloud API contracts (ApiParams name, version) and fields [C unless noted]

| step | API | ver | gid | session | post fields |
|---|---|---|---|---|---|
| key | `m.thing.device.auth.key.get` | 3.0 | - | yes | `uuid`, `mac` (exactly one non-empty, see Sec 7) |
| key (legacy) | `thing.m.device.auth.key.get` | 2.0 | homeId | yes | `uuid`, `mac` |
| register | `thing.m.device.register` | 3.0 if newAuthKey else 1.0 | homeId | not set by wrapper [I: needs sid anyway] | `uuid`(""/uuid), `encryptedAuthKey`, `productKey`, `mac`, `ability`=5, `options`={"em":1} only if cap bit 4 |
| active | `thing.m.device.active` | 4.1 if newAuthKey else 2.0 | homeId | yes | `devId`, `encryptedAuthKey`, `productKey`, `pv`, `sv`, `ability`=5, `timeZone`, `bindUser`=true, `cloudPv`="2.2", (4.1:) `isShare`, `options` JSON-string |
| meta | `thing.m.device.meta.save` | 1.0 | - | yes | `devId`, `metas` |
| (cert) | `thing.device.sec.servercert.fetch` / `sec.random.encrypt` / `sec.devcert.validate` / `sec.devcert.ppk.validate` | 1.0 | - | yes | see Sec 9 |
| (combo, bound) | `m.thing.device.keys.get.create` | 1.0 | - | yes | `devId` -> SecretKeyBean{localKey, secKey, sign} |

- `encryptedAuthKey` in register/active = the DEVICE's authKey from DEVICE_INFO (bytes 14-45), NOT the cloud key from
  auth.key.get: `newAuthKey`: first 32 chars of the 64-char hex; else `md5AsBase64For16(authKey)`. [C]
- `productKey` = productId from the advert (`lb9da3os0ihifq7u` for the fan). `pv`/`sv` = DEVICE_INFO
  protocol / device version strings ("4.8", "x.y"). `mcuVer` = mcu version (omitted if empty).
- active `options` JSON: `generateBeaconKey` (= flag b4 needBeaconKey), `fittingEnable` (cap bit 9), `btScyChannel`
  (a JSON *string* `{"enable":1,"version":"1.0"}`, enable = level>=1), `em`:1 (cap bit 4), `roam`:1 (advert roam bit),
  `mcuVer`, `followerEnable`:true (cap bit 15).
- Responses may carry `errorCode/errorMsg/name/iconUrl` INSIDE the success payload (AuthKeyBean/BLEActiveBean);
  the SDK checks `getErrorCode()` non-empty before using keys. Known codes: `NOT_EXISTS`, `DEVICE_HAS_RESET_FACTORY`,
  `DEVICE_ALREADY_BIND`, `GUEST_NOT_SUPPORT_STRONG_BIND`, `relyCloud=true` (-> error 132, device needs cloud path).

## 6. BLEActiveBean (`ble/core/connect/bean/BLEActiveBean`)
`localKey` (16 ASCII), `secKey` (16 ASCII, only with btScyChannel), `sign` (-> PAIR verify, 4 B hex), `beaconKey`
(hex, 16 B, only if generateBeaconKey), `devId`, `uid`, `devEtag`, `schema`, `schemaId`, `name`, `iconUrl`,
`errorCode`, `errorMsg`, `relyCloud`. The P4 path takes `devId` from REGISTER, not from here. [C]
`BLERegisterBean` = `{devId}`. `AuthKeyBean` = `{encryptedAuthKey, random, resetKey, name, errorCode, devId, iconUrl, errorMsg}`.

## 7. Advert -> uuid / mac / security level / device type (Q7 and mapping to 0x4B 0x0C)

FD50 service data (scan record AD type 0x16, payload = `50 FD` + data). SDK treats bytes after `50 FD` as
`frame control` fc0,fc1 [C `dpqdqbp.pdqppqb`, `i13`,`i14`]:
- fc0 `0x4B`: high nibble = protocol version 4 (5 would add a byte); b0 product-id present; **b3 (0x08) = isBind**;
  b2 = isShare; b1 not read by the SDK. => `0x4B` sets isBind=1 in the SDK too (same as your decoder); you already
  note FD50 firmware keeps it stale. The SDK's real gate is the DEVICE_INFO `isBind`.
- fc1 `0x0C`: b2 -> flag 512, b3 -> flag 1024. Security level (`qqqbbbd.bppdpdq`): 512 only = 1
  (`isSecurityNeedUpdate`), 512+1024 = **2 (`isNewSecurity`, V2 enabled)**, else 0. 0x0C => level 2. [C]/[I] that
  ConnectOpt maps level 1/2 to those predicates (class not decompiled). b7 = DP data present, b5/b6 value 1 invalid.
- uuid: manufacturer data (company 0x07D0): `[type][cap0][cap1][flagbyte]` then identity.
  16-byte identity -> AES-CBC decrypt, key = IV = md5(service data after `50 FD`) = md5(fc0 fc1 productrecord) -> ASCII uuid.
  (same as `TuyaBLEAdvertDecoder.decodeProtocol4`). Identity 6 bytes / mfr type 6,7,8 = "MAC-marked": uuid := 12-hex MAC and
  flag |= 32. [C]
- **mac for auth.key.get**: `isMacReplaceUuid = (flag & 32) && uuid.length==12`. If true: `uuid=""`, `mac=<12-hex mac from advert>`.
  Otherwise `uuid=<decrypted advert uuid>`, `mac=""`. The Android BT address is NOT sent to auth.key.get. For your
  fan (16-byte encrypted identity, flag 32 not set) the call is `{uuid:<advert uuid>, mac:""}`, so the iOS "MAC hidden"
  problem does not hit this call. [C]
- **mac for register**: `mac = (flag & 32) ? uuid : controllerBean.address` where `address` is the Android
  `BluetoothDevice.getAddress()` (colon MAC) and `uuid = (flag&32) ? "" : uuid`. [C]. On iOS there is no such address.
  Candidate substitutes: DEVICE_INFO bytes 89-94 (`bleMacAddr`, pv>=4.2) reversed/formatted [I], or empty. Whether the
  cloud validates it is UNKNOWN (top open risk #2).
- **category vs deviceType** (`setBLEDevBeanInfo(..., i, i2, plugPlay, isQR)` -> `category=i, deviceType=i2`). FD50 parse, from the
  manufacturer data `[D0 07][type][cap0][cap1][flagbyte][identity]` (NOT from frame control): [C]
  cap1 b1 set -> reject. cap1 b0 (BLE) -> category 100, deviceType 400 (SINGLE_BLE_P4) [rejects zigbee-only].
  else cap1 b2/b3/b7 or cap0 b0 (Wi-Fi bits) -> category 200 and deviceType = flagbyte b3 ? (flagbyte b4 ? 405 : 404)
  : (cap0 b1 ? 414 : 401). else cap0 b1 -> 200/415; cap1 b4 -> 300/403; cap1 b6 -> 200/413.
  flagbyte b3 = `plugPlayFlag` (also flag |= 8), b4 = isProductKey-ish/BLE-first, b0 uuid-is-20-char, b5 -> flag 256, b6 -> flag 4096.
  **So the bit that picks Mechanism A (400) vs B (404/405) is cap1 b0 and flagbyte b3/b4 in the fan's manufacturer data. I do
  not have those bytes; they must be dumped (our decoder drops them) before choosing a mechanism. The frame control 0x4B 0x0C
  carries only version/bound/share/product-id (fc0) and security level (fc1).**

## 8. Wi-Fi + BLE combo specifics (Q6)

- Combo = category 200 (Sec 7); deviceType 401/404/405/413/414/415. Mechanism B (Sec 0) for 404/405/413. [C]
- Channel commands (`qqqbbbd.sendChannel/revChannel`, all P4 frames under the Wi-Fi-activator flag = 12 pre-bind, 15 bound): [C]
  `revChannel 2001` -> code 26 FETCH_WIFI_INFO (empty payload) -> WiFiDevInfoRep (version, protocolVer, devAttribute, softVer..., productKey,
  devId, hid, uuid, packetMaxSize...). The app adds `encryptedAuthKey` = device authKey transform of Sec 5 and `needBeaconKey`.
  `sendChannel 1001` -> code 33 payload JSON `{"token","ssid","pwd"[,"region"?]["mac"?]}` + `00`.
  `1002` -> code 28 JSON `{ssid,pwd,+2 more keys}` + `00` (session flag).
  `1003/1004` -> code 64 zigbee activate JSON; `1005` -> code 65.
  (CORRECTED by §11.4, checked in `jx-ble/.../bluetooth/pbpdbqp.java:1349-1370, 848-868`: 1006/1007 go over the
  app->device data channel 0x801B with sub-command `00 01`/`00 02` + JSON, not code 27.)
  `1006/1007` (PSK activator/wifi info) -> code 27 with a HOST-supplied JSON map (key `packetMaxSize` is removed from the map and used as
  sub-packet size); reply `status` 0 ok / 1 more sub-packets / 2,3 error. The payload content is chosen by the caller, so
  **cmd 27 is NOT shown to carry cloud activation keys; whether the plugin puts them there is not in supplied input.**
  Progress notifications: `0x801F` subcode 4 JSON `{type:0,stage,status}`; or pull via combosFlag b1.
- In Mechanism B the device itself talks to the cloud over Wi-Fi with the token; the phone receives keys from the cloud
  (`m.thing.device.keys.get.create`) and calls `updateControllerBean` to switch to type 0 (flags 14/15). [C for the switch, I for who delivers]
- So for this fan: if its deviceType is 400 -> Mechanism A directly. If 404/405 -> the host plugin's multi-mode flow (not supplied);
  Mechanism A's controller code still accepts those types, but nothing supplied proves the cloud/device will activate that way. [I]

## 9. Device-certificate auth (only if DEVICE_INFO flag byte bit1 `v4NeedAuth` is set)
connectType 1: `authIdentityAfterDeviceInfo` -> `thing.device.sec.servercert.fetch` 1.0 -> {publicKey, caSignature} ->
code 21 payload `01 | pubKey | caSig` (hex-decoded; `00` if no cert), reply `[state=0][deviceRandom 6]` ->
`sec.random.encrypt` {random} -> `encryptedVal` -> code 22 payload `00 | hexdecode(encryptedVal)`, reply
`[0][00][deviceCert...]` -> `sec.devcert.validate` {devCert(base64), uuid} -> serverRandom -> code 23 payload `00 | hexdecode(serverRandom)`,
reply `[0][64 B sign]` -> `sec.devcert.ppk.validate` {uuid, random, encryptedRandom} -> Boolean -> continue to step h.
All frames use flag 12. Non-zero `state` -> errors 205207/209/211. Skip entirely if bit1 is clear. [C]
For connectType 0/2 the same path runs only when bit1 AND bit3; it is unlikely for your already-bound fan. [I]

## 10. Server-side preconditions
- Logged-in user session (sid) and a valid `gid` = homeId (`ThingBleManager.setGId` only if homeId>0, `bpdppdp.preConnect/activator`);
  active/auth.key.get(2.0) carry it as `gid`. Region = the user's data center (normal API host). [C]
- The device must be in the cloud's factory-authorization table (uuid+authKey). Unlicensed/"sample" devices fail at
  auth.key.get or register. [I]
- Cloud pre-registers a device record at `register`/`active`; on any later failure the SDK deletes it (removeDevice).
  Do the same (rollback) or you leak half-created devices. [C]
- `DEVICE_ALREADY_BIND`: device is bound to another account in the cloud; needs reset/unbind first.

## Open questions / risks (ranked)
1. **Which mechanism the fan needs is undecided**: need the fan's manufacturer-data header `[type][cap0][cap1][flagbyte]` (our decoder drops
   it). cap1 b0 -> deviceType 400 -> Mechanism A (this doc). flagbyte b3/b4 with Wi-Fi bits -> 404/405 -> host multi-mode plugin (not supplied).
2. **Bound bit**: fc0 0x4B has b3=1 = isBind per SDK, contradicting "unbound". The device's own DEVICE_INFO `isBind` and `oldDevId`
   (bytes 5, 55-76) decide: if oldDevId non-empty the SDK skips `register` and calls `active` with it; DEVICE_ALREADY_BIND /
   NOT_EXISTS / DEVICE_HAS_RESET_FACTORY handling in Sec 1 step i. A genuinely bound-to-someone-else device needs a factory reset first.
3. **PAIR trailer/marker mismatch**: SDK 5.17.2 `00 01 ... [01 01]` vs your capture `00 05 ... 02 00 01`. Use the capture; fill the 4 verify
   bytes with hexdecode(sign). A wrong layout = device drops the link. Capture a real unbound pairing if possible.
4. **register `mac`** on iOS (Android BT address `address`). Cloud validation unknown. Try DEVICE_INFO `bleMacAddr`, then empty.
5. **Cloud may refuse BLE activation of a Wi-Fi+BLE product** (`relyCloud`, GUEST_NOT_SUPPORT_STRONG_BIND, error inside payload). Not visible offline.
6. Not in supplied jars: `ConnectOpt` level->predicate mapping, `ConnectParam.setLocalKey`, `parseBleDeviceCapability` bit order,
   `ModuleBusiness.queryDev/removeDevice` API names, the MultiModeActivator plugin, Wi-Fi token API. queryDev (step l) probably skippable
   (local cache refresh); removeDevice needed for rollback.
7. DEVICE_INFO offsets > 83 (capability, mac, combosFlag) unverified against a real 4.8 reply; compare with a dump.
8. Flag-11 IV = cloud `random` (fixed). Assert it is 16 bytes (SDK has no handling).
9. DEVICE_INFO flag byte bit1 `v4NeedAuth` adds four cloud calls + codes 21-23 (Sec 9); check byte 4 of the fan's reply first.
10. Reply decryption [C]: `qqdqqpd`/`Ret.parse`: key = getSecretKey(raw[0]) by the received flag, IV = raw[1..16] from the frame. Flag 12/15
    keys need srand, which is only available after the flag-11/14 DEVICE_INFO reply is parsed (true in the flow).

---

## PlugPlay spec for deviceType 404 (implementable)

Sources (jx-hw = thingsmart-hardware, package `com.thingclips.sdk.hardware`; jx-ble as above):
`qpqddpb` MultiModeActivatorManager, `pppbppp` AbsMultiModeActivator, `qdddbpp` BleWiFiActivator, `pdpbbqb` PlugPlayActivator,
`pdqdbdd` OptimizationBleWifiActivator, `dqdbbqp` BWBleActivator, `qqqpdpb` ConfigBusiness (cloud), `dqqbdqb` Constant.
BLE side: `bluetooth/qqqbbbd` (`bpbbqdb` = preConnect, `sendChannel`, `revChannel`), `qbqbqbb` (P4 delegate: `pairDevice`,
`fetchWifiDevInfoRet`, `sendActivatedInfo`), `bpddddq` Packer, `bdpqbdd` SendDataToDeviceHelper, `ble/core/packet/bean/WiFiDevInfoRep`.

### 0. CORRECTIONS to the sections above (read first)

1. **The 404 PlugPlay "BLE active" path is NOT Mechanism A.** The phone never calls `thing.m.device.register` / `thing.m.device.active`
   and never sends real keys in PAIR. It uses **connectType 2** (`qqqbbbd.bpbbqdb`, PAIR with all-zero keys, flags 11/12), then two
   Wi-Fi-combo commands: **code 26 FETCH_WIFI_INFO** (read device facts) and **code 27 SEND_DEV_ACTIVATE_INFO** (deliver the keys),
   with ONE cloud activation call, **`thing.m.dm.device.active` 1.0**, in between. [C `pppbppp.bdpdqbp(Map)` -> `pdpbbqb.dqdpbbd`
   -> `pppbppp.pdqppqb(Object)` -> `bppdpdq(Object)`]
2. The "MultiModeActivator plugin not in supplied input" gap is closed: it is `thingsmart-hardware` (jx-hw). The PnP BLE fallback exists.
3. `mac` is NOT a field of `dm.device.active`, so the iOS "no BLE MAC" risk (#4) does not apply to this path. `auth.key.get` takes `uuid`
   for this fan (flag 32 clear). [C]
4. Wi-Fi provisioning is a separate, later phase (`startWifiEnable`); the device is bound and keyed before it. [C]

### 1. Where `bleActive` comes from (Q1)

- `bleActive` is a plain field of `MultiModeActivatorBean`, read only in `qpqddpb.bdpdqbp(int deviceType, boolean z)` (createActivatorByType).
  For 404/405/304/305: `z==false` -> BleWiFiActivator (`qdddbpp`, Wi-Fi + token); `z==true` AND `!isPlugPlayLocalActivatorFreeze()` AND
  `isSupportPlugPlay()` -> PlugPlayActivator (`pdpbbqb`). [C]
- The only writer visible is `dqdbbqp.bdpdqbp(ScanDeviceBean)` (BWBleActivator, the batch/parallel BLE activator): `bean.bleActive = true`,
  `bean.timeout = 60000`, `bean.token = config.getToken()`, `bean.homeId = config.getGid()`. [C] Other callers build the bean in the
  (not supplied) api jar; default presumably false. [I]
- It is a **caller decision**, not an advert bit, not a DEVICE_INFO field, not a cloud product config. The inputs that feed it
  indirectly: `isPlugPlayLocalActivatorFreeze` (cloud-pushed kill switch) and `isSupportPlugPlay` (app/server config) - classes
  `ThingSmartNetWork` NOT in the jars. [?]
- Device-side eligibility is what flagbyte 0xA8 gives: deviceType 404 requires flagbyte b3 (plugPlay, 0x08) set and b4 (0x10) clear (Sec 7). [C]
  DEVICE_INFO flag-byte b5 `plugPlayFlag` is copied into `ControllerBean.plugPlayFlag` but read by nothing in these jars. [C]
- **For us: evaluate nothing.** We implement the BLE-active path unconditionally for 404/405 (our own mode, equals `bleActive==true`).
  Only DEVICE_INFO/`dm.device.active` replies can still refuse (see unknowns).

### 2. PlugPlay structure (Q2)

`pdpbbqb extends qdddbpp extends pppbppp`. Modes, selected at call time:

| entry | what it does | Wi-Fi? |
|---|---|---|
| `startActivator` (ssid given, `pqpbdqq=false`) `pdpbbqb.pdqppqb(bean,l)` | "WifiBlePlus": preConnect, then plain `qdddbpp.bdpdqbp(Map)` = send token+ssid+pwd (code 33 `1001` / PSK `1006`), device goes to the cloud itself; timers 1004 (total) and 1003 (phase1, 60 s) | yes, first |
| ... fallback inside the same flow | `pdpbbqb.bdpdqbp(int status)` (Wi-Fi error status from device, if `autoPlugPlay()`) or event 1003 -> `qqdbbpp()` (no device found via token poll, `autoPlugPlay()`) -> **`dqdpbbd()` = activateByBle** | falls back to BLE |
| **`startBleActivator` (`pqpbdqq=true`)** | preConnect -> **`dqdpbbd()` activateByBle** immediately. No ssid/token Wi-Fi send at all. This is the path we implement | **no** |
| `startWifiEnable(devId, ssid, pwd, timeout)` | PHASE 2, separate API, device must already be bound: `thing.m.env.get` 1.0 -> `sendChannel 1002` (code 28; or 1007 PSK) with `{ssid,pwd,env(secket),region[,reg]}`, waits MQTT retain msg protocol 1 for devId + `getDevice` `wifiEnableState==2` | yes, optional, later |
| `pdqdbdd` "Optimization PlugPlay" | UI variant of the Wi-Fi path: connects first, `queryWifiListForDeviceScan`/`queryActiveStatus` (device scans SSIDs), then `startOptimizationActivator` needs a non-empty ssid and runs `qdddbpp.dpdqppp` (Wi-Fi activation). Not usable offline. | yes |

Answers: BLE activation (register-equivalent + key delivery) runs FIRST and alone in `startBleActivator`. Wi-Fi is a separate API call after
success; skipping it or failing it never touches the binding (`startWifiEnable` failure paths call `bppdpdq(error)` only; no removeDevice). [C]
The fan can therefore end as "bound, offline on cloud, controllable over BLE". `aftermath`: the device's own Wi-Fi state stays unprovisioned.

### 3. Exact flow, fresh connect -> bound + keys delivered (Q3)

Phone-only; internet = phone cellular. `S11` = key11 session, `S12` = key12 session (flag 12). All BLE payloads below are the **inner**
message payload; message framing/CRC/fragmentation is unchanged from our `TuyaBLEMessageCodec` / `TuyaBLEWire`.

| # | side | step | detail | tag |
|---|---|---|---|---|
| 0 | cloud | token | `s.m.gw.token.create` 1.0 (2.0 adds optional `options`), gid=homeId (query `gid`), post `{timeZone, [productKey]}` -> `ActiveTokenBean{token,...}`. `qqqpdpb.pdqppqb(long gid,String productKey,..)`. Host app normally obtains it; BWBleActivator gets it from config. | [C] API+fields, [?] 1.0 vs 2.0 and timeZone format |
| 1 | BLE | GATT connect FD50, MTU | as today | [C] |
| 2 | cloud | key11 | `m.thing.device.auth.key.get` 3.0 `{uuid:<advert uuid>, mac:""}` -> `encryptedAuthKey`, `random` (`qqqbbbd.pbddddb`, flag-32 test) | [C] |
| 3 | BLE | DEVICE_INFO req | code 0, flag **11**, key=hexdecode(encryptedAuthKey), IV=hexdecode(random) (fixed IV, still sent in frame), payload=BE16(MTU-3 or our 243), header marker as today | [C] |
| 4 | BLE | DEVICE_INFO rep | parse Sec 3 table: `srand`=[6..11], `authKey`=[14..45], flag byte[4], flag2[54], devId[55..76] (ignored for 404), capability[85..87]. If flag b1 `v4NeedAuth` AND b3 `v4NeedServerAuth` (type 2) -> cert flow Sec 9 (codes 21-23 + 4 cloud calls); else straight on | [C] (type-2 gate `qbqbqbb.continueConfig`) |
| 5 | BLE | PAIR req | code 1, flag **12**, key=md5(key11 \|\| srand), payload Sec 3.1. All-zero key fields. | [C] layout / [I] marker+trailer for fw 4.8 |
| 6 | BLE | PAIR rep | byte0 in {0,2} ok. Then, ONLY if capability bit 4: expand-info exchange (`bppbpqq`/`pqdbppq`, code unknown) before "connected". | [C] |
| 7 | BLE | FETCH_WIFI_INFO | code **26**, empty payload, flag 12 (`getWifiActivatorFlag()`=12 unbound). Reply -> Sec 3.2 | [C] |
| 8 | cloud | activate | `thing.m.dm.device.active` 1.0, session, NO gid. Body Sec 3.3. -> `ActiveDmDeviceBean` | [C] |
| 8a | cloud | meta (conditional) | if advert flag 512 (fc1 b2; fan 0x0C => yes): `thing.m.device.meta.save` 1.0 `{devId, metas:"{\"btScyChannel\":\"{\\\"enable\\\":1,\\\"version\\\":\\\"1.0\\\"}\"}"}` (metas is a JSON string whose value is itself a JSON string). Failure aborts (207012), no cleanup | [C] `pppbppp.pdqppqb(ActiveDmDeviceBean)` |
| 8b | cloud | branch | if `relyCloud` -> error 207036 `ConfigErrorBean`, stop. If `resultCode=="WIFI_ACTIVE"` -> skip step 9, go to 10 (device already activated through Wi-Fi). Else (`BLE_ACTIVE`) -> 9 | [C] |
| 9 | BLE | local key update | `updateControllerBean(loginKey=localKey, secretKey=secKey)` (no devId, `deviceBound=false`) = prepare keys 14/15 locally BEFORE sending | [C] `pppbppp.bppdpdq(Object)` |
| 9 | BLE | SEND_DEV_ACTIVATE_INFO | code **27**, flag 12, fragmented per Sec 3.4 | [C] |
| 10 | cloud | fetch device | `getDevice(homeId or -1, devId)` = our `thing.m.device.get` 4.1 (+ device list for homeId). Error 207029, no cleanup. | [C] `pppbppp.bdpdqbp(Object)` |
| 11 | BLE | switch session | `updateControllerBean(devId, name, loginKey=cloud localKey, secretKey=cloud secKey or ActiveDm secKey, deviceBound=true)`; if secKey empty ask `m.thing.device.keys.get.create` 1.0 `{devId}`. `qqqbbbd.updateControllerBean` switches ConnectOpt type 2 -> 0 (`updatePreConnectToNormal(0)`), i.e. flags 14/15, key=md5(localKey+secKey[+srand]) = our existing `TuyaBLEKeys(.v2)` | [C] |

No time-sync, no `versions.update`, no other command is part of this path in jx-hw/jx-ble type-2 code. Post-bind chores (time answer,
status, `publishSystemTime`) happen on the normal session afterwards. [C for absence in this path, I that firmware does not require them]

#### 3.1 PAIR payload for connectType 2 (V2), `qbqbqbb.pairDevice` [C]

```
uuid16   bqbqqqd(connectParam.uuid)  16 B; our fan: 16-char ASCII uuid as is (same bytes as our bound pair)
loginKey 6 x 00
devId    22 x 00
beacon   00                      (type 2 never has beaconKey)
01                               <- SDK 5.17.2 marker.  Smart Life 4.8 capture uses 05 here
localKey 16 x 00
secKey   16 x 00
verify   4  x 00
(no 01 01 trailer in the type-2 branch in 5.17.2; the capture trailer for bound pair is 02 00 01)
```
Best guess for fw 4.8 [I]: capture-style `uuid16 + 6x00 + 22x00 + 00 05 + 16x00 + 16x00 + 00 00 00 00 + 02 00 01`; fall back to the 5.17.2
literal above (`00 01 ... verify`, no trailer) if the link drops. Unknown #2.

#### 3.2 FETCH_WIFI_INFO reply (code 26), `WiFiDevInfoRep.parseRep`, offsets in decrypted payload [C]

| off | len | field | cloud use |
|---|---|---|---|
| 0 | 1 | version | - |
| 1-2 | 2 | protocolVer major,minor -> "x.y" | `protocolVer` |
| 3-6 | 4 | devAttribute (u32 BE) | `devAttribute` |
| 7-8 | 2 | baselineVer "x.y" | `baselineVer` |
| 9-11 | 3 | softVer "a.b.c" | `softVer` |
| 12-14 | 3 | cadVer "a.b.c" | `cadVer` |
| 15-17 | 3 | cdVer "a.b.c" | `cdVer` |
| 18-20 | 3 | modulesSoftVer "a.b.c" | `modules[0].softVer` |
| 21 | 1 | modulesOtaChannel | `modules[0].otaChannel` |
| 22 | 1 | modulesOnline (==1) | `modules[0].online` |
| 23 | 1 | optionsIsFK (==1) | `options.isFK` |
| 24 | 1 | optionsOtaChannel | `options.otaChannel` |
| 25 | 1 | needSchema (bit0) | `options.ignoreSchema=true` if 0; also decides `schema`/`schemaId` in code 27 |
| 26-27 | 2 | packetMaxSize (u16 BE) | code-27 sub-packet size |
| 28-33 | 6 | hid (hex) | - |
| 34-49 | 16 | productKey (ASCII, expect `lb9da3os0ihifq7u`) | `productKey` |
| 50-65 | 16 | productKeyStr | `firmwareKey` |
| 66-87 | 22 | devId (ASCII, NUL padded; no trimming in SDK `new String`) | `devId` ("" if empty) |
| 88 | 1 | uuidLen n | - |
| 89.. | n | uuid | `uuid` |
| next | 1+m | optionsUdf (len m) | `options.udf` |
| next | 1+k | optionsCommunicatePriority bytes (only used for 405/305) | `options.communicatePriority` "a\|b" |

#### 3.3 `thing.m.dm.device.active` 1.0 post fields (`pppbppp.pdqppqb(Object)`, `qqqpdpb.bdpdqbp(Map,..)`) [C]

| field | type | value / derivation |
|---|---|---|
| `uuid` | str | code-26 uuid |
| `devId` | str | code-26 devId, "" when blank (trim NUL) |
| `encryptedAuthKey` | str | DEVICE_INFO authKey: pv>=3.3 -> first 32 chars of the 64-char hex of bytes [14..45]; else `md5AsBase64For16(authKey)` (`qqqbbbd$bppdpdq`) |
| `productKey` | str | code-26 productKey |
| `softVer`,`protocolVer`,`baselineVer`,`cadVer`,`cdVer` | str | code-26 version strings |
| `token` | str | activation token `substring(2,10)` when length>=10 else whole token |
| `firmwareKey` | str | code-26 productKeyStr |
| `devAttribute` | int | code-26 u32 |
| `options` | str (JSON text) | `{"ignoreSchema":true (only if !needSchema),"isFK":b,"otaChannel":n,"udf":s}`; 404 adds nothing; 405/305 add `"communicatePriority":"a\|b"` and `"share":bool` |
| `modules` | str (JSON text) | `[{"softVer":"a.b.c","otaChannel":n,"online":b}]` |

Not sent: `mac`, `pv`, `sv`, `ability`, `timeZone`, `gid`/homeId (home is implied by the token). Response `ActiveDmDeviceBean`
(class not in jars; fields as consumed): `devId, localKey, secKey, schema, schemaId, capability(int), resetFactory(bool), stdTimeZone,
timeZone, dstIntervals, resultCode, relyCloud, errorCode, errorMsg, iconUrl, name`.

#### 3.4 SEND_DEV_ACTIVATE_INFO (code 27) payload and framing [C `pppbppp.bppdpdq`, `pbpdbqp.qddqppb`, `bdpqbdd`, `bpddddq`]

JSON object `J` (fastjson compact UTF-8, no trailing NUL, any key order):
```
{"schema":<str>,"schemaId":<str>   // ONLY if code-26 needSchema==1
,"devId":<str>,"capability":<int>,"resetFactory":<bool>,"secKey":<str>
,"stdTimeZone":<str>,"timeZone":<str>,"dstIntervals":<as cloud sent>,"localKey":<str>
,"packetMaxSize":<int>}            // used for chunking then REMOVED from J before encoding
```
`packetMaxSize` = code-26 value (also put by `pdqppqb(Object)` into the per-session cache). `secKey`/`localKey` are the cloud ASCII
strings (16 B each), the same strings later used in key14/15.

Chunking, `S = max(packetMaxSize, 20)`, `T = len(J)`:
- chunk k payload = `varint(k)` || (k==0 ? `varint(T)` || `0x20` : empty) || `J[off ..< off + S - headerLen]`, varint = our `TuyaBLEWire.packVarint`.
  (`0x20` = `2 << 4`, "version 2" nibble of `bpddddq`.) Each chunk is one code-27 message under flag 12, seq++, normal fragmentation.
- reply payload byte0: `0` done, `1` send next chunk, `2` chunk error (205226), `3` unknown error (205227). Per-chunk wait 10 s (handler 107).
  Success = status 0 (after the last chunk). [C]
- For a typical J (~250-400 B incl. schema) with packetMaxSize in the 100s this is 1-4 chunks.

### 4. Values we must supply on iOS (Q4)

| value | source | note |
|---|---|---|
| uuid | advert decode (existing `TuyaBLEAdvertDecoder`) | goes to auth.key.get; code-26 uuid should equal it |
| mac | NOT needed (`dm.device.active` has no mac; `auth.key.get` mac="" for non-flag-32) | [C] |
| productKey | code-26 bytes 34-49 (not the advert productId, though they should match) | [C] |
| pv / sv | not sent here; versions come from code 26 | [C] |
| homeId / gid | `tuya.m.location.list` `groupId` (existing `rawDevices`/`roomMap` code); used only for token creation (query `gid`) and the final `getDevice` | [C] |
| timeZone | only for `s.m.gw.token.create`; Android uses `ThingCommonUtil.getTimeZoneByZZ()` (not in jars). Expect `+08:00` style offset | [?] |
| ability / options | not part of this path (those were register/active). `options` here = Sec 3.3 | [C] |
| token | from step 0 | session required |

### 5. Failure and cleanup (Q5)

| failure point | SDK behaviour | what to do |
|---|---|---|
| before step 8 | nothing in cloud yet | disconnect |
| step 8 `dm.device.active` error | `207012` remote request failure, no cleanup | disconnect |
| step 8a meta.save error | `207012`, **device record not removed** | we remove (below) |
| code 27 send fails / chunk error / timeout | `pdqppqb.onFailure` -> **`removeDevice(devId)`** -> error 207027 | same |
| step 10 `getDevice` error | `207029`, no removal | remove only if code 27 was NOT acked; if acked retry fetch (device already keyed) |
| overall timeout 1004 | `207007` timeout, no removal | remove if code 27 not acked |

`removeDevice` = `newWiFiDeviceInstance(devId).removeDevice` = `qbpppdb.bdpdqbp(devId,false)` -> **`thing.m.device.reset` 3.0**
`{devId, resetFactory:false}`, session required [C `jx-dev` qqdbbpp.removeDevice -> qbpppdb.qddqppb]. Rule for us: any failure after step 8 succeeded
and before code 27 reported status 0 -> call it (best effort, ignore its error). Once code 27 reported 0 never remove: the device holds the
keys; recover by reconnecting with type 0 and the cloud keys instead.

### 6. Mapping to our Swift code (Q6)

Existing, reusable as is:
- `TuyaBLEWire` (`crc16`, `packVarint`, `readVarint`, `fragment`, `TuyaBLEReassembler`), `TuyaBLEMessageCodec.be16/be32/seal/open` bodies,
  `TuyaBLECrypto.md5/cbc`, `TuyaBLETransport.connect/adverts`, `TuyaBLEGATT.select`, `TuyaBLEAdvertDecoder.decode` (`.protocol4(info)`:
  `deviceUUID`, `securityV2Supported`), `TuyaBLEHandshake.deviceInfoPayload`, `TuyaBLEOneShot`, the request/waiter/write-queue machinery
  inside `TuyaBLESession` (`request`, `transmit`, `receive`, `dispatch`).
- Cloud: `TuyaCloudClient.deviceCall(_ TuyaCall)` (session retry), `TuyaCall(action, version:, payload:, extraParams: [("gid", ...)])`,
  home id via `tuya.m.location.list` (`rawDevices`), `thing.m.device.get` 4.1 via `deviceDetailVersion` + `deviceSecKey(deviceId:)`.
  All activation calls are the same shape (`a=<name>`, `v=<ver>`, postData JSON), so no builder change.

Needs changes (new/changed, names are proposals):
1. `TuyaBLEWire`: `securityFlagActivationInfo: UInt8 = 11`, `securityFlagActivationSession: UInt8 = 12`.
2. `TuyaBLECode` (TuyaBLEMessage.swift): `case wifiInfo = 0x001A` (26), `case sendActivatedInfo = 0x001B` (27); optional 0x0015-0x0017 (21-23) for the cert flow.
3. `TuyaBLESecurity`: add `.activation` (login flag 11, session flag 12). `TuyaBLEKeys`: new `init(activationKey: [UInt8], fixedIV: [UInt8])`; `login = key11`;
   `deriveSession` -> `md5(key11 + srand)`. `seal`: for `.deviceInfo` under `.activation` use the fixed IV instead of `iv`; `open` must accept flags 11/12.
   (Today `seal/open` only know `keys.security.loginFlag/sessionFlag` and `TuyaBLEKeys.material(credentials,...)`, which needs `TuyaBLECredentials`; the activation keys need no credentials.)
4. `TuyaBLEDeviceInfo` (TuyaBLEMessage.swift): add `authKey: [UInt8]` (14..<46), `flagByte` (4), `flag2` (54), `devId` (55..<77), `capability` (85..<88) with length guards; keep `srand`.
5. `TuyaBLERequests`: `static func activationPairPayload(uuid: String, variant: TuyaBLEActivationPairVariant) -> [UInt8]` (Sec 3.1).
6. New `TuyaBLE/TuyaBLEActivation.swift`:
   - `struct TuyaBLEWifiDevInfo { init(payload:) throws }` (Sec 3.2, bounds-checked, NUL-trimmed strings).
   - `enum TuyaBLEActivationChunker { static func chunks(json: [UInt8], packetMaxSize: Int) -> [[UInt8]] }` (Sec 3.4, pure, unit-testable).
   - `protocol TuyaBLEActivationCloud: Sendable { func authKey(uuid:) async throws -> (key: String, iv: String); func createToken(homeId:) async throws -> String; func activate(_ body: [String: Any]) async throws -> TuyaActivationResult; func saveMeta(devId:metas:) async throws; func fetchDevice(devId:) async throws -> (localKey: String, secKey: String?); func remove(devId:) async throws }`
   - `actor TuyaBLEActivator { static func activate(peripheralID:, advert: TuyaBLEProtocol4Advert, homeId: Int64, cloud: TuyaBLEActivationCloud, transport: TuyaBLETransport, config: TuyaBLEConfig) async throws -> TuyaBLECredentials }` returning the credentials (deviceID, localKey, uuid, secKey) so the existing `TuyaBLESession.connect(credentials:...)` takes over on flags 14/15 (it already does everything for the bound session).
   - A session class for flags 11/12: easiest is to generalize `TuyaBLESession.login()` into a `Mode` (`.bound(credentials)` / `.activation(keys)`), or a thin sibling actor reusing the same private request/receive code (extract `request/transmit/receive` into a shared base). `TuyaBLESession.connect` currently requires `credentials.isUsable` and `.deviceNotBound` throws on `!info.bound`; the activation entry must skip both and invert (`info.bound == true` and `devId` blank/non-blank both legal for 404; see unknown 6).
7. `TuyaCloudClient+Activation.swift` (extension of the actor, uses internal `deviceCall`):
   - `bleAuthKey(uuid:)`: `TuyaCall("m.thing.device.auth.key.get", version: "3.0", payload: ["uuid": .string(u), "mac": .string("")])`
   - `activationToken(homeId:productKey:)`: `TuyaCall("s.m.gw.token.create", version: "1.0", payload: ["timeZone": ..., "productKey"?: ...], extraParams: [("gid", .int(homeId))])`
   - `activateDM(_ payload: TuyaJSON)`: `TuyaCall("thing.m.dm.device.active", version: "1.0", payload: ...)`
   - `saveDeviceMeta(devId:metas:)`: `TuyaCall("thing.m.device.meta.save", version: "1.0", ...)`
   - `removeDevice(devId:)`: `TuyaCall("thing.m.device.reset", version: "3.0", payload: ["devId": .string(id), "resetFactory": .bool(false)])`
   - `deviceKeys(deviceId:)`: `TuyaCall("m.thing.device.keys.get.create", version: "1.0", ...)` fallback; `thing.m.device.get` 4.1 already returns `secKey`.
8. Config: API names/versions, `token.substring(2,10)` offsets, 20-byte chunk floor, 10 s chunk timeout and 60 s total timeout must come from `TuyaCloudConfig`/`TuyaBLEConfig`, not literals (no-hardcode rule).

### 7. Required vs optional

| step | required? | why |
|---|---|---|
| 0 token | **required** | `dm.device.active` needs it (it is how the cloud ties the device to the home) |
| 2-3 key11 + DEVICE_INFO flag 11 | required | only way to get `srand`, authKey |
| 4 cert flow (codes 21-23) | only if flag b1 and b3 set | else skipped |
| 5-6 PAIR (zero keys) | required | opens flag-12 session; reply 0/2 |
| 6 expand-info | only if capability bit 4 | SDK does it before declaring connected |
| 7 code 26 | required | source of every `dm.device.active` field |
| 8 `dm.device.active` | required | creates the device record and issues localKey/secKey |
| 8a meta.save | required when advert flag 512 (the fan) per SDK; effect on binding unknown | SDK aborts on its failure |
| 9 code 27 | required unless `resultCode=="WIFI_ACTIVE"` | delivers keys |
| 10-11 fetch + switch to 14/15 | required for our app (we need localKey/secKey anyway) | |
| Wi-Fi enable / `env.get` / MQTT wait | **optional, skip** | separate phase |
| time sync, versions.update | not in this path | |

### 8. Remaining unknowns only a live test can settle

1. Whether the fan's `dm.device.active` answer is `BLE_ACTIVE` (needs code 27) or `WIFI_ACTIVE`/`relyCloud` (cloud refuses phone-only; then the product requires Wi-Fi and BLE-only is impossible).
2. PAIR type-2 bytes on fw 4.8: marker `01` vs `05` and trailer (none vs `02 00 01`); a wrong layout drops the link (reply never arrives).
3. Exact DEVICE_INFO bytes: flag-byte b1/b3 (cert flow needed?), capability bit 4 expand-info (needed? which code?), value of `isBind` and `devId` for a factory-reset 404 fan.
4. Real code-26 reply: devId contents when unbound (NULs vs empty), `packetMaxSize`, `needSchema`, communicatePriority presence.
5. `s.m.gw.token.create` version (1.0 vs 2.0), timeZone string format, token length (is `substring(2,10)` right), whether the Smart Life account needs `productKey`.
6. Whether `ActiveDmDeviceBean` field types match what the device parses (`schema`, `dstIntervals` as string vs array; `capability`/`resetFactory` types) - copy the cloud JSON verbatim, re-serialise only the chosen keys.
7. Whether the device switches to flags 14/15 immediately on code-27 status 0, or after a disconnect; and whether our existing flag-14 DEVICE_INFO login then works (needs `localKey+secKey`, exactly as in `TuyaBLEKeys(.v2)`).
8. `meta.save` (`btScyChannel`) necessity and ordering; and whether `thing.m.device.reset` 3.0 `resetFactory:false` fully removes a half-created record.
9. `isSupportPlugPlay`/freeze server config: if the cloud treats the product as non-PnP the activation call may be rejected.
10. Timing: per-chunk 10 s and 60 s total are SDK values, not proven on this firmware.

## 11. Wi-Fi enable over BLE for a bound device (startWifiEnable)

Static trace of SDK 5.17.2 (jadx). Paths are relative to the SDK root; `HW` = `jx-hw/sources/com/thingclips/sdk/hardware`,
`BLE` = `jx-ble/sources/com/thingclips/sdk/bluetooth`, `DEV` = `jx-dev/sources/com/thingclips/sdk/device`. `[C]` confirmed in code, `[I]` inferred, `[?]` class not in the jars.
Entry: `HW/pdpbbqb.java:234` `PlugPlayActivator.startWifiEnable(bean{devId, ssid, pwd, timeout})`.

### 11.1 Flow (what the SDK does, in order)

| # | step | cite |
|---|---|---|
| 1 | Guards: ssid non-empty, devId non-empty, timeout > 0; `uuid` is read from the device cache (`getDev(devId).uuid`), so the device must already be in the home cache | `pdpbbqb.java:234-262` [C] |
| 2 | Arms timer event **1010** with `bean.timeout`, and registers an MQTT *retain* listener | `pdpbbqb.java:263-264` [C] |
| 3 | **No preConnect / connect is issued.** `startWifiEnable` assumes the BLE controller for `uuid` is already connected and logged in (contrast `startBleActivator`, which preConnects). The only connection check is in the 1007 path (`transferDataApp2Device` needs phy status 2) | `pdpbbqb.java:234-266` vs `:215-224`; `BLE/pbpdbqp.java:834-841` [C] |
| 4 | Cloud `thing.m.env.get` 1.0 (session required, **no params, no gid**), result -> `EnvBean` | `HW/qqqpdpb.java:48,195-199` [C] |
| 5 | On success: `getDeviceSecurityFlag(uuid)`; false -> send now; true -> first `thing.m.device.security.config` 1.0 (see 11.4), then send | `pdpbbqb.java:143-148, 347-351` [C] |
| 6 | Registers `OnBleMultiModeDevStatusListener`, builds the map, `sendChannel(uuid, 1002 \| 1007, map)` | `pdpbbqb.java:440-470` [C] |
| 7 | Success = MQTT retain msg with `protocol==1` and `dataId==devId` -> cloud `getDevice` -> `getWifiEnableState()==2`; else error 207007. Timer 1010 runs the same check once at the timeout (a getDevice error there = 207007) | `pdpbbqb.java:42,110-115,426-428` [C] |

### 11.2 The 1002 map (answers Q1)

`pdpbbqb.java:450-453` builds, then `BLE/pbpdbqp.java:1214-1253` re-validates and **copies exactly four keys**:

| JSON key | value | const |
|---|---|---|
| `ssid` | Wi-Fi SSID | `HW/dqqbdqb.java:54` `pbpdbqp.bdpdqbp` [C] |
| `pwd` | Wi-Fi password | `dqqbdqb.java:55` / `BLE/pbpdbqp.java:91` [C] |
| `env` | `EnvBean.getSecket()` (a string) | `dqqbdqb.java:59` / `BLE/pbpdbqp.java:95` [C] |
| `region` | `ThingSmartNetWork.getRegion()` | `dqqbdqb.java:58` / `BLE/pbpdbqp.java:94` [C] |

- All four must be non-null or the SDK returns 205202 PARAM_ERROR (`pbpdbqp.java:1219-1245`) [C]. An empty password is "" and still passes; a null `region` or `secket` does not.
- `EnvBean` is `[?]` (not in the jars). Only `getSecket()` is used. `secket` is the spelling in the SDK getter; presumably the JSON field of the `env.get` result, the same kind of secret the pairing token uses (`region + token + secret` is how the Wi-Fi activator forms its token string, e.g. `HW/qpppqdb.java:158`) [I]. Treat as: call `thing.m.env.get` 1.0, take the one string field the SDK calls `secket`, pass it verbatim as `env`. The exact JSON field name must be read from a live response.
- `ThingSmartNetWork` is `[?]`. `getRegion()` is the same value that is prepended to the activation token in every Wi-Fi activator (`HW/pdqppqb.java:335,396`, `HW/dpdbddb.java:272`), i.e. the 2-letter data-centre code that prefixes a Tuya pairing token (`AY` China, `AZ` US-West, `UE` US-East, `EU`/`WE` Europe, `IN` India...) [I, from public Tuya token format]. Best source for us: the first 2 chars of a token from `s.m.gw.token.create` (Sec 5), which our app already calls for activation (same account/region).
- `packetMaxSize` is NOT in this map (it is only a cmd-27 concept; `pdbbqdp` const `BLE/pbpdbqp.java:96`).

### 11.3 sendChannel 1002 on the wire (answers Q3)

`BLE/qqqbbbd.java:1600-1606` -> `:1911` -> `BLE/pbpdbqp.java:1176-1180` (`pppbppp`) -> `BLE/qbqbqbb.java:2098-2101` `sendWifiInfo` [C]:

| item | value |
|---|---|
| command code | **28 (0x1C)**, request sn from the normal counter [C `qbqbqbb.java:2100` `.bppdpdq(28)`] |
| payload | `JSON.toJSONString(Map<String,String>{ssid,pwd,region,env})` UTF-8 `+ 0x00` (one trailing NUL byte) [C] |
| key order | fastjson on a `HashMap`: by my hash computation `pwd, region, env, ssid` (bucket order). The firmware must parse JSON, so order should not matter [I] |
| flag / key | `getSessionFlag()` = **15** when `isNewSecurity \|\| isSecurityNeedUpdate` (our protocol-4 device), else 5 [C `BLE/dpdbqdp.java:1289-1291`]. Key = `getSecretKey(15)` = md5(localKeyComplete+secKey \|\| srand), exactly our existing bound session (Sec 2). NOT the "wifi activator flag" (12 unbound / 15 bound) that cmds 26/27/33 use (`dpdbqdp.java:1293-1298`); for a bound v2 device the two coincide at 15 [C] |
| fragmentation | **None at the app level**: the whole payload is one logical frame (`qddqppb(len)`); only the low-level BLE MTU split (`setGattMtu`, `qbqbqbb.java:2125`) applies. No sub-packet header, no `packetMaxSize` use for cmd 28 [C]. Our existing encoder for a single large frame is sufficient |
| reply | Reps class `SendWiFiInfoRep extends SimpleRep`: `status = (payload[0]==0)`. The SDK only **logs** it (`qbqbqbb.java:907-912`) and does not gate on it; `sendChannel` reports success when the write-command completes (`qbqbqbb.java:486-493`) [C]. So "byte0 == 0" is the only documented ack meaning; a non-zero byte is not surfaced as an error by the SDK [C], what the firmware sends is [?] |

Resulting plaintext inner body: `{"pwd":"...","region":"..","env":"..","ssid":".."}` followed by `00`, code 28, no sub-packet prefix.

### 11.4 The PSK variant: 1007 (answers Q4 and coordinator (a))

| question | answer |
|---|---|
| What makes `getDeviceSecurityFlag` true? | `slFlag` = **DEVICE_INFO `deviceCapability` bit 8** (`ThingBleUtil.parseBleDeviceCapability(cap, 8)`), set in `BLE/qbqbqbb.java:714-718`; the same bit gates the `securityLevel` field in the DEVICE_INFO reply (`ble/core/packet/bean/DeviceInfoRep.java:255-260`, our Sec 3 row "if capability bit 8"). [C] |
| Is it `btScyChannel.enable==1`? | **No.** `btScyChannel` is the meta flag for the v2 key scheme (`secKey`, flags 14/15; `BLE/qqqbbbd.java:2418-2419`, our Sec 5/step 8a). Unrelated to `slFlag`. [C] |
| Does our device have bit 8? | Live meta `bluetoothCapability":"080120"` = 0x080120. If `parseBleDeviceCapability` tests `(cap >> bit) & 1` (the function is `[?]`, not in the jars), the set bits are 5, 8 and 19: **bit 8 is set -> PSK path (1007) is expected**, and bit 19 (struct DP, used at `qbqbqbb.java:712`) agrees with the same numbering. Confirm with the live DEVICE_INFO: `securityLevel` present (1+n bytes after `packetMaxSize`) [I] |
| Security-config call | `thing.m.device.security.config` 1.0, session required, post data `{"securityLevel": <int from DEVICE_INFO>}`, result parsed as a plain `String` (`HW/qqqpdpb.java:52,324-329`; `HW/pppbppp.java:878-880`) [C] |
| Level source | `getDeviceSecurityLevel(uuid)` = `securityLevel` int parsed from DEVICE_INFO (`qbqbqbb.java:2414-2417`, `DeviceInfoRep.java:66-74`; `pdpbbqb.java:347-349`) [C] |
| What does the config string look like? | `[?]` The SDK does `JSONObject.parseObject(str)`; empty/non-JSON -> `{}` (`pdpbbqb.java:455-467`). Content is opaque to the SDK and is nested under the key `reg` (`dqqbdqb.java:72` const named `pqpbpqd`) as a JSON **object**. Must be read from a live response |
| Error | config call failure -> 207019 "get device PSK security config error" (`pdpbbqb.java:153-157`, `pqdqqbd.java:28,60`) [C] |
| 1007 map | `{"ssid","pwd","env","region","reg":{...cloud json...}}` (all five; this path does not go through the 4-key validator) [C `pdpbbqb.java:450-467`] |
| 1007 transport | **Not code 28.** `BLE/pbpdbqp.java:1349-1370`: bytes = `00 02` (subCmd for 1007; `00 01` is 1006) `+ JSON.toJSONString(map)` UTF-8 (no trailing NUL), sent via `transferDataApp2Device` = the **app->device data channel, code 0x801B (32795)**, flag `getSessionFlag()` (15), `BLE/pbpdbqp.java:850-868`, `BLE/dpdbqdp.java:1244-1272` [C] |
| 1007 framing | inner data = `[flag2][00 02][json]`, `flag2` = `00 00` if `len(00 02 + json) <= packetMaxSize` else `00 03` (`pbpdbqp.java:855-863`). Unfragmented: one frame `0x801B`, payload `flag2 + data`. Fragmented: Packer `bpddddq.bdpdqbp(type=2, data, len, packetMaxSize-2)` (`dpdbqdp.java:1252`, `BLE/bpddddq.java`): each sub-packet = varint(index, 7-bit groups, 0x80 = continue) [+ on index 0: varint(total len) + byte `0x20`] + chunk, each frame carries `flag2` in front. Device reply `SendAppDataRep`: `flag(2) + status`; status 0 done, 1 send next, 2 sub-package error, other unknown (`qbqbqbb.java:1349-1362`; `SendAppDataRep.java`) [C] |
| Where do status/result come from? | Same 0x801F notifications and cloud check as 1002 (11.5) |

### 11.5 Progress / result (answers Q5 and coordinator (b))

BLE progress (optional, not required for success):

- Device -> app notification, code **0x801F (32799)**, subcode **4**, payload JSON `{"type":int,"stage":int,"status":int}`; only `type==0` is forwarded (`ble/core/protocol/recevier/ActivateStatusReceiver.java:31-80`). The receiver is installed by the controller at construction (`BLE/pbpdbqp.java:1013`), the app only needs the connection up [C].
- `DeviceActivatorStatus.typeValue` is computed inside the `[?]` api class from `stage`/`result`; the SDK listener maps `typeValue` as follows (`pdpbbqb.java:131-171`, error table `HW/pqdqqbd.java`):

| typeValue | meaning (SDK error) | cite |
|---|---|---|
| 0, 9 | ignored (no callback; progress/success marker, meaning `[I]`) | `pdpbbqb.java:131-133` |
| 1 | 207016 data format error | |
| 2 | 207017 router not found | |
| 3 | 207018 wifi password error | |
| 4 | 207019 connect router error | |
| 5 | 207020 DHCP error | |
| 6 | 207021 connect network failed | |
| 7 | 207022 get url error | |
| 8 | 207023 wifi active error | |
| other | 207013 failed to connect to the internet | |

A BLE status of success never finishes the SDK flow: it only ends on the cloud check below. The `stage`/`status` JSON integers behind `typeValue` are `[?]`; log them raw on the first live run.

Cloud-side success (the real result):

- `getDevice` = cloud call **`thing.m.device.get` 4.1** `{devId}` (+ `thing.m.device.ext.prop.batch.get`, run in one batch) (`DEV/bqpdbqq.java:936-955`, `DEV/qpbpqpq.java:233-242,299-303`) [C].
- `DeviceBean.wifiEnableState` is **not a field of the response**; it is derived from `meta.wifiEnable` of that response (`DEV/dpqqbqd.java:366-375`, `DEV/ppqqqpb.java:238-244`, const `DeviceMeta.META_KEY_WIFI_ENABLE="wifiEnable"`, `DEV/bean/DeviceMeta.java:6`) [C]:

| `meta.wifiEnable` | `wifiEnableState` |
|---|---|
| key absent or not a JSON boolean | 0 |
| `false` | 1 |
| `true` | **2 = success** |

  Our live device returns `wifiEnable:false` -> state 1. Success poll = `thing.m.device.get` 4.1 until `meta.wifiEnable == true`. The MQTT retain message (protocol 1, dataId = devId) is only the trigger to re-query; polling every few seconds up to the timeout is equivalent [C/I].
- Failure/timeouts: the SDK has no explicit "failed" cloud signal; it reports 207007 if the final check sees `wifiEnableState != 2` [C].

### 11.6 Preconditions for our session (Q6)

1. Phone must hold a live, logged-in BLE session to the bound device (DEVICE_INFO under flag 14, PAIR type 0, then session frames under 15). `startWifiEnable` does no connect of its own [C]. A stale/half-open link: 1007 fails fast with 205715 (`pbpdbqp.java:835-838`), 1002 would just time out [C/I].
2. The device must be in the home's cache with `uuid` (we have it); `devId` = cloud devId [C].
3. Cloud session valid for `thing.m.env.get` (and `thing.m.device.security.config` if PSK) [C].
4. No fresh connect is required between key delivery and this command, but the session after PlugPlay activation is the switched type-0 session (Sec 4/8); our existing flag-14 login (open question 7) is the practical gate [I].
5. Do not run it with a second BLE operation in flight: `transferDataApp2Device` rejects overlap with 205124 (`pbpdbqp.java:842-848`); cmd 28 has no such guard [C].
6. Reason SDK listeners are registered before sending (`pdpbbqb.java:446`): the 0x801F notification can arrive immediately; subscribe to notifications first [C].

### 11.7 Implementation recipe

1. `thing.m.env.get` 1.0 -> read the `secket` string. Region = first 2 chars of a `s.m.gw.token.create` token (or the account's data-centre code).
2. If DEVICE_INFO had capability bit 8: `thing.m.device.security.config` 1.0 `{securityLevel}` -> keep the returned JSON object as `reg`; send **1007** (code 0x801B, `00 02 + json`, flag 15). Else send **1002** (code 28, flag 15, 4-key JSON + `00`).
3. Watch 0x801F subcode 4 (log raw), then poll `thing.m.device.get` 4.1 `meta.wifiEnable` until true or timeout (SDK-style total timeout from the caller; the SDK has no default, the caller supplies `bean.timeout`).

### 11.8 Unknowns only a live test can settle

1. Whether `parseBleDeviceCapability(…, 8)` really is true for cap `080120` (decides 1002 vs 1007). Settle with the live DEVICE_INFO: presence and value of `securityLevel`.
2. Exact JSON field name and value format of the `thing.m.env.get` result that `EnvBean.getSecket()` reads, and whether `region` must be the 2-letter token prefix or another string.
3. Content of the `thing.m.device.security.config` result (JSON shape) and whether the firmware requires it to be a nested object.
4. Whether the device acks cmd 28 / 0x801B and with which status byte; whether a non-zero byte means "bad param".
5. Meaning of `stage`/`status` in the 0x801F JSON and of typeValue 0/9 (class `DeviceActivatorStatus` not in the jars).
6. Whether the firmware accepts Wi-Fi credentials for an already-activated device in this session without the hub also having `btScyChannel` session secKey state (should, per 11.3 flags) and how long until `meta.wifiEnable` flips and the MQTT retain fires.
7. Key order / trailing NUL sensitivity of the firmware JSON parser (sent exactly as the SDK does: NUL for 28, none for 0x801B).
8. Whether `getDevice`'s `meta.wifiEnable` is written by the device-side report or by the cloud on first Wi-Fi online; and whether the failed Wi-Fi attempt leaves `wifiEnable:false` (no cloud failure signal).
