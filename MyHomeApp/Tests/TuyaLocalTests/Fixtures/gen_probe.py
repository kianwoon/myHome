#!/usr/bin/env python3
"""Generate the golden discovery request for TuyaDiscoveryProbeFrame from the repo's tinytuya.

    python3 gen_probe.py > discovery_probe.json

The frame is what scanner.send_discovery_request builds for one interface
address (REQ_DEVINFO, 6699, AES-GCM under the UDP key), with a fixed IV in place
of its random one. Documentation address only. Nothing touches the network.
"""

import hashlib
import json
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(REPO))

import tinytuya  # noqa: E402

ADDRESS = "192.0.2.5"
IV = hashlib.sha256(b"probe").digest()[:12]

payload = json.dumps({"from": "app", "ip": ADDRESS}).encode()
message = tinytuya.TuyaMessage(0, tinytuya.REQ_DEVINFO, None, payload, 0, True, tinytuya.PREFIX_6699_VALUE, IV)
print(json.dumps({
    "address": ADDRESS,
    "ivHex": IV.hex(),
    "payload": payload.decode(),
    "frameHex": tinytuya.pack_message(message, hmac_key=tinytuya.udpkey).hex(),
}, indent=2))
