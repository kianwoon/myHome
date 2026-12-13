# Why the FD50 fan is silent to the flag-11 DEVICE_INFO

Static cross-read of Tuya Android SDK 5.17.2 (jadx) against `Sources/TuyaBLE/`. Nothing run, no
device/cloud touched. `[C]` = confirmed in SDK bytecode, `[I]` = inferred. SDK package root
`jx-ble/sources/com/thingclips/sdk/`; our code paths cited as `file:line`.

## Executive answer

**Our flag-11 DEVICE_INFO request matches the SDK; nothing in our request construction is the
cause.** The silence is device-side and, most likely, a routing/state problem: the fan still
advertises `isBind` (fc0 `0x4B`, bit3 set — the *same reliable bit* the bound sibling fans set), so
it has never actually been unbound. The SDK **never** sends a flag-11 activation to an advert in
that state: it first calls `thing.m.device.bind.status.get`, and for a stale/orphaned binding it
**resets the device over BLE (code 20) before any activation**. We skip both and drive flag-11 at a
device that is still holding a binding, which does not accept the pre-bind key → no reply.

Everything between GATT connect and the first DEVICE_INFO write that the SDK does, we also do; and
the transport/framing/CRC/fragmentation are already proven by the working bound flag-14 path to a
sibling fan. No confirmed defect exists in `Sources/TuyaBLE/`, so **no speculative code change was
committed.** The decider is cheap and needs no new code: watch the advert while the fan is given a
genuine hardware factory reset — a reset device advertises `0x43` (bit3 clear); if a `0x43` fan then
answers flag 11, cause #1 is confirmed.

---

## What is exonerated (high confidence)

Framing, CRC, fragmentation, GATT char pair, notify-enable, MTU handshake, header marker, capacity —
ruled out two independent ways:

- The bound flag-14 DEVICE_INFO to a sibling fan of the **same product** works over the **same**
  `TuyaBLECentral`/`TuyaBLEWire`/`TuyaBLEMessageCodec`: identical fragment framing, CRC, write type,
  notify path, 20-byte fragments. [given]
- Both header markers (0x40, 0x20) and both capacities (20, 244) were tried live — still silent.
- CRC confirmed identical: SDK `bpdqqdb.bdpdqbp` is CRC-16 init `0xFFFF`, reflected poly `40961`
  (`0xA001`), result big-endian — exactly `TuyaBLEWire.crc16`+`be16` (TuyaBLEWire.swift:58). [C]
- Fragment header identical: SDK `bpddddq.bdpdqbp` first fragment `varint(0)||varint(len)||(i<<4)`,
  later `varint(n)`; X2Request uses `i=2` (marker 0x20). Matches `TuyaBLEWire.fragment`
  (TuyaBLEWire.swift:150). [C]
- Inner frame identical: SDK `ppqdbpp.bdpdqbp(sn,ack,code,data,len)` = `be32(sn) be32(ack) be16(code)
  be16(len) data CRC16`, then `[flag][iv16][AES-128-CBC/NoPadding(zero-padded)]`; the fixed IV **is**
  sent in the frame. Byte-for-byte our `seal` (TuyaBLEMessage.swift). [C]
- Write type / notify enable order: **not read from `TuyaBLECentral.swift` or the SDK GATT layer** —
  exonerated only by the sibling flag-14 path using the identical transport.

## The SDK skips nothing between connect and DEVICE_INFO (Q1) [C]

`dpdbqdp.connectSuccess`: `mGattMTU = negotiatedMTU-3`; for connectType 1/2 with
`isNewSecurity()||isSecurityNeedUpdate()` → `requestNewKey11(...)` then `fetchDeviceInfoRet()`. No
extra MTU request, no plaintext/flag-0 frame, no pre-command, no characteristic read, no bonding, no
different characteristic pair for the unbound/P4 case (FD50 `0001`/`0002` throughout;
`getCharacterNotify()` picks FD50 for deviceType ≥ 400). Notifications are enabled by the connect
builder before any write. Our `openLink()` does the same order (TuyaBLEActivation.swift:306-337). [C]

## Exact first-frame bytes, connectType 1 vs 2 (Q2) [C]

`qbqbqbb.fetchDeviceInfoRet`: for connectType 1/2 with new/updateable security →
`code 0, securityFlag 11, key = hexToBytes(encryptedAuthKey), iv = hexToBytes(random),
payload = be16(mGattMTU), ack_sn 0`. connectType 1 and 2 are identical here (branch is on security
level, not connect type). `getSecretKey12 = md5(key11 || srand)`. Equals our
`TuyaBLEKeys(activationKey:fixedIV:)`+`deriveActivationSession` and our DEVICE_INFO request
(TuyaBLEActivation.swift:334-337, Protocol4.swift:36). **No diff.**

**One real wire difference (probably benign):** the SDK fragments at `gatt_mtu`
(`bbqbbqq.pack` → `bpddddq.bdpdqbp(2, body, len, gatt_mtu)`), where `gatt_mtu = mGattMTU = MTU-3`.
With a negotiated MTU of ~247 the whole ~36-byte DEVICE_INFO body is a **single** write.
`TuyaBLEActivationLink.request` fragments at the default 20 (TuyaBLEActivationLink.swift via
`TuyaBLEWire.fragment`), so we send two writes while announcing capacity 244. Benign in all
likelihood: the flag-14 bound path and the SDK's own unbind both use 20-byte fragments and work. [C]

## The cloud auth.key.get is correct and complete (Q4) [C]

`pdbbqdp.bppdpdq` posts **only** `{uuid, mac}` on `m.thing.device.auth.key.get` 3.0, session
required, no gid/productId/pv/bv. Our `activationAuthKey` posts exactly that
(TuyaCloudClient+Activation.swift:154-162). The key is uuid-keyed; no extra params would change it.
The response can carry `errorCode` (e.g. `DEVICE_ALREADY_BIND`) inside a 200 body — our
`checkErrorCode` throws on it (TuyaCloudClient+Activation.swift:213). The live log shows a valid
16-B key + 16-B IV and **no** errorCode. [C] From that it is reasonable to **infer [I]** the cloud
does not hold a foreign binding for this uuid; the binding that remains is local to the device.
`AuthKeyBean` also carries `resetKey`, which we do not capture (see Q5). [C]

## Why a bound P4/Security-V2 device matters, and the limit of the "silent" inference (Q3)

- The advert `isBind` bit is **reliable**, not stale: the bound siblings set it correctly, and a
  factory-reset device advertises it clear (`0x43`). The target fan's `0x4B` is the best evidence
  that it still holds a binding; "fast blink" is almost certainly Wi-Fi EZ mode, not a BLE unbind.
- SDK config scanner (`ble/core/manager/bdpdqbp.java`): an `isBind` advert is **not** surfaced to
  the activator — `pbbppqb()` routes it to `ResetDeviceManager.checkDeviceForReset(bean, cb)`; only
  a `!isBind` advert goes straight to `qddqppb()` (addable). [C] So in the real app our fan never
  reaches the flag-11 activator untouched.
- **Counter-evidence to a blanket "bound ⇒ silent":** the connectType-1 flow actually *expects* a
  bound device to answer flag 11. `qqqbbbd.pdqppqb(isBind, …)` (line 2061) runs **after** the
  DEVICE_INFO reply (its `isBind`/`oldDevId` come from that reply, fed in at line 993); the
  `bleFilterBoundDevice && isBind && !isShare` refusal is a *post*-DEVICE_INFO decision, not a
  pre-connect block. So a bound device not answering flag 11 at all is **inferred, not certain** —
  the plausible mechanism is that a device holding a stale binding has rotated away from / retired
  the factory pre-bind key and only restores it on a real reset. [I]

## The authoritative bound-state check (what the SDK does, which we skip) [C]

`pdbbqdp.qpppdqb`/`.pbddddb`: **`thing.m.device.bind.status.get`** (v1.1 / v2.0), session, posts
`{uuid, mac, encryptValue}` where `encryptValue = upper-case hex of productIdRaw` — the raw product
bytes of the FD50 **service** data (the 16 bytes after the frame-control header; `bArr6` in
`dpqdqbp.pdqppqb`, **not** the manufacturer-data identity that yields the uuid). Returns Boolean
`deviceBind`. `ResetDeviceManager.dealResponseData`:

- `isSuccess() && !isDeviceBind()` (cloud says **not** bound, advert says bound = stale/orphaned)
  → `mThread.addDevice(bean,key)` enqueues a **BLE reset** (code 20) to clear the device first. [C]
- `deviceBind()==true` → the scanner callback `bppdpdq.bdpdqbp(z)` surfaces it as addable (the add
  attempt then handles "bound elsewhere"). [C]
- The auto-reset only runs for this category-200 fan when `ThingSmartNetWork.getBleWifiAutoResetSwitch()`
  is on (`needAutoReset`). [C]

Given our clean auth.key.get, the fan is most likely the first case (orphaned): cloud=not-bound,
advert=bound ⇒ the SDK resets over BLE before activation.

## Stale/foreign-bound recovery path (Q5) [C]

`ResetDeviceManager.sendUnBindCmd` (Security-V2): `key = hexToBytes(resetKey)`,
`iv = hexToBytes(random)`, **securityFlag 16** (not 11/12), inner frame
`ppqdbpp.bdpdqbp(sn=1, ack=0, code=20, data=[], len=0)` (+CRC), fragmented `bpddddq.bdpdqbp(2,…,20)`
(marker 0x20, 20-byte fragments); reply is `UnbindForceRep` on code 20 with a status byte.
**`resetKey`/`random` come from a separate call — `m.thing.device.reset.key.get` 1.0
`{uuid, mac, encryptedValue = hex(productIdRaw)}`** (`pdbbqdp.java:180`), **not** from
`auth.key.get`. So doing the unbind over BLE needs: (1) `reset.key.get`, which we do not call, and
(2) a new securityFlag-16 send path and code-20 (UNBIND) decode. [C]

---

## Ranked causes

| # | Cause | Confidence | Confirm / fix |
|---|---|---|---|
| 1 | **Fan still holds a binding** (advert `0x4B`, bit3 set, reliable; never truly reset). The SDK resets such a device over BLE before any flag-11 activation; we skip that and the device does not accept the pre-bind key. | ~65% | Factory-reset the fan per its manual while watching the Nearby screen; confirmed reset = advert `0x43` (bit3 clear). Retry flag-11 — a `0x43` fan answering confirms #1. Optional cloud check: `bind.status.get`. BLE-only fix: `reset.key.get` → code-20/flag-16 unbind (Q5), then retry. |
| 2 | Device receives the frame but cannot decrypt the flag-11 body (pre-bind key retired by the stale binding) and drops it silently. | subsumed in #1 | Same decider; total silence (no error frame) fits a device-side decrypt drop. |
| 3 | Wrong capacity/MTU payload value, or the 20-byte vs single-write fragmentation, makes the device reject. | ~8% | Low: both 20/244 tried; flag-14 path uses the same 20-byte fragments and works. If retrying, set `deviceInfoCapacity = negotiatedMTU-3`. |
| 4 | Missing pre-step (MTU req / plaintext frame / bonding / char read) before DEVICE_INFO. | ~2% | Ruled out (Q1). |
| 5 | Wrong GATT characteristic pair for the unbound state. | ~1% | Ruled out: SDK uses FD50 `0001`/`0002` for reset, activate and bound alike. |

**Single most likely cause:** #1 — the fan has never been unbound (advert still `0x4B`); it must be
reset before a pre-bind flag-11 request is answered.

**The one test that decides it (no code, no cloud needed first):** on the Nearby screen, give the fan
a genuine hardware factory reset and watch fc0 go `0x4B → 0x43`. Retry DEVICE_INFO against the
`0x43` device. Reply ⇒ #1 confirmed. Still silent on a confirmed-`0x43` device ⇒ reopen at cause #3
with `capacity = MTU-3`.

## No code change made

Request construction matches the SDK (Q1/Q2/Q4 no-diff), so there is no confirmed defect to fix.
Adding the `reset.key.get` + code-20/flag-16 unbind would be a blind third attempt against
unverified device state; do it only after the advert/bind-status check reports the device bound, and
verify each step against a live bind-status response and the advert flipping to `0x43`.

---

## Release stage (implemented)

`TuyaBLEActivator.release()` is stage 0 (the sheet's "Release old binding" button, before Check). Verified
against SDK 5.17.2 `jx-ble/.../sdk/`:

- Flag choice: `ResetDeviceManager.sendResetDeviceCode` (:446-459) uses Security V2 only when the advert's
  frame-control byte 1 has bit 2 (supported, SDK flag 512) and bit 3 (enabled, 1024) both set (`dpqdqbp` :313-325);
  then `reset.key.get` 1.0 `{uuid, mac, encryptedValue}` (`pdbbqdp.java:181-187`; the key is `resetKey`, the IV is
  `random`, :162-165) and flag 16. Otherwise the SDK calls `thing.m.device.auth.key.get` 2.0 with a gid (`pdbbqdp.java:262-269`,
  not our configured auth-key call) and seals with flag 1; that path is NOT implemented: Release refuses a device whose
  advert lacks Security V2 supported + enabled, with a message, before any cloud call.
- `encryptedValue` = upper-case hex of `productIdRaw` = the FD50 product bytes after the 4-byte record header
  (`dpqdqbp` :335-363, `qpqbqdb.pppbppp` :48-50). `mac` is "" unless the advert is in MAC mode (capability 32, not decoded).
- Frame: `sendUnBindCmd` (:475-484): `ppqdbpp.bdpdqbp(key, flag, iv, ppqdbpp.bdpdqbp(sn=1, ack=0, code=20, [], 0))`
  = `[flag][iv][AES-CBC(zero-padded)]`, fragmented with header version 2 at 20 bytes. It is the first frame on the
  link: no DEVICE_INFO before it. Connect, enable notify, wait 200 ms (:92-96), then send.
- Result: the SDK counts all fragment writes acknowledged as success (:176-195), waits 1000 ms and disconnects
  (:432-440). The reply (code 20, first byte 0 = done, `UnbindForceRep`) is only logged (:507-527); the receiver
  opens it with the release key whatever its flag (`ppbpddp`, `qqdqqpd.bdpdqbp`), and takes any code-20 message as the
  answer, whatever its ack number, so the link does the same in release mode. (`Ret.parse`, which decrypts and splits
  the reply, was not read: the reply's flag and ack are inferred from the receiver, not seen.)
- Inferred, not in the SDK: whether the device reboots after the release; our order (cloud key first, then
  connect; the SDK connects first); the bind-status call is made for the log only (the SDK uses it to decide).
