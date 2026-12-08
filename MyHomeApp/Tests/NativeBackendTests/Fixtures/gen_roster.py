#!/usr/bin/env python3
"""Generate the golden devices.json for DeviceRosterTests the way bridge.py writes it.

    python3 gen_roster.py > devices-golden.json

Same call as bridge.apply_to_disk: json.dump(list, handle, indent=2) plus a
newline. Fake ids, keys, MACs and documentation addresses only; the content is
chosen to hit every formatting corner: non-ASCII (escaped by ensure_ascii),
astral-plane characters, nested dicts, empty {} and [], floats, bools, null,
and a field the Swift side has no model for.
"""

import json
import sys

DEVICES = [
    {
        "name": "Lamp é中",
        "id": "bf0123456789abcdef0123",
        "category": "dj",
        "ip": "192.0.2.10",
        "key": "0123456789abcdef",
        "mac": "aa:bb:cc:00:11:22",
        "version": "3.5",
        "cloud": True,
        "missedSyncs": 0,
        "spec": {"functions": [{"code": "switch_led", "type": "Boolean", "values": {}}], "status": []},
        "codes": {"switch_led": "20"},
        "ratio": 0.5,
        "tiny": 1e-07,
        "emoji": "\U0001F600",
        "nothing": None,
        "futureField": {"nested": [1, 2.0, "three", [], {}]},
    },
    {
        "name": "Fan",
        "id": "bf0123456789abcdef0124",
        "category": "fs",
        "ip": "",
        "version": "3.4",
        "sub": False,
        "group": "Living",
    },
]

json.dump(DEVICES, sys.stdout, indent=2)
sys.stdout.write("\n")
