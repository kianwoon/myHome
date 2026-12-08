#!/usr/bin/env python3
"""Golden vectors for the Swift TuyaOpenAPI target, generated from tinytuya.

    python3 gen_vectors.py > vectors.json

Runs the repo's real tinytuya.Cloud (and bridge.fetch_spec) with FAKE
credentials, a fixed clock per case and scripted `requests.get/request`
replacements, so nothing touches the network and tinytuya.json is never read
(credentials are always passed explicitly). Each case records the exact
requests tinytuya sent (method, url, headers, body) and what it returned; the
Swift tests replay the same canned responses and compare byte for byte.
"""

import json
import sys
import time
from pathlib import Path

REPO = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(REPO))

import requests  # noqa: E402

import bridge  # noqa: E402
import tinytuya  # noqa: E402
from tinytuya.core.const import DEVICEFILE_SAVE_VALUES  # noqa: E402
from tinytuya.core.error_helper import error_codes  # noqa: E402

CloudClass = tinytuya.Cloud
CLOUD_MODULE = sys.modules["tinytuya.Cloud"]

API_KEY = "fakeaccesskey0000000"
API_SECRET = "fakesecret000000000000000000000"
TOKEN = "faketoken00000000000000000000"
T1 = 1700000000.0
T2 = 1700000321.0

REGION_CODES = ["us", "az", "US", "us-e", "ue", "eu", "eu-w", "we", "in", "sg", "cn", "xx", "Eu"]


class FakeResponse:
    def __init__(self, text):
        self.text = text
        self.content = text.encode("utf-8")
        self.status_code = 200


class Net:
    def __init__(self, responses):
        self.responses = list(responses)
        self.sent = []

    def _reply(self):
        if not self.responses:
            raise RuntimeError("no scripted response left")
        item = self.responses.pop(0)
        return FakeResponse(item if isinstance(item, str) else json.dumps(item))

    def get(self, url, headers=None, **kw):
        self.sent.append({"method": "GET", "url": url, "headers": dict(headers or {}), "body": ""})
        return self._reply()

    def request(self, method, url, headers=None, data=None, **kw):
        body = data if isinstance(data, str) else ""
        self.sent.append({"method": method, "url": url, "headers": dict(headers or {}), "body": body})
        return self._reply()


def ok(result=None, **extra):
    body = {"result": result, "success": True, "t": 1700000000123}
    body.update(extra)
    return body


def fail(msg, code=1106):
    return {"success": False, "code": code, "msg": msg, "t": 1700000000123}


TOKEN_REPLY = {"result": {"access_token": TOKEN, "expire_time": 7200, "refresh_token": "r", "uid": "u"},
               "success": True, "t": 1700000000123}


RENEWED_REPLY = {"result": {"access_token": "fakerenewedtoken0000000000", "expire_time": 7200},
                 "success": True, "t": 1700000000123}


def classify(res):
    if isinstance(res, dict) and "Error" in res and "Err" in res and "success" not in res:
        return {"error": res}
    return {"result": res}


def run(name, op, args, call, responses, region="us", initial_token=TOKEN, device_id=None, when=T1, kind="typed"):
    net = Net(responses)
    real = (requests.get, requests.request, time.time)
    requests.get, requests.request, time.time = net.get, net.request, lambda: when
    raised = None
    try:
        cloud = CloudClass(apiRegion=region, apiKey=API_KEY, apiSecret=API_SECRET, apiDeviceID=device_id,
                           initial_token=initial_token)
        try:
            res = call(cloud)
        except Exception as exc:  # recorded, the Swift side must also fail
            raised, res = type(exc).__name__, None
    finally:
        requests.get, requests.request, time.time = real
    case = {"name": name, "op": op, "args": args, "region": region, "initialToken": initial_token,
            "deviceID": device_id, "timeMs": int(when * 1000), "responses": responses,
            "requests": net.sent, "unusedResponses": len(net.responses)}
    if raised:
        case["raises"] = raised
    elif kind == "room":
        # the bridge's _cloud_result: the reply's "result", or None for a failure body
        case["expect"] = {"result": res.get("result") if isinstance(res, dict) else None}
    elif kind == "timer":
        case["expect"] = {"result": res.get("result")} if isinstance(res, dict) and res.get("success") else {"failed": True}
    elif op == "getdevices" and isinstance(res, dict):
        # a raw Tuya failure body (or error dict) comes back unchanged instead of a roster list
        case["expect"] = {"error": res}
    else:
        case["expect"] = classify(res)
    return case


def devices(count, uid="uid-A", with_key=True, start=0):
    out = []
    for i in range(start, start + count):
        item = {"id": "dev%03d" % i, "name": " Lamp %d " % i, "uid": uid, "category": "dj",
                "product_id": "pid%d" % (i % 3), "product_name": "Lamp", "model": "M1", "icon": "smart/icon/%d.png" % i,
                "biz_type": 18, "sub": False, "online": True, "ip": "203.0.113.%d" % (i % 250)}
        if with_key:
            item["local_key"] = "key%03d" % i
            item["gateway_id"] = "gw%03d" % i
        out.append(item)
    return out


def factory(devs):
    return ok([{"id": d["id"], "mac": "aa:bb:cc:00:00:%02x" % (n % 250), "uuid": "uuid-" + d["id"], "sn": "sn%d" % n}
               for n, d in enumerate(devs)])


def build_cases():
    cases = []
    # token fetch + region table
    cases.append(run("token_fetch", "connect", {}, lambda c: c.token, [TOKEN_REPLY], initial_token=None))
    cases.append(run("token_fetch_failure", "connect", {}, lambda c: c.error, [fail("clientId is invalid", 1004)],
                     initial_token=None))
    cases.append(run("token_fetch_bad_json", "connect", {}, lambda c: c.error, ["<html>502 it's down</html>"],
                     initial_token=None))
    cases.append(run("token_fetch_eu_other_time", "connect", {}, lambda c: c.token, [TOKEN_REPLY], region="eu",
                     initial_token=None, when=T2))
    net_region = {}
    for code in REGION_CODES:
        net_region[code] = CloudClass(apiRegion=code, apiKey=API_KEY, apiSecret=API_SECRET, initial_token="x").urlhost
    # status / command / connect status
    cases.append(run("getstatus", "getstatus", {"id": "dev001"}, lambda c: c.getstatus("dev001"),
                     [ok([{"code": "switch_1", "value": True}, {"code": "bright", "value": 3.5}])]))
    cases.append(run("getstatus_failure", "getstatus", {"id": "dev001"}, lambda c: c.getstatus("dev001"),
                     [fail("permission deny's here", 1106)]))
    cases.append(run("getstatus_quota", "getstatus", {"id": "dev001"}, lambda c: c.getstatus("dev001"),
                     [{"code": 28841004, "msg": "Trial quota exhausted", "success": False, "t": 1}], region="eu"))
    cmd = {"commands": [{"code": "switch_1", "value": True}, {"code": "colour", "value": "café \"x\" \U0001F600"},
                        {"code": "bright", "value": 12.5}, {"code": "n", "value": None}]}
    cases.append(run("sendcommand", "sendcommand", {"id": "dev001", "commands": cmd},
                     lambda c: c.sendcommand("dev001", cmd), [ok(True)]))
    # the bridge's wake path passes a bare list (bridge.py:2334)
    bare = [{"code": "switch_led", "value": False}]
    cases.append(run("sendcommand_list_body", "sendcommand", {"id": "dev001", "commands": bare},
                     lambda c: c.sendcommand("dev001", bare), [ok(True)], region="eu"))
    # the bridge builds a new Cloud per call: token fetched first, then the call, in one sequence
    cases.append(run("lazy_token_getstatus", "getstatus", {"id": "dev001"}, lambda c: c.getstatus("dev001"),
                     [TOKEN_REPLY, ok([{"code": "switch_1", "value": True}])], initial_token=None, when=T2))
    cases.append(run("lazy_token_cloudrequest", "cloudrequest", {"url": "/v1.0/devices/dev001", "action": "GET"},
                     lambda c: c.cloudrequest("/v1.0/devices/dev001", "GET"), [TOKEN_REPLY, ok({"uid": "u1"})],
                     initial_token=None))
    cases.append(run("sendcommand_failure", "sendcommand", {"id": "dev001", "commands": cmd},
                     lambda c: c.sendcommand("dev001", cmd), [fail("command or value not support", 2008)]))
    cases.append(run("getconnectstatus_online", "getconnectstatus", {"id": "dev001"},
                     lambda c: c.getconnectstatus("dev001"), [ok({"online": True, "uid": "u"})]))
    cases.append(run("getconnectstatus_offline", "getconnectstatus", {"id": "dev001"},
                     lambda c: c.getconnectstatus("dev001"), [ok({"online": False})]))
    cases.append(run("getconnectstatus_failure", "getconnectstatus", {"id": "dev001"},
                     lambda c: c.getconnectstatus("dev001"), [fail("device is not exist", 1106)]))
    cases.append(run("getconnectstatus_malformed", "getconnectstatus", {"id": "dev001"},
                     lambda c: c.getconnectstatus("dev001"), [ok({"uid": "u"})]))
    # rename, specs
    cases.append(run("rename", "cloudrequest", {"url": "/v1.0/devices/dev001", "action": "PUT", "post": {"name": "Kitchen é"}},
                     lambda c: c.cloudrequest("/v1.0/devices/dev001", "PUT", post={"name": "Kitchen é"}), [ok(True)]))
    spec = ok({"category": "dj", "functions": [{"code": "switch_led", "dp_id": 20, "type": "Boolean", "values": "{}"}],
               "status": [{"code": "switch_led", "dp_id": 20, "type": "Boolean", "values": "{}"},
                          {"code": "battery_percentage", "dp_id": 4, "type": "Integer",
                           "values": "{\"unit\":\"%\",\"min\":0,\"max\":100,\"scale\":0,\"step\":1}"}]})
    cases.append(run("specifications", "cloudrequest", {"url": "/v1.1/devices/dev001/specifications", "action": "GET"},
                     lambda c: c.cloudrequest("/v1.1/devices/dev001/specifications", "GET"), [spec]))
    cases.append(run("getdps", "getdps", {"id": "dev001"}, lambda c: c.getdps("dev001"), [spec]))
    cases.append(run("getfunctions", "getfunctions", {"id": "dev001"}, lambda c: c.getfunctions("dev001"), [spec]))
    cases.append(run("getproperties", "getproperties", {"id": "dev001"}, lambda c: c.getproperties("dev001"), [spec]))

    class SpecCloud:
        def cloudrequest(self, url, action=None, post=None, query=None):
            return spec
    cases.append({"name": "fetchspec_parse", "op": "fetchspec", "args": {"id": "dev001"}, "response": spec,
                  "expect": {"result": {"spec": bridge.fetch_spec(SpecCloud(), "dev001")[0],
                                         "codes": bridge.fetch_spec(SpecCloud(), "dev001")[1]}},
                  "requests": [], "responses": []})
    cases.append({"name": "fetchspec_none", "op": "fetchspec", "args": {"id": "dev001"}, "response": fail("nope"),
                  "expect": {"result": None}, "requests": [], "responses": []})
    # home / room endpoints behind the bridge's room map (bridge.py:2068-2098)
    room_calls = [
        ("room_detail", {"id": "dev001"}, "/v1.0/devices/dev001", ok({"uid": "u1", "name": "Lamp"})),
        ("room_homes", {"uid": "u1"}, "/v1.0/users/u1/homes", ok([{"home_id": 5, "name": "Home"}])),
        ("room_rooms", {"home": "5"}, "/v1.0/homes/5/rooms", ok({"rooms": [{"room_id": 9, "name": "Kitchen"}]})),
        ("room_devices", {"home": "5", "room": "9"}, "/v1.0/homes/5/rooms/9/devices", ok([{"id": "dev001"}])),
    ]
    for name, args, url, reply in room_calls:
        cases.append(run(name, name, args, lambda c, u=url: c.cloudrequest(u, "GET"), [reply], kind="room"))
        cases.append(run(name + "_failure", name, args, lambda c, u=url: c.cloudrequest(u, "GET"),
                         [fail("home not found", 2001)], kind="room"))
    # generic cloudrequest: query encodings, verbs, truthiness
    cases.append(run("cloudrequest_query_dict", "cloudrequest",
                     {"url": "/v1.0/devices/dev001/logs", "query": {"type": "1,7", "size": "100", "name": "a b/cé&~"}},
                     lambda c: c.cloudrequest("/v1.0/devices/dev001/logs", query={"type": "1,7", "size": "100", "name": "a b/cé&~"}),
                     [ok({"logs": []})]))
    cases.append(run("cloudrequest_query_string", "cloudrequest", {"url": "/v1.0/devices", "query_string": "?a=1&b=2"},
                     lambda c: c.cloudrequest("/v1.0/devices", query="?a=1&b=2"), [ok([])]))
    cases.append(run("cloudrequest_post_default", "cloudrequest", {"url": "/v1.0/x", "post": {"a": [1, 2, {"b": None}]}},
                     lambda c: c.cloudrequest("/v1.0/x", post={"a": [1, 2, {"b": None}]}), [ok(1)]))
    cases.append(run("cloudrequest_post_empty_is_get", "cloudrequest", {"url": "/v1.0/x", "post": {}},
                     lambda c: c.cloudrequest("/v1.0/x", post={}), [ok(1)]))
    cases.append(run("cloudrequest_lowercase_put", "cloudrequest", {"url": "/v1.0/x", "action": "put", "post": {"a": 1}},
                     lambda c: c.cloudrequest("/v1.0/x", "put", post={"a": 1}), [ok(1)]))
    cases.append(run("cloudrequest_delete", "cloudrequest", {"url": "/v1.0/x", "action": "DELETE"},
                     lambda c: c.cloudrequest("/v1.0/x", "DELETE"), [ok(1)]))
    cases.append(run("cloudrequest_invalid_json", "cloudrequest", {"url": "/v1.0/x"},
                     lambda c: c.cloudrequest("/v1.0/x"), ["not json é 'q'\n"]))
    # token renewal on "token invalid"
    cases.append(run("token_invalid_then_renewed", "getstatus", {"id": "dev001"}, lambda c: c.getstatus("dev001"),
                     [{"code": 1010, "msg": "token invalid", "success": False, "t": 1}, RENEWED_REPLY,
                      ok([{"code": "switch_1", "value": False}])]))
    cases.append(run("token_invalid_twice", "getstatus", {"id": "dev001"}, lambda c: c.getstatus("dev001"),
                     [{"code": 1010, "msg": "token invalid", "success": False, "t": 1}, TOKEN_REPLY,
                      {"code": 1010, "msg": "token invalid", "success": False, "t": 1}]))
    cases.append(run("token_invalid_renew_fails", "getstatus", {"id": "dev001"}, lambda c: c.getstatus("dev001"),
                     [{"code": 1010, "msg": "token invalid", "success": False, "t": 1}, fail("sign invalid", 1004)]))
    # timers (the bridge's schedule URLs)
    base = "/v1.0/devices/dev001/timers"
    tl = ok([{"category": "cat1", "groups": [{"group_id": "g1", "timers": [{"time": "08:00", "status": 1}]}]}])
    body = {"category": "app", "groups": [{"loops": "1111100", "timers": [{"time": "08:00", "functions": [{"code": "switch_1", "value": True}]}]}],
            "alias_name": "Morning"}
    timer_calls = [
        ("timers_list", "timers_list", {"id": "dev001"}, (base, None, None), tl),
        ("timers_category", "timers_category", {"id": "dev001", "category": "cat1"}, (base + "/categories/cat1", None, None), tl),
        ("timers_add", "timers_add", {"id": "dev001", "body": body}, (base, "POST", body), ok({"group_id": "77"})),
        ("timers_update", "timers_update", {"id": "dev001", "group": "77", "body": body}, (base + "/groups/77", "PUT", body), ok(True)),
        ("timers_delete", "timers_delete", {"id": "dev001", "category": "cat1", "group": "77"},
         (base + "/categories/cat1/groups/77", "DELETE", None), ok(True)),
        ("timers_status", "timers_status", {"id": "dev001", "category": "cat1", "group": "77", "status": 0},
         (base + "/categories/cat1/groups/77/status", "PUT", {"status": 0}), ok(True)),
    ]
    for name, op, args, (url, action, post), reply in timer_calls:
        cases.append(run(name, op, args, lambda c, u=url, a=action, p=post: c.cloudrequest(u, a, post=p), [reply], kind="timer"))
        cases.append(run(name + "_failure", op, args, lambda c, u=url, a=action, p=post: c.cloudrequest(u, a, post=p),
                         [fail("no permission", 1106)], kind="timer"))
    # device roster: apiDeviceID path (two ids, one uid shared, one distinct)
    d_a, d_b = devices(2, "uid-A"), devices(1, "uid-B", start=5)
    cases.append(run("getdevices_by_device_id", "getdevices", {}, lambda c: c.getdevices(False),
                     [ok({"uid": "uid-A"}), ok({"uid": "uid-A"}), ok({"uid": "uid-B"}), ok(d_a), ok(d_b), factory(d_a + d_b)],
                     device_id="devX, devY ,devZ"))
    cases.append(run("getdevices_uid_failure", "getdevices", {}, lambda c: c.getdevices(False), [fail("no such device", 1106)],
                     device_id="devX"))
    cases.append(run("getdevices_no_uid", "getdevices", {}, lambda c: c.getdevices(False), [ok({})], device_id="devX"))
    # roster without apiDeviceID: two pages, user fan-out, two factory-info batches
    p1, p2 = devices(30, "uid-A", with_key=False), devices(21, "uid-A", with_key=False, start=30)
    full = devices(51, "uid-A")
    cases.append(run("getdevices_all_paged", "getdevices", {}, lambda c: c.getdevices(False),
                     [ok({"devices": p1, "has_more": True, "last_row_key": "rk 1/=", "total": 51}),
                      ok({"devices": p2, "has_more": False, "total": 51}),
                      ok({"list": full, "has_more": False, "total": 51}),
                      factory(full[:50]), factory(full[50:])]))
    cases.append(run("getdevices_all_quota", "getdevices", {}, lambda c: c.getdevices(False),
                     [{"code": 28841004, "msg": "Trial quota exhausted", "success": False, "t": 1}]))
    cases.append(run("getdevices_all_no_users", "getdevices", {}, lambda c: c.getdevices(False),
                     [ok({"devices": [{"id": "lone", "name": "Lone"}], "has_more": False}), factory([{"id": "lone"}])], region="in"))
    cases.append(run("getdevices_user_page_failure", "getdevices", {}, lambda c: c.getdevices(False),
                     [ok({"devices": devices(1, "uid-A", with_key=False), "has_more": False}), fail("quota", 28841004)]))
    return cases, net_region


def main():
    cases, region_hosts = build_cases()
    default_host = region_hosts["xx"]
    table = {k.lower(): v for k, v in region_hosts.items() if v != default_host}
    doc = {"apiKey": API_KEY, "apiSecret": API_SECRET, "token": TOKEN, "defaultHost": default_host,
           "regionHosts": table, "regionLookups": region_hosts,
           "errorMessages": {str(k): v for k, v in error_codes.items() if k is not None},
           "rosterFields": list(DEVICEFILE_SAVE_VALUES), "factoryInfoFields": ["mac", "uuid", "sn"],
           "cases": cases}
    json.dump(doc, sys.stdout, indent=1, ensure_ascii=True)
    sys.stdout.write("\n")


if __name__ == "__main__":
    main()
