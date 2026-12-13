# Moving a device to a room (Tuya app API) - API UNCONFIRMED

Status: **not implemented**. The room-assignment call could not be confirmed from the decompiled
Tuya Android SDK 5.17.2, so no client code was written (a wrong call could misplace devices).

Scope: static reading of jadx output only (`jx-dev`, `jx-core`, `jx-ble`, `jx-hw` sources; 1689 files).
[C] = confirmed in code, [I] = inferred, [?] = not in the decompiled jars.

## Why it is unconfirmed

- The public room manager is `IThingRoom`, obtained through
  `ThingHomeSdk.newRoomInstance(roomId)` -> `IThingHomePlugin.newRoomInstance`
  (`jx-core/.../home/sdk/ThingHomeSdk.java:150-155`). [C]
- Neither the `IThingRoom` interface nor any `IThingHomePlugin` implementation is in the decompiled
  set. The five AARs on hand (`thingsmart`, `-device`, `-device-core`, `-hardware`, `-bluetooth`)
  contain only `ThingHomeSdk`, `OptimusManager`, `IOptimus`, `BuildConfig` under `home/sdk`. [C]
- A string scan of the raw class files of all five `classes.jar` finds no `location.list`,
  `room.data` or `IThingRoom` implementation: the calls MyHome already uses to read rooms
  (`tuya.m.location.list`, `m.life.app.room.data.list`) are not in these jars at all. The home code
  is in a module that is not among these five AARs. [C]
- So the public `IThingRoom` methods (per Tuya's published Javadoc: `addDevice(String devId, cb)`,
  `removeDevice`, `addDeviceGroup` "incremental update", `moveDevGroupListFromRoom` "full update",
  `sortDevInRoom`) cannot be traced to an `ApiParams(...)`. [?]

## What is in the SDK

Relation type codes, `jx-dev/.../device/utils/Types.java:5-9`: LOCATION 2, MESH 3, ROOM 4, GROUP 5,
DEVICE 6. [C] `BizParentTypeEnum` (the type the relation calls take) is not in the decompiled set, so
its ROOM value being 4 is [I]; DEVICE = 6 agrees with the `bizType == 6` MyHome already reads from
`m.life.app.room.data.list`.

`RelationBusiness` (`jx-dev/.../device/pqqqddq.java`), all version `1.0`, all return Boolean: [C]

| API | post data | line |
|---|---|---|
| `thing.m.device.relation.add` | `bizId`, `bizType`, `parentId`, `parentType` | 59-66 |
| `thing.m.device.relation.delete` | same four keys | 32-39 |
| `thing.m.device.relation.save` | same four keys | 41-48 |
| `thing.m.device.relations.selected.save` | `bizIds` (list), `bizType`, `parentId`, `parentType` | 50-57 |
| `thing.m.device.relation.entity.list` | `parentId`, `parentType` | 25-30 |
| `thing.m.device.relation.sort`, `.list` | constants only, no method | 22-23 |

Every caller of add/delete/selected.save present passes DEVICE as the child and **GROUP** as the
parent (`GroupModel`, `jx-dev/.../device/qqqpdpb.java:570, 574, 653`). [C] The Bluetooth copy
(`jx-ble/.../bluetooth/qqqbpdd.java`, int-typed) is held by `BlueMeshModel`
(`jx-ble/.../bluetooth/dbddpbp.java:51`), which calls only `entity.list` (line 831) and
`thing.m.room.add` (line 836); it never calls relation add or delete. [C] So no caller in these jars
passes a room as the parent. The only ROOM use is parsing the `entity.list` response
(`pqqqddq.java:83`). [C]

`RoomBusiness` (`jx-ble/.../bluetooth/pbqpqdb.java`) is the legacy mesh room CRUD only:
`thing.m.room.add` 1.0 (`name`, `parentId`, `parentType`), `thing.m.room.update` 1.0 (`name`,
`roomId`), `thing.m.room.dismiss` 2.0 (`roomId`), `thing.m.room.list` 1.0. No device assignment. [C]

`thing.m.device.relation.update` 2.0 (`sourceMeshId`, `targetMeshId`, `nodeIds`;
`jx-ble/.../bluetooth/dbqbdbp.java:10-22`, `GatewayBusiness`) and its `.for.ble` / `.for.beacon`
variants (`nodes`, lines 28-58) move mesh nodes between meshes, not devices between rooms. [C]

## Candidates (none verified)

1. (Tried 2026-12-13: `PERMISSION_DENIED`, see Live test.) `thing.m.device.relation.add` 1.0 with `bizId` = devId, `bizType` = 6, `parentId` = roomId,
   `parentType` = 4. [I] Open questions: whether the server removes the device from its previous
   room or leaves it in two; whether the app-API session needs `gid`; whether the home module uses
   this name and version at all.
2. `thing.m.device.relation.delete` (same keys, old roomId) followed by candidate 1, for a device
   that is already in a room. [I]
3. `thing.m.device.relations.selected.save` 1.0 with `bizIds`. [I] **Risk:** the name and the list
   parameter suggest it replaces the parent's whole member set (the Javadoc calls
   `moveDevGroupListFromRoom` a "full update"); sending one id could empty the room of its other
   devices. Do not try this one blind.
4. A room-specific call in the home module that is not in these jars. [?]

Unassigned ("no room") devices: nothing in the decompiled code shows a source room id or a
sentinel; under candidate 1 no source would be needed. [?]

## Live test 2026-12-13 (one device, user-approved)

Device: Guest Fan (Guest room -> Dining room), same account session as the Mac app. Scratch probe
outside the repo reusing `TuyaCloudClient` (`@testable`). Result: **nothing moved**; a read-back
after the last attempt still lists the fan in Guest room.

| Call | Payload | Answer |
|---|---|---|
| `thing.m.device.relation.add` 1.0 | candidate 1 keys + `gid` in postData | `PERMISSION_DENIED` |
| `thing.m.device.relation.add` 1.0 | candidate 1 keys, `gid` as signed query param | `PERMISSION_DENIED` |
| `tuya.m.device.relation.add` 1.0 | candidate 1 keys + `gid` in postData | `PERMISSION_DENIED` |
| `thing.m.device.relation.add` 2.0 | same | `API_OR_API_VERSION_WRONG` |
| `thing.m.device.relation.entity.list` 1.0 | Dining room, parentType 4 | `{}` (room holds 2 devices per `m.life.app.room.data.list`) |

- An unknown action answers `API_OR_API_VERSION_WRONG` (control: a made-up name), so that code
  separates "no such API/version" from a real API.
- `entity.list` returning `{}` for a non-empty room suggests the relation API does not hold room
  membership at all; candidate 1 is probably the wrong family, not just the wrong parameters.
- A name sweep with dummy payloads (`thing.m`/`tuya.m`/`m.life.app`/`m.life`/`m.life.home` x
  room/device nouns x add/save/update/move/batch/sort verbs) at **versions 1.0 and 2.0 only** found
  only `thing.m.room.sort` 1.0 (`REMOTE_API_PARAM_ALL_INPUT_LOSS`; room ordering). The working
  room reads use 2.1 and 3.0, so this does **not** show that no room-write API exists. Do not
  re-run a wider blind sweep; it spends real-session calls.

Open routes, in order of certainty:
1. Capture the Smart Life app's request while moving one device.
2. Decompile the SDK home module and trace `IThingRoom.addDevice`.
3. IoT Core OpenAPI `POST /v1.0/homes/{home_id}/rooms/{room_id}/devices` (documented; through
   `TuyaOpenAPI`). Fallback per the app-API-first approach; move-vs-duplicate behaviour unknown.

## To confirm

Either of these settles it:

- Obtain and decompile the home module of the same SDK version (not downloaded here) and trace the `IThingRoom` implementation
  (`addDevice`, `removeDevice`, `moveDevGroupListFromRoom`) to its `ApiParams` and `putPostData` keys.
- Capture the Smart Life app's request while moving one device between rooms, and from no room.

Then: `rooms()` and `assignDeviceToRoom(deviceId:roomId:fromRoomId:)` in
`Sources/TuyaCloud/TuyaCloudClient+Devices.swift`, the two `CloudService` methods, `DeviceModel`
room state, and a picker in `DeviceView`.
