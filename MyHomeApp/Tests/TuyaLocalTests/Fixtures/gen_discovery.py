#!/usr/bin/env python3
"""Generate golden UDP discovery datagrams for TuyaDiscovery from the repo's tinytuya.

    python3 gen_discovery.py > discovery.json

Each datagram is built with tinytuya's own pack_message / udp_helper.encrypt
(fake ids, documentation addresses only), and "expected" is what the scanner
(scanner.py deviceScan) derives from tinytuya.decrypt_udp of those bytes, so
every expected value is tinytuya's, not ours. Nothing touches the network.
"""

import hashlib
import json
import struct
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(REPO))

import tinytuya  # noqa: E402
from tinytuya.core import udp_helper  # noqa: E402

FAKE_ID = "bf0123456789abcdef0123"
FAKE_PRODUCT = "keyabcdefghijklm"
UDP_NEW = 0x13


def announce(version, ident=FAKE_ID):
    return json.dumps({"ip": "192.0.2.10", "gwId": ident, "active": 2, "ability": 0, "mode": 0,
                       "encrypt": True, "productKey": FAKE_PRODUCT, "version": version}).encode()


def iv(label):
    return hashlib.sha256(label.encode()).digest()[:12]


def frame_55aa(payload):
    """A device broadcast: the return code travels inside pack_message's payload."""
    msg = tinytuya.TuyaMessage(0, UDP_NEW, 0, struct.pack(">I", 0) + payload, 0, True, tinytuya.PREFIX_55AA_VALUE, None)
    return tinytuya.pack_message(msg)


def frame_6699(payload, retcode, label):
    msg = tinytuya.TuyaMessage(0, UDP_NEW, retcode, payload, 0, True, tinytuya.PREFIX_6699_VALUE, iv(label))
    return tinytuya.pack_message(msg, hmac_key=tinytuya.udpkey)


def expected(data):
    """What deviceScan would record for this datagram, or None when it skips it."""
    try:
        result = json.loads(tinytuya.decrypt_udp(data))
    except Exception:
        return None
    if not isinstance(result, dict) or result.get("from") == "app" or "gwId" not in result:
        return None
    return {"id": result["gwId"], "version": result.get("version"), "productKey": result.get("productKey")}


CASES = [
    ("v3.1 plaintext in 55AA", frame_55aa(announce("3.1"))),
    ("v3.3 AES-ECB in 55AA", frame_55aa(udp_helper.encrypt(announce("3.3"), tinytuya.udpkey))),
    ("bare AES-ECB, no frame", udp_helper.encrypt(announce("3.3"), tinytuya.udpkey)),
    ("v3.4 6699 with return code", frame_6699(announce("3.4"), 0, "a")),
    ("v3.5 6699 without return code", frame_6699(announce("3.5"), None, "b")),
    ("v3.5 6699 with trailing NULs", frame_6699(announce("3.5") + b"\x00\x00\x00", None, "c")),
    ("app broadcast", frame_6699(json.dumps({"from": "app", "ip": "192.0.2.9"}).encode(), None, "d")),
    ("no gwId", frame_6699(json.dumps({"ip": "192.0.2.10"}).encode(), None, "e")),
    ("not json", udp_helper.encrypt(b"hello", tinytuya.udpkey)),
    ("garbage", bytes(range(37))),
    ("tampered GCM tag", frame_6699(announce("3.5"), None, "f")[:-6] + b"\x00\x00" + b"\x00\x00\x99\x66"[:4]),
]

print(json.dumps({
    "cases": [{"name": name, "sender": "192.0.2.10", "hex": data.hex(), "expected": expected(data)}
              for name, data in CASES],
}, indent=2))
