#!/usr/bin/env python3
"""Generate golden vectors for the TuyaBLE tests.

    python3 gen_vectors.py > vectors.json

The algorithms are transcribed from ha_tuya_ble (MIT,
github.com/PlusPlus-ua/ha_tuya_ble, tuya_ble/tuya_ble.py): _calc_crc16, _pack_int,
_build_packets, _build_pairing_request, the DEVICE_INFO handling in
_handle_command_or_response, _get_value / _parse_datapoints_v3, and
_decode_advertisement_data. ha_tuya_ble itself needs bleak and pycryptodome, so the
AES-CBC calls use the `cryptography` package instead; the bytes are identical.
Fake ids, keys and uuids only. Nothing touches the network. IVs are fixed so the
output is reproducible.
"""

import hashlib
import json
import time
from datetime import datetime, timedelta, timezone
from struct import pack

from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

GATT_MTU = 20
DEVICE_ID = "0123456789abcdef"
LOCAL_KEY = "abcdefghijklmnop"
UUID = "fakeuuid01234567"
PRODUCT_ID = b"fakepid1"
SRAND = bytes([1, 2, 3, 4, 5, 6])


def iv_for(label):
    return hashlib.md5(label.encode()).digest()


def cbc(key, iv, data, encrypt):
    cipher = Cipher(algorithms.AES(key), modes.CBC(iv))
    op = cipher.encryptor() if encrypt else cipher.decryptor()
    return op.update(data) + op.finalize()


def calc_crc16(data):
    crc = 0xFFFF
    for byte in data:
        crc ^= byte & 255
        for _ in range(8):
            tmp = crc & 1
            crc >>= 1
            if tmp != 0:
                crc ^= 0xA001
    return crc


def pack_int(value):
    result = bytearray()
    while True:
        curr = value & 0x7F
        value >>= 7
        if value != 0:
            curr |= 0x80
        result += pack(">B", curr)
        if value == 0:
            break
    return result


def build_packets(key, security_flag, protocol_version, seq_num, code, data, iv, response_to=0):
    raw = bytearray()
    raw += pack(">IIHH", seq_num, response_to, code, len(data))
    raw += data
    raw += pack(">H", calc_crc16(raw))
    while len(raw) % 16 != 0:
        raw += b"\x00"
    encrypted = bytes([security_flag]) + iv + cbc(key, iv, bytes(raw), True)
    packets = []
    packet_num = 0
    pos = 0
    length = len(encrypted)
    while pos < length:
        packet = bytearray()
        packet += pack_int(packet_num)
        if packet_num == 0:
            packet += pack_int(length)
            packet += pack(">B", protocol_version << 4)
        part = encrypted[pos:pos + GATT_MTU - len(packet)]
        packet += part
        packets.append(bytes(packet))
        pos += len(part)
        packet_num += 1
    return encrypted, packets


def build_pairing_request():
    result = bytearray()
    result += UUID.encode()
    result += LOCAL_KEY[:6].encode()
    result += DEVICE_ID.encode()
    for _ in range(44 - len(result)):
        result += b"\x00"
    return bytes(result)


def dp_value_bytes(dp_type, value):
    # _get_value; types: 0 raw, 1 bool, 2 value, 3 string, 4 enum, 5 bitmap
    if dp_type in (0, 5):
        return bytes.fromhex(value)
    if dp_type == 1:
        return pack(">B", 1 if value else 0)
    if dp_type == 2:
        return pack(">i", value)
    if dp_type == 4:
        if value > 0xFFFF:
            return pack(">I", value)
        if value > 0xFF:
            return pack(">H", value)
        return pack(">B", value)
    return value.encode()


def encode_dps(dps):
    data = bytearray()
    for dp_id, dp_type, value in dps:
        raw = dp_value_bytes(dp_type, value)
        data += pack(">BBB", dp_id, dp_type, len(raw))
        data += raw
    return bytes(data)


login_key = hashlib.md5(LOCAL_KEY[:6].encode()).digest()
session_key = hashlib.md5(LOCAL_KEY[:6].encode() + SRAND).digest()

out = {
    "deviceID": DEVICE_ID,
    "localKey": LOCAL_KEY,
    "uuid": UUID,
    "loginKeyHex": login_key.hex(),
    "sessionKeyHex": session_key.hex(),
    "srandHex": SRAND.hex(),
    "crc": {"checkAscii": "123456789", "checkCRC": calc_crc16(b"123456789"),
            "cases": [{"hex": h, "crc": calc_crc16(bytes.fromhex(h))}
                      for h in ["", "00", "0102030405", "ff" * 40]]},
    "varints": [{"value": v, "hex": pack_int(v).hex()} for v in [0, 1, 127, 128, 300, 16383, 16384, 2097152]],
}

# DEVICE_INFO request: seq 1, login key, flag 4, empty payload.
iv = iv_for("device-info-request")
enc, pkts = build_packets(login_key, 4, 3, 1, 0x0000, b"", iv)
out["deviceInfoRequest"] = {"ivHex": iv.hex(), "seq": 1, "encryptedHex": enc.hex(), "fragmentsHex": [p.hex() for p in pkts]}

# DEVICE_INFO reply: device v1.2, protocol 3.3, flags 0, bound 1, srand, hw 4.5, 32-byte auth key.
info = bytearray([1, 2, 3, 3, 0, 1]) + SRAND + bytes([4, 5]) + bytes(32)
info = bytes(info)
assert len(info) == 46
iv = iv_for("device-info-reply")
enc, pkts = build_packets(login_key, 4, 3, 7, 0x0000, info, iv, response_to=1)
out["deviceInfoReply"] = {"ivHex": iv.hex(), "seq": 7, "responseTo": 1, "payloadHex": info.hex(),
                          "encryptedHex": enc.hex(), "fragmentsHex": [p.hex() for p in pkts],
                          "deviceVersion": "1.2", "protocolVersion": 3, "protocolVersionText": "3.3",
                          "hardwareVersion": "4.5", "bound": True}

# PAIR request (session key, flag 5).
iv = iv_for("pair-request")
payload = build_pairing_request()
enc, pkts = build_packets(session_key, 5, 3, 2, 0x0001, payload, iv)
out["pairRequest"] = {"ivHex": iv.hex(), "seq": 2, "payloadHex": payload.hex(), "encryptedHex": enc.hex(),
                      "fragmentsHex": [p.hex() for p in pkts]}

# DPs: one of each type.
dp_cases = [
    (1, 1, True), (2, 1, False), (3, 2, 215), (4, 2, -40), (5, 3, "hello"), (6, 4, 2),
    (7, 4, 300), (8, 4, 70000), (9, 0, "deadbeef"), (10, 5, "0102"),
]
kind = {0: "raw", 1: "bool", 2: "value", 3: "string", 4: "enum", 5: "bitmap"}
out["dataPoints"] = {
    "cases": [{"id": i, "type": kind[t], "value": v} for i, t, v in dp_cases],
    "payloadHex": encode_dps(dp_cases).hex(),
}

# SEND_DPS request with a long payload (encrypted length >= 128: 2-byte length varint).
long_dps = [(i, 3, "x" * 8) for i in range(1, 9)]
iv = iv_for("dps-long")
payload = encode_dps(long_dps)
enc, pkts = build_packets(session_key, 5, 3, 3, 0x0002, payload, iv)
assert len(enc) >= 128
out["sendDPsLong"] = {"ivHex": iv.hex(), "seq": 3, "payloadHex": payload.hex(), "encryptedHex": enc.hex(),
                      "fragmentsHex": [p.hex() for p in pkts],
                      "dps": [{"id": i, "value": "x" * 8} for i, _, _ in long_dps]}

# SEND_DPS single bool.
iv = iv_for("dps-one")
payload = encode_dps([(1, 1, True)])
enc, pkts = build_packets(session_key, 5, 3, 4, 0x0002, payload, iv)
out["sendDPsOne"] = {"ivHex": iv.hex(), "seq": 4, "payloadHex": payload.hex(), "encryptedHex": enc.hex(),
                     "fragmentsHex": [p.hex() for p in pkts]}

# Device report 0x8001 (session key, from the device side).
iv = iv_for("report")
payload = encode_dps([(1, 1, True), (3, 2, 215)])
enc, pkts = build_packets(session_key, 5, 3, 11, 0x8001, payload, iv)
out["report"] = {"ivHex": iv.hex(), "seq": 11, "payloadHex": payload.hex(), "encryptedHex": enc.hex(),
                 "fragmentsHex": [p.hex() for p in pkts]}


# Adverts (_decode_advertisement_data). Manufacturer data as CoreBluetooth gives it:
# company id 0x07D0 little-endian first, then flags, version, 4 unused bytes, ciphertext.
def advert(flags, version, uuid=UUID, product_id=PRODUCT_ID):
    key = hashlib.md5(product_id).digest()
    cipher = cbc(key, key, uuid.encode(), True)
    mfr = bytes([0xD0, 0x07, flags, version, 0, 0, 0, 0]) + cipher
    return {"serviceDataHex": (b"\x00" + product_id).hex(), "manufacturerHex": mfr.hex(), "uuid": uuid}


out["adverts"] = {
    "bound": advert(0x80, 3),
    "unbound": advert(0x00, 3),
    "version2": advert(0x80, 2),
}

# Time replies (_handle_command_or_response TIME1/TIME2): 2026-12-09 10:20:30 at UTC+8.
tz = timezone(timedelta(hours=8))
local = datetime(2026, 12, 9, 10, 20, 30, tzinfo=tz)
zone = 800  # -int(time.timezone / 36) for UTC+8
time2 = pack(">BBBBBBBh", local.year % 100, local.month, local.day, local.hour, local.minute, local.second,
             local.weekday(), zone)
ms = int(local.timestamp() * 1000)
time1 = str(ms).encode() + pack(">h", zone)
out["time"] = {"epochSeconds": int(local.timestamp()), "zoneSeconds": 8 * 3600,
               "time1Hex": time1.hex(), "time2Hex": time2.hex()}

# ---------------------------------------------------------------------------------------------
# Protocol 4 (FD50) and Security V2. Transcribed from ha_tuya_ble: advertisement.py::_decode_v4,
# security.py::derive_login_keys, protocol_send.py (_build_packets, _send_datapoints_v4) and
# protocol_parse.py (_parse_datapoints_v4, _ack_v4_report, _handle_v4_write_response).
# Fake keys, ids and uuids only. Existing entries above are unchanged.
# ---------------------------------------------------------------------------------------------
SEC_KEY = "fakeseckey012345"
assert len(SEC_KEY.encode()) == 16
login_key_v2 = hashlib.md5(LOCAL_KEY.encode() + SEC_KEY.encode()).digest()
session_key_v2 = hashlib.md5(LOCAL_KEY.encode() + SEC_KEY.encode() + SRAND).digest()

V4_PRODUCT_ID = b"fakepid4"


def fd50_service(byte0, byte1, product_id=V4_PRODUCT_ID, product_type=0):
    return bytes([byte0, byte1, product_type, len(product_id)]) + product_id


def v4_advert(service, uuid=UUID, header=bytes(4)):
    # Manufacturer data as CoreBluetooth gives it: company id D0 07, 4 header bytes, 16-byte ciphertext.
    key = hashlib.md5(service).digest()
    cipher = cbc(key, key, uuid.encode().ljust(16, b"\x00"), True)
    mfr = bytes([0xD0, 0x07]) + header + cipher
    assert len(mfr) == 22
    return {"serviceDataHex": service.hex(), "manufacturerHex": mfr.hex(), "uuid": uuid}


def encode_dps_v4(dps):
    data = bytearray()
    for dp_id, dp_type, value in dps:
        raw = dp_value_bytes(dp_type, value)
        data += pack(">BBH", dp_id, dp_type, len(raw))
        data += raw
    return bytes(data)


v4_adverts = {
    # Our fans: frame control 4b 0c = bound, Security V2 supported and enabled.
    "boundV2Enabled": v4_advert(fd50_service(0x4B, 0x0C)),
    # 43 04: unbound flag, V2 supported but not enabled.
    "unboundV2Supported": v4_advert(fd50_service(0x43, 0x04)),
    # 41 00: classic keys only.
    "classic": v4_advert(fd50_service(0x41, 0x00)),
    # A uuid shorter than the block is zero padded.
    "paddedUUID": v4_advert(fd50_service(0x49, 0x0C), uuid="fakeuuid01234"),
    # Product type 1 (product key) decodes the same way.
    "productKey": v4_advert(fd50_service(0x49, 0x0C, product_type=1)),
    # Header byte 3 bit 0 = compressed identity: unsupported.
    "compressed": v4_advert(fd50_service(0x49, 0x0C), header=bytes([0, 0, 0, 1])),
}
# The scan response has not been merged yet: service data only.
v4_adverts["incompleteServiceDataHex"] = fd50_service(0x4B, 0x0C).hex()
# A beacon (identity bit clear) and protocol 5: unsupported, with or without manufacturer data.
v4_adverts["beaconServiceDataHex"] = bytes([0x40, 0x0C, 0x00, 0x01, 0x42]).hex()
v4_adverts["v5ServiceDataHex"] = fd50_service(0x59, 0x0C).hex()
v4_adverts["v5"] = v4_advert(fd50_service(0x59, 0x0C))

# DEVICE_INFO request, Security V2 login (flag 14), default 0x40 marker and 20-byte capacity.
iv = iv_for("v4-device-info-request")
enc, pkts = build_packets(login_key_v2, 14, 4, 1, 0x0000, pack(">H", 20), iv)
v4_device_info_request = {"ivHex": iv.hex(), "seq": 1, "payloadHex": pack(">H", 20).hex(),
                          "encryptedHex": enc.hex(), "fragmentsHex": [p.hex() for p in pkts]}

# The Tuya app's variant: marker 0x20 and capacity 0xF3.
iv = iv_for("v4-device-info-request-app")
enc, pkts = build_packets(login_key_v2, 14, 2, 1, 0x0000, pack(">H", 0xF3), iv)
v4_device_info_request_app = {"ivHex": iv.hex(), "seq": 1, "payloadHex": pack(">H", 0xF3).hex(),
                              "encryptedHex": enc.hex(), "fragmentsHex": [p.hex() for p in pkts]}

# Protocol 4 with the classic login (no secKey): flag 4.
iv = iv_for("v4-device-info-request-classic")
enc, pkts = build_packets(login_key, 4, 4, 1, 0x0000, pack(">H", 20), iv)
v4_device_info_request_classic = {"ivHex": iv.hex(), "seq": 1, "payloadHex": pack(">H", 20).hex(),
                                  "encryptedHex": enc.hex(), "fragmentsHex": [p.hex() for p in pkts]}

# DEVICE_INFO reply: device v1.2, protocol 4.2, bound 1, srand, hw 4.5, 32-byte auth key.
info4 = bytes([1, 2, 4, 2, 0, 1]) + SRAND + bytes([4, 5]) + bytes(32)
assert len(info4) == 46
info4_unbound = bytes([1, 2, 4, 2, 0, 0]) + SRAND + bytes([4, 5]) + bytes(32)
iv = iv_for("v4-device-info-reply")
enc, pkts = build_packets(login_key_v2, 14, 4, 7, 0x0000, info4, iv, response_to=1)
v4_device_info_reply = {"ivHex": iv.hex(), "seq": 7, "responseTo": 1, "payloadHex": info4.hex(),
                        "unboundPayloadHex": info4_unbound.hex(), "encryptedHex": enc.hex(),
                        "fragmentsHex": [p.hex() for p in pkts]}

# PAIR request: the classic 44-byte frame, session key V2 (flag 15).
iv = iv_for("v4-pair-request")
payload = build_pairing_request()
enc, pkts = build_packets(session_key_v2, 15, 4, 2, 0x0001, payload, iv)
v4_pair_request = {"ivHex": iv.hex(), "seq": 2, "payloadHex": payload.hex(), "encryptedHex": enc.hex(),
                   "fragmentsHex": [p.hex() for p in pkts]}

# Reports. Header: version 0, report seq u32, type, mode. Entries carry a 2-byte length.
report_dps = [(1, 1, True), (3, 2, 215), (5, 3, "hello"), (6, 4, 2), (9, 0, "deadbeef"), (10, 5, "0102")]
report_kind = [{"id": i, "type": kind[t], "value": v} for i, t, v in report_dps]
# VALUE and BITMAP take 1, 2 or 4 bytes: a 2-byte value is legal on the wire (protocol 3 has no such rule).
report_dps_wire = encode_dps_v4(report_dps[:1]) + bytes([3, 2, 0, 2, 0x00, 0xD7]) + encode_dps_v4(report_dps[2:])
header = pack(">BIBB", 0, 9, 0x00, 1)
header_no_ack = pack(">BIBB", 0, 10, 0x80, 1)
time_secs = bytes([1]) + pack(">I", 1796811630)
time_ms = bytes([0]) + b"1796811630123"
v4_reports = {
    "dataPoints": report_kind,
    "headerHex": header.hex(),
    "headerNoAckHex": header_no_ack.hex(),
    "report8006Hex": (header + report_dps_wire).hex(),
    "report8007Hex": (header + time_secs + report_dps_wire).hex(),
    "report8007MillisHex": (header + time_ms + report_dps_wire).hex(),
    "report8006NoAckHex": (header_no_ack + report_dps_wire).hex(),
    "ackHex": (header + b"\x00").hex(),
}
iv = iv_for("v4-report")
payload = header + report_dps_wire
enc, pkts = build_packets(session_key_v2, 15, 4, 21, 0x8006, payload, iv)
v4_reports["frame8006"] = {"ivHex": iv.hex(), "seq": 21, "payloadHex": payload.hex(),
                           "encryptedHex": enc.hex(), "fragmentsHex": [p.hex() for p in pkts]}

# 0x0027 write: version 0, dp seq 5, then bool, value (4 bytes), enum (1 byte), string.
write_dps = [(1, 1, True), (4, 2, -40), (6, 4, 2), (7, 3, "hi")]
write_header = pack(">BI", 0, 5)
write_payload = write_header + encode_dps_v4(write_dps)
v4_write = {
    "seq": 5,
    "dps": [{"id": i, "type": kind[t], "value": v} for i, t, v in write_dps],
    "payloadHex": write_payload.hex(),
    "headerHex": write_header.hex(),
    "responseHex": (write_header + b"\x00").hex(),
    "rejectedResponseHex": (write_header + b"\x01").hex(),
}

out["v4"] = {
    "secKey": SEC_KEY,
    "loginKeyV2Hex": login_key_v2.hex(),
    "sessionKeyV2Hex": session_key_v2.hex(),
    "adverts": v4_adverts,
    "deviceInfoRequest": v4_device_info_request,
    "deviceInfoRequestApp": v4_device_info_request_app,
    "deviceInfoRequestClassic": v4_device_info_request_classic,
    "deviceInfoReply": v4_device_info_reply,
    "pairRequest": v4_pair_request,
    "reports": v4_reports,
    "write": v4_write,
}

print(json.dumps(out, indent=2))
