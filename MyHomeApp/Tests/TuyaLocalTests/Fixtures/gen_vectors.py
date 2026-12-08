#!/usr/bin/env python3
"""Generate golden vectors for the Swift TuyaLocal target from the repo's tinytuya.

Drives a real tinytuya.Device for protocol 3.4 and 3.5 with a FAKE local key,
a fixed clock and a recorded os.urandom queue, and prints one JSON document
(vectors.json) to stdout:

    python3 gen_vectors.py > vectors.json

Client frames (session negotiation START / FINISH, DP_QUERY, CONTROL) come out
of Device._negotiate_session_key_generate_* / generate_payload /
_encode_message. Device replies are built here (tinytuya has no device side)
and then fed back through tinytuya's own unpack_message + _decode_payload, so
every "expected" value in the document is what tinytuya decodes. Nothing here
touches the network and no real key or id is used.
"""

import hashlib
import hmac
import json
import os
import struct
import sys
from pathlib import Path
from unittest import mock

REPO = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(REPO))

import tinytuya  # noqa: E402
from tinytuya import command_types as CT  # noqa: E402
from tinytuya.core import error_helper  # noqa: E402

FAKE_KEY = "0123456789abcdef"
FAKE_ID = "bf0123456789abcdef0123"
FIXED_TIME = 1700000000
ERROR_NUMBERS = (900, 901, 902, 904, 905, 914)

# DPs written by the "set" scenarios: bool, int, a string with a space (tinytuya
# strips it) and a float; numeric key order, as the Swift side sorts them.
SET_DPS = {"1": True, "2": 1000, "3": "two words", "21": 1.5}
# What a device reports back for status and for the set echo.
STATUS_DPS = {"1": True, "2": 1000, "3": "white", "21": 1.5, "26": False}
ECHO_DPS = {"1": True, "2": 1000, "3": "twowords", "21": 1.5}


def block(label, size):
    """Deterministic stand-in for os.urandom(size)."""
    return hashlib.sha256(label.encode()).digest()[:size]


class RecordedRandom:
    """Replaces os.urandom: pops the next queued block and checks its size."""

    def __init__(self, queue):
        self.queue = list(queue)
        self.used = []

    def __call__(self, size):
        label, want = self.queue.pop(0)
        assert want == size, (label, want, size)
        self.used.append((label, size))
        return block(label, size)


def device_frame_55aa(seqno, cmd, retcode, payload, key):
    """3.4 device -> client frame: tinytuya's pack_message omits the return code."""
    length = 4 + len(payload) + 32 + 4
    data = struct.pack(">4I", 0x000055AA, seqno, cmd, length) + struct.pack(">I", retcode) + payload
    return data + hmac.new(key, data, hashlib.sha256).digest() + struct.pack(">I", 0x0000AA55)


def device_frame_6699(seqno, cmd, retcode, payload, key, iv):
    msg = tinytuya.TuyaMessage(seqno, cmd, retcode, payload, 0, True, tinytuya.PREFIX_6699_VALUE, iv)
    return tinytuya.pack_message(msg, hmac_key=key)


class Scenario:
    """One protocol version: negotiate once, then build every frame."""

    def __init__(self, version):
        self.version = version
        self.real_key = FAKE_KEY.encode()
        self.is35 = version >= 3.5
        self.device_nonce = block("device-nonce", 16)
        self.header = (b"%.1f" % version) + b"\x00" * 12

    def device_frame(self, seqno, cmd, payload, key, plain_header=False, tag=""):
        """Encrypt (3.4) and frame a device reply. `plain_header` prepends 3.x + zeros."""
        body = (self.header if plain_header else b"") + payload
        if self.is35:
            return device_frame_6699(seqno, cmd, 0, body, key, block("dev-iv-%d-%s" % (seqno, tag), 12))
        if body:
            body = tinytuya.AESCipher(key).encrypt(body, False)
        return device_frame_55aa(seqno, cmd, 0, body, key)

    def decode(self, dev, frame):
        """tinytuya's own view of a device frame under the session key."""
        msg = tinytuya.unpack_message(frame, hmac_key=dev.local_key, no_retcode=False)
        assert msg.crc_good, "integrity failed while generating"
        # tinytuya skips an empty payload (an acknowledgement) without decoding it
        return msg, (dev._decode_payload(msg.payload) if msg.payload else None)

    def run(self):
        rng = RecordedRandom([("nonce", 16)] + ([("iv-start", 12), ("iv-finish", 12), ("iv-command", 12)] if self.is35 else []))
        out = {"randomDraws": [], "frames": {}, "scenarios": {}}
        with mock.patch("os.urandom", rng), mock.patch("time.time", return_value=FIXED_TIME):
            dev = tinytuya.Device(FAKE_ID, address="127.0.0.1", local_key=FAKE_KEY, version=self.version)
            start = dev._encode_message(dev._negotiate_session_key_generate_step_1())
            nonce = dev.local_nonce
            hmac_nonce = hmac.new(self.real_key, nonce, hashlib.sha256).digest()
            resp = self.device_frame(1, CT.SESS_KEY_NEG_RESP, self.device_nonce + hmac_nonce, self.real_key, tag="resp")
            rmsg = tinytuya.unpack_message(resp, hmac_key=self.real_key, no_retcode=False)
            assert rmsg.crc_good
            step3 = dev._negotiate_session_key_generate_step_3(rmsg)
            assert step3, "tinytuya rejected the generated RESP"
            finish = dev._encode_message(step3)
            dev._negotiate_session_key_generate_finalize()
            session_key = dev.local_key
            query = dev._encode_message(dev.generate_payload(CT.DP_QUERY))
            # the control frame is the alternative third frame of its own exchange:
            # same sequence number (3) and the same recorded IV as the query
            dev.seqno = 3
            if self.is35:
                rng.queue.append(("iv-command", 12))
            control = dev._encode_message(dev.generate_payload(CT.CONTROL, SET_DPS))
            status_json = json.dumps({"protocol": 4, "t": FIXED_TIME, "data": {"dps": STATUS_DPS}}).encode()
            echo_json = json.dumps({"protocol": 4, "t": FIXED_TIME, "data": {"dps": ECHO_DPS}}).encode()
            # tools/fake-v35-device.py's reply to an unknown command. On 3.4 tinytuya
            # reads "data unvalid" as a device22 hint (unmatched by the Swift port),
            # so 3.4 gets plain non-JSON text instead.
            invalid = b"json obj data unvalid" if self.is35 else b"not json"
            cases = [
                ("status_with_header", [(self.device_frame(3, CT.DP_QUERY_NEW, status_json, session_key, True, "a"))]),
                ("status_plain", [(self.device_frame(3, CT.DP_QUERY_NEW, status_json, session_key, False, "b"))]),
                ("status_after_empty_ack", [self.device_frame(3, CT.DP_QUERY_NEW, b"", session_key, False, "c"),
                                            self.device_frame(4, CT.STATUS, status_json, session_key, False, "d")]),
                ("status_invalid_json", [self.device_frame(3, CT.DP_QUERY_NEW, invalid, session_key, False, "e")]),
                ("set_ack_then_echo", [self.device_frame(3, CT.CONTROL_NEW, b"", session_key, False, "f"),
                                       self.device_frame(4, CT.STATUS, echo_json, session_key, True, "g")]),
                ("set_ack_only", [self.device_frame(3, CT.CONTROL_NEW, b"", session_key, False, "h")]),
            ]
            for name, frames in cases:
                decoded = [self.decode(dev, f) for f in frames]
                last = decoded[-1][1]
                entry = {"command": "control" if name.startswith("set") else "status",
                         "deviceReplies": [f.hex() for f in frames]}
                if not decoded[-1][0].payload:
                    entry["expected"] = None
                elif "Err" in last:
                    entry["expectedError"] = int(last["Err"])
                else:
                    entry["expectedDps"] = last["dps"]
                out["scenarios"][name] = entry
        assert not rng.queue, "unused random blocks"
        # one exchange's draws, in order: nonce, then the IV of each frame (3.5)
        out["randomDraws"] = [{"label": label, "size": size, "hex": block(label, size).hex()} for label, size in rng.used[:-1 if self.is35 else None]]
        out["frames"] = {"start": start.hex(), "deviceResp": resp.hex(), "finish": finish.hex(),
                         "dpQuery": query.hex(), "control": control.hex()}
        out["localNonce"] = nonce.hex()
        out["deviceNonce"] = self.device_nonce.hex()
        out["sessionKey"] = session_key.hex()
        out["setDps"] = SET_DPS
        return out


def main():
    doc = {
        "fixedTime": FIXED_TIME,
        "key": FAKE_KEY,
        "deviceId": FAKE_ID,
        "errorTexts": {str(n): error_helper.error_codes[n] for n in ERROR_NUMBERS},
        "v3.4": Scenario(3.4).run(),
        "v3.5": Scenario(3.5).run(),
    }
    json.dump(doc, sys.stdout, indent=1, sort_keys=True)
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
