#!/usr/bin/env python3
"""Generate golden parity vectors for the Swift BriturnLAN target from bridge.py.

Imports the real Briturn builders/parsers/handlers from bridge.py with FAKE MACs
and documentation-range IPs, replaces the network layer with an in-memory fake,
and prints one JSON document (vectors.json) to stdout:

    python3 gen_vectors.py > vectors.json

Nothing here opens a socket or touches a real device. The Swift tests replay the
same inputs and compare bytes and parsed results.
"""

import json
import socket
import sys
import time
import types
from pathlib import Path

REPO = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(REPO))

import bridge  # noqa: E402

QUERY = bridge.BRITURN_QUERY
IP_A, IP_B = "192.0.2.11", "192.0.2.12"
MEMBERS = [{"id": "briturn-aabbcc001122", "ip": IP_A, "category": "briturn", "group": "g"},
           {"id": "briturn-aabbcc003344", "ip": IP_B, "category": "briturn", "group": "g"}]


def hx(data):
    return None if data is None else bytes(data).hex()


def frame(power=0x23, mode=0x61, rgb=(0, 0, 0), warm=0, fw=10, cool=0, prefix=b""):
    body = bytes([0x81, 0x5F, power, mode, 0x00, 0x50, rgb[0], rgb[1], rgb[2], warm, fw, cool, 0, 0])
    return prefix + body


FRAMES = {
    "fw10_colour": frame(rgb=(200, 100, 50), fw=10),
    "fw10_ack_prefix": frame(rgb=(10, 20, 30), fw=11, prefix=bytes([0xF0, 0x71, 0x23, 0x0F, 0xA3])),
    "fw5_colour": frame(rgb=(200, 100, 50), fw=5),
    "fw5_white": frame(rgb=(0, 0, 0), warm=40, cool=60, fw=5),
    "fw5_black": frame(power=0x24, rgb=(0, 0, 0), warm=0, cool=0, fw=5),
    "unreachable": None,
}


class FakeNet:
    """Replaces bridge._briturn_exchange: serves state frames, records packets."""

    def __init__(self, frames):
        self.frames = frames  # ip -> bytes or None
        self.packets = {}

    def exchange(self, ip, send, expect_reply=True, attempts=2, timeout=3.0):
        if send == QUERY:
            return self.frames.get(ip)
        self.packets.setdefault(ip, []).append(hx(send))
        return b""


def reset_bridge(net):
    bridge._briturn_fw_cache.clear()
    bridge._briturn_exchange = net.exchange
    bridge.time = types.SimpleNamespace(sleep=lambda s: None, time=time.time, localtime=time.localtime)
    bridge._devices = [dict(m) for m in MEMBERS]


# --- plain builders ---------------------------------------------------------

def builder_vectors():
    out = {}
    out["checksum"] = [{"input": hx(b), "out": hx(bridge._briturn_checksum(b))}
                       for b in (b"", b"\x01", bytes(range(1, 40)), bytes([0xFF] * 9), bytes([0x3B, 0x23] + [0] * 10))]
    out["power"] = [{"on": on, "fw": fw, "hex": hx(bridge._briturn_power_packet(on, fw))}
                    for on in (True, False) for fw in (0, 5, 9, 10, 11, 255)]
    colours = [(0, 0, 0), (255, 255, 255), (255, 0, 0), (0, 255, 0), (0, 0, 255), (200, 100, 50),
               (10, 20, 30), (128, 128, 0), (1, 2, 3), (300, -5, 20), (254, 255, 1), (17, 200, 199)]
    hsv = []
    for r, g, b in colours:
        for pct in (None, 0, 33.3, 50, 99.9, 100, 150, -4):
            for fw in (5, 10):
                hsv.append({"r": r, "g": g, "b": b, "pct": pct, "fw": fw,
                            "hex": hx(bridge._briturn_hsv_packet(r, g, b, pct, fw))})
    out["hsv"] = hsv
    out["brightness"] = [{"pct": p, "hex": hx(bridge._briturn_brightness_packet(p))}
                         for p in (0, 0.4, 0.5, 33.3, 49.5, 50.4, 99.5, 99.9, 100, 150, -3)]
    out["cct"] = [{"cct": c, "bright": b, "hex": hx(bridge._briturn_cct_packet(c, b))}
                  for c in (0, 1, 49, 50, 100, 101, -5, 49.9) for b in (0, 20, 100, 250, -1)]
    st = time.struct_time((2026, 12, 8, 14, 5, 9, 1, 342, 0))  # Tuesday
    stamps = []
    for wday in range(7):
        st = time.struct_time((2026, 12, 8, 14, 5, 9, wday, 342, 0))
        bridge.time = types.SimpleNamespace(localtime=lambda s=st: s)
        stamps.append({"year": 2026, "month": 12, "day": 8, "hour": 14, "minute": 5, "second": 9,
                       "wday": wday, "hex": hx(bridge._briturn_set_time_packet())})
    out["time"] = stamps
    return out


# --- discovery ----------------------------------------------------------------

def discovery_vectors():
    payloads = [
        b"192.0.2.11,AABBCC001122,AK001-ZJ2002",
        b"192.0.2.11,AA:BB:CC:00:11:22,HF-LPB100",
        b"  192.0.2.12 , aa-bb-cc-00-11-33 , AK001-ZJ2101 \r\n",
        b"192.0.2.13,AABBCC001144,mod,extra,fields",
        b"192.0.2.14,AABBCC0011,AK001",
        b"192.0.2.14,AABBCC00114455,AK001",
        b"192.0.2.15,AABBCC001166,",
        b"192.0.2.15,AABBCC001166",
        b"not-an-ip,AABBCC001166,AK001",
        b"1.2.3,AABBCC001166,AK001",
        b"1.2.3.4.5,AABBCC001166,AK001",
        b"1234.2.3.4,AABBCC001166,AK001",
        b"192.0.2.16,AABBCC00116G,AK001",
        b"192.0.2.17,\xffAABBCC001177,AK001",
        b"",
        b"\x00\x01",
    ]
    return [{"payload": hx(p), "out": bridge.briturn_parse_reply(p)} for p in payloads] + [
        {"mac": m, "normalized": bridge.briturn_normalize_mac(m)}
        for m in ("AA:BB:CC:00:11:22", "aabbcc001122", "zz-AA-11")]


# --- state replies ------------------------------------------------------------

def status_vectors():
    replies = {
        "fw10_colour": FRAMES["fw10_colour"],
        "fw10_ack_prefix": FRAMES["fw10_ack_prefix"],
        "fw5_white": FRAMES["fw5_white"],
        "fw5_off": frame(power=0x24, mode=0x25, rgb=(1, 2, 3), warm=7, fw=5, cool=9),
        "long_tail": FRAMES["fw5_colour"] + bytes([1, 2, 3]),
        "two_preambles": frame(rgb=(9, 9, 9), fw=3) + frame(rgb=(8, 8, 8), fw=4),
        "preamble_late_short": bytes(20) + bytes([0x81, 0x5F, 0x23, 0x61]),
        "no_preamble": bytes(range(20, 40)),
        "short": bytes([0x81, 0x5F, 0x23]),
        "empty": b"",
        "none": None,
    }
    out = []
    for name, reply in replies.items():
        bridge._briturn_exchange = lambda ip, send, expect_reply=True, attempts=2, timeout=3.0, r=reply: r
        bridge._devices = [dict(MEMBERS[0])]
        result = bridge.handle_briturnstatus({"id": MEMBERS[0]["id"]})
        entry = {"name": name, "reply": hx(reply), "ok": result["ok"]}
        if result["ok"]:
            entry["status"] = {k: result[k] for k in ("on", "raw_power", "mode", "w", "cool", "firmware", "r", "g", "b")}
        else:
            entry["error"] = result["error"]
        bridge._briturn_fw_cache.clear()
        bridge._briturn_exchange = lambda *a, **k: reply
        state = bridge._briturn_read_state({"ip": IP_A, "id": "x"})
        entry["colourState"] = list(state) if state else None
        out.append(entry)
    return out


# --- set / group scenarios ----------------------------------------------------

REQUESTS = [
    {"on": True}, {"on": False}, {"r": 255, "g": 0, "b": 0}, {"r": 12, "g": 200, "b": 99, "w": 80},
    {"brightness": 50}, {"brightness": 0}, {"brightness": 150}, {"brightness": 33.3},
    {"r": 200, "g": 40, "b": 10, "brightness": 25}, {"on": True, "r": 0, "g": 0, "b": 255, "brightness": 80},
    {"r": 300, "g": -5, "b": 20}, {"r": 0, "g": 0, "b": 0, "brightness": 60},
    {"cct": 0}, {"cct": 100, "brightness": 40}, {"cct": 49.9, "brightness": 20.6},
    {"cct": 30, "r": 255, "g": 0, "b": 0}, {"on": False, "cct": 70},
    {"on": True, "brightness": 10}, {"on": True, "w": 50}, {},
]


def set_scenarios():
    out = []
    for fname, fbytes in FRAMES.items():
        for req in REQUESTS:
            net = FakeNet({IP_A: fbytes})
            reset_bridge(net)
            result = bridge.handle_briturnset(dict(req, id=MEMBERS[0]["id"]))
            entry = {"frame": fname, "request": req, "ok": result["ok"],
                     "packets": net.packets.get(IP_A, [])}
            if not result["ok"]:
                entry["error"] = result["error"]
            else:
                status = result["status"]
                entry["status"] = None
                if status.get("ok"):
                    entry["status"] = {k: status[k] for k in
                                       ("on", "raw_power", "mode", "w", "cool", "firmware", "r", "g", "b")}
                else:
                    entry["statusError"] = status["error"]
            out.append(entry)
    return out


def group_scenarios():
    out = []
    for fname, fbytes in FRAMES.items():
        for req in REQUESTS:
            net = FakeNet({IP_A: fbytes, IP_B: fbytes})
            reset_bridge(net)
            result = bridge.handle_briturnsetgroup(dict(req, group="g"))
            entry = {"frame": fname, "request": req, "ok": result["ok"]}
            if not result["ok"]:
                entry["error"] = result["error"]
            else:
                entry["results"] = result["results"]
                entry["packets"] = {m["id"]: net.packets.get(m["ip"], []) for m in MEMBERS}
            out.append(entry)
    return out


# --- timers -------------------------------------------------------------------

def e0_record(index, flag, hour, minute, mask, opcode=0x23, length=14, sec=0):
    action = (bytes([0xE0, 0x01, 0x00, opcode]) + bytes(14))[:length]
    return bytes([index, flag, hour, minute, sec, mask, length]) + action


def e0_table(*records):
    return bytes([0xE0, 0x06]) + b"".join(records)


def empty_record(index):
    return e0_record(index, 0, 0, 0, 0, length=0)


E0_TABLES = {
    "all_empty": e0_table(*[empty_record(i) for i in range(1, 7)]),
    "mixed": e0_table(
        e0_record(1, 0xF0, 7, 30, 0x02 | 0x04 | 0x08 | 0x10 | 0x20),
        e0_record(2, 0xF0, 22, 0, 0xFE, opcode=0x24),
        e0_record(3, 0x0F, 6, 15, 0x40 | 0x80),
        e0_record(4, 0xF0, 25, 0, 0x02),
        e0_record(5, 0xF0, 12, 59, 0x00, opcode=0x62),
        e0_record(6, 0xF0, 23, 59, 0x80, length=2)),
    "short_actions": e0_table(*[e0_record(i, 0xF0, i, i, 0x02, length=3) for i in range(1, 7)]),
    "trailing_junk": e0_table(*[e0_record(i, 0xF0, 8, 0, 0x02) for i in range(1, 7)]) + bytes([9, 9, 9]),
    "bad_minute_flag_other": e0_table(
        e0_record(1, 0xAB, 9, 61, 0x02), e0_record(2, 0xAB, 9, 5, 0x02),
        *[empty_record(i) for i in range(3, 7)]),
}
E0_INCOMPLETE = {
    "empty_buf": b"",
    "one_byte": b"\xe0",
    "wrong_header": b"\xe0\x07" + bytes(100),
    "header_only": b"\xe0\x06",
    "five_records": E0_TABLES["all_empty"][:2 + 7 * 5],
    "cut_in_action": E0_TABLES["mixed"][:30],
}


def e0_vectors():
    parse = []
    for name, buf in {**E0_TABLES, **E0_INCOMPLETE}.items():
        parse.append({"name": name, "buf": hx(buf), "slots": bridge._briturn_parse_e0_timers(buf)})
    entries = [
        {"time": "07:30", "days": ["mon", "tue", "wed", "thu", "fri"], "action": "on"},
        {"time": "22:00", "days": ["MON", "Sun"], "action": "OFF"},
        {"time": "00:00", "days": ["sat"]},
        {"time": "7:30", "days": ["mon"], "action": "on"},
        {"time": "24:00", "days": ["mon"], "action": "on"},
        {"time": "12:60", "days": ["mon"], "action": "on"},
        {"time": "12:30", "days": [], "action": "on"},
        {"time": "12:30", "days": ["xyz"], "action": "on"},
        {"time": "12:30", "action": "on"},
        {"time": "12:30", "days": ["mon", "mon", "tue"], "action": "off"},
        {"time": None, "days": ["mon"]},
        {},
    ]
    frames = []
    for entry in entries:
        for index in (1, 6):
            item = {"index": index, "entry": entry}
            try:
                item["hex"] = hx(bridge._briturn_e0_slot_frame(index, entry))
            except ValueError as err:
                item["error"] = str(err)
            frames.append(item)
    # A colour action is rejected only after time and days validate.
    for entry in ({"time": "12:30", "days": ["mon"], "action": "colour"},
                  {"time": "bad", "days": ["mon"], "action": "colour"},
                  {"time": "12:30", "days": [], "action": "colour"}):
        item = {"index": 2, "entry": entry}
        try:
            item["hex"] = hx(bridge._briturn_e0_slot_frame(2, entry))
        except ValueError as err:
            item["error"] = str(err)
        frames.append(item)
    assert bridge._briturn_e0_slot_frame(3, None) == bridge._briturn_e0_slot_frame(3, {})
    bridge.time = types.SimpleNamespace(sleep=lambda s: None, time=time.time, localtime=time.localtime)
    writes = []
    for subset in ([], entries[:2], entries[:6], entries[2:5]):
        fake = FakeSock(b"")
        socket.create_connection = lambda *a, **k: fake
        ok = bridge._briturn_write_e0_timers({"ip": IP_A}, subset)
        writes.append({"entries": subset, "ok": ok, "hex": hx(b"".join(fake.sent))})
    return {"parse": parse, "frames": frames, "writes": writes}


def legacy_vectors():
    entries = [
        {"time": "07:30", "days": ["mon", "tue"], "action": "on"},
        {"time": "22:00", "days": ["sat", "sun"], "action": "off"},
        {"time": "08:15", "days": ["fri"], "action": "on", "r": 10, "g": 300, "b": -4},
        {"time": "08:15", "days": ["fri"], "action": "on", "r": 10, "g": 20},
        {"time": "09:00", "action": "on"},
        {"time": "09:00", "days": [], "action": "off"},
        {"time": "09:00", "days": ["nope"], "action": "on"},
        {"time": "9:00", "days": ["mon"]},
        {"time": "24:01", "days": ["mon"]},
        {},
    ]
    slots = [{"entry": e, "hex": hx(bridge._briturn_timer_slot(e))} for e in entries]
    table_entries = entries[:6]
    tables = []
    for n in (0, 2, 6):
        subset = table_entries[:n]
        st = time.struct_time((2026, 12, 8, 14, 5, 9, 1, 342, 0))
        bridge.time = types.SimpleNamespace(localtime=lambda s=st: s, sleep=lambda s: None, time=time.time)
        net = FakeNet({})
        bridge._briturn_exchange = net.exchange
        bridge._briturn_firmware = lambda config, attempts=None: 5
        bridge._devices = [dict(MEMBERS[0])]
        fake = FakeSockFactory(b"")
        socket.create_connection = fake
        bridge.handle_briturntimerset({"id": MEMBERS[0]["id"], "timers": subset})
        tables.append({"entries": subset, "packets": net.packets[IP_A]})
    return {"slots": slots, "writes": tables}


class FakeSock:
    def __init__(self, data):
        self.data = data
        self.sent = []

    def settimeout(self, value):
        pass

    def sendall(self, data):
        self.sent.append(bytes(data))

    def recv(self, size):
        if not self.data:
            raise socket.timeout()
        chunk, self.data = self.data[:size], self.data[size:]
        return chunk

    def close(self):
        pass


class FakeSockFactory:
    def __init__(self, data):
        self.data = data

    def __call__(self, address, timeout=None):
        return FakeSock(self.data)


def timer_read_vectors():
    """handle_briturntimers end to end over a faked socket."""
    out = []
    bridge.time = types.SimpleNamespace(sleep=lambda s: None, time=time.time, localtime=time.localtime)
    bridge._devices = [dict(MEMBERS[0])]
    for name, table in E0_TABLES.items():
        bridge._briturn_firmware = lambda config, attempts=None: 10
        socket.create_connection = FakeSockFactory(table)
        result = bridge.handle_briturntimers({"id": MEMBERS[0]["id"]})
        out.append({"name": "e0_" + name, "firmware": 10, "reply": hx(table), "result": result})
    legacy = bytearray(2)
    legacy[0:2] = b"\x22\x2a"
    slots = [
        bytes([0xF0, 0, 0, 0, 7, 30, 0, 0x06, 0x00, 0, 0, 0, 0, 0xF0]),
        bytes([0xF0, 0, 0, 0, 22, 0, 0, 0xC0, 0x00, 0, 0, 0, 0, 0x0F]),
        bytes([0x0F, 0, 0, 0, 8, 15, 0, 0x20, 0x61, 1, 2, 3, 0, 0xF0]),
        bytes([0x0F, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x0F]),
        bytes([0x0F, 0, 0, 0, 0, 5, 0, 0x02, 0, 0, 0, 0, 0, 0xF0]),
        bytes(14),
    ]
    legacy_reply = bytes(legacy) + b"".join(slots)
    bridge._briturn_firmware = lambda config, attempts=None: 5
    socket.create_connection = FakeSockFactory(legacy_reply)
    result = bridge.handle_briturntimers({"id": MEMBERS[0]["id"]})
    out.append({"name": "legacy", "firmware": 5, "reply": hx(legacy_reply), "result": result})
    return out


def main():
    real = (socket.create_connection, bridge.time, bridge._briturn_firmware, bridge._briturn_exchange)
    document = {
        "builders": builder_vectors(),
        "discovery": discovery_vectors(),
        "status": status_vectors(),
        "set": set_scenarios(),
        "group": group_scenarios(),
        "e0": e0_vectors(),
        "legacy": legacy_vectors(),
        "timerReads": timer_read_vectors(),
        "frames": {name: hx(value) for name, value in FRAMES.items()},
        "e0Tables": {name: hx(value) for name, value in E0_TABLES.items()},
    }
    socket.create_connection, bridge.time, bridge._briturn_firmware, bridge._briturn_exchange = real
    json.dump(document, sys.stdout, indent=1, sort_keys=True)
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
