#!/usr/bin/env python3
"""Generate golden parity vectors for the Swift TuyaCloud target from appapi.py.

Runs the real Python client with FAKE credentials, a fixed clock and a scripted
`session.post`, and prints one JSON document (vectors.json) to stdout:

    python3 gen_vectors.py > vectors.json

Nothing here touches the network and no real client id or secret is used. The
Swift tests replay the same inputs and compare the request bytes
(`requests.Request(...).prepare()` url and body) and the mapped results.
"""

import json
import random
import sys
import types
from pathlib import Path

REPO = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(REPO))

import requests  # noqa: E402

import appapi  # noqa: E402

FAKE_CLIENT_ID = "fakeclientid0000000000"
FAKE_SECRET = "fake-secret-for-parity-tests-only"
FIXED_TIME = 1700000000.0
REGION = "eu"
ENDPOINT_TEMPLATE = "https://a1.tuya%s.com/api.json"
TIMEOUT = 20

appapi.time = types.SimpleNamespace(time=lambda: FIXED_TIME)

CONFIG = {
    "clientId": FAKE_CLIENT_ID,
    "secret": FAKE_SECRET,
    "region": REGION,
    "endpointTemplate": ENDPOINT_TEMPLATE,
    "userAgent": appapi.USER_AGENT,
    "apiVersion": appapi.API_VERSION,
    "timerVersion": appapi.TIMER_VERSION,
    "timerType": appapi.TIMER_TYPE,
    "requestTimeoutSeconds": TIMEOUT,
    "sessionTTLSeconds": appapi.SESSION_TTL,
}

_rng = random.Random(20260101)
MODULUS_2048 = str(_rng.getrandbits(2048) | (1 << 2047) | 1)
MODULUS_1024 = str(_rng.getrandbits(1024) | (1 << 1023) | 1)
EXPONENT = "65537"


def ok(result):
    return {"success": True, "result": result}


def err(code):
    return {"success": False, "errorCode": code}


class FakeResponse(object):
    def __init__(self, entry):
        self._entry = entry

    def json(self):
        if isinstance(self._entry, dict) and "__raw__" in self._entry:
            raise ValueError("not json")
        return self._entry


class FakeSession(object):
    """Captures each post() as the prepared request, replays scripted replies."""

    def __init__(self, responses):
        self.responses = list(responses)
        self.requests = []

    def post(self, url, params=None, data=None, headers=None, timeout=None):
        prepared = requests.Request(
            "POST", url, params=params, data=data, headers=headers).prepare()
        self.requests.append({
            "url": prepared.url,
            "body": prepared.body,
            "contentType": prepared.headers.get("Content-Type"),
            "userAgent": prepared.headers.get("User-Agent"),
            "timeout": timeout,
        })
        return FakeResponse(self.responses.pop(0))


def make_api(responses, password="", email="user@example.invalid", country="1"):
    api = appapi.TuyaAppAPI(
        FAKE_CLIENT_ID, FAKE_SECRET, REGION, country, email, password)
    api._session = FakeSession(responses)
    return api


# MARK: - request vectors

REQUEST_CASES = [
    {"name": "no_payload", "action": "tuya.m.location.list", "version": "1.0"},
    {"name": "payload", "action": "thing.m.device.get", "version": "4.1",
     "payload": {"devId": "vdevo123456"}},
    {"name": "gid_int_extra", "action": "tuya.m.my.group.device.list",
     "version": "1.0", "extra": [["gid", 12345]]},
    {"name": "gid_string_extra", "action": "tuya.m.my.group.device.list",
     "version": "1.0", "extra": [["gid", "abc 123+x"]]},
    {"name": "non_ascii_and_escapes", "action": "thing.m.device.name.update",
     "version": "1.0",
     "payload": {"devId": "a/b",
                 "name": "Café 照明 \U0001F600 \"q\" \\ / \n\t\u0001\u007f &=+% ~"}},
    {"name": "publish_dps_string", "action": "thing.m.device.dp.publish",
     "version": "1.0",
     "payload": {"devId": "x", "dps": json.dumps(
         {"1": True, "20": 1.5, "2": "white"}, separators=(",", ":"))}},
    {"name": "gid_in_payload_nested", "action": "thing.m.room.list",
     "version": "3.0", "payload": {"gid": 99, "list": [1, "two", None, False, {"k": []}]}},
    {"name": "login_no_session", "action": "tuya.m.user.email.token.create",
     "version": "1.0", "requiresSid": False,
     "payload": {"countryCode": "1", "email": "a+b@example.invalid"}},
]


def request_vectors():
    vectors = []
    for case in REQUEST_CASES:
        api = make_api([ok(None)])
        api._sid = "sid-fake-0123456789"
        extra = {key: value for key, value in case.get("extra", [])} or None
        api._api(case["action"], case.get("payload"), extra_params=extra,
                 requires_sid=case.get("requiresSid", True),
                 version=case["version"])
        vector = dict(case)
        vector["sid"] = "sid-fake-0123456789"
        vector["expected"] = api._session.requests[0]
        vectors.append(vector)
    return vectors


def hash_vectors():
    inputs = ["", "abc", "{\"devId\":\"x\"}", "Café \U0001F600"]
    return [{"input": text, "hash": appapi.TuyaAppAPI._mobile_hash(text)}
            for text in inputs]


def sign_vectors():
    api = make_api([])
    cases = [
        [["a", "x.y"], ["clientId", FAKE_CLIENT_ID], ["v", "1.0"], ["time", "1700000000"]],
        [["time", "1"], ["a", "act"], ["gid", "777"], ["sid", "s"],
         ["postData", "{\"k\":\"v\"}"]],
        [["postData", "Café 照明"], ["B", "upper"], ["a", "lower"], ["_u", "x"]],
    ]
    return [{"pairs": pairs, "sign": api._sign(dict(pairs))} for pairs in cases]


def rsa_vectors():
    cases = []
    for label, modulus, password in (
            ("rsa2048", MODULUS_2048, "secret-fake-pw"),
            ("rsa1024_short", MODULUS_1024, "secret-fake-pw")):
        cases.append({
            "name": label,
            "modulus": modulus,
            "exponent": EXPONENT,
            "password": password,
            "hex": appapi.TuyaAppAPI._enc_password(modulus, EXPONENT, password),
        })
    cases.append({
        "name": "small_message_zero_pad", "modulus": MODULUS_1024,
        "exponent": "3", "message": "01", "hex":
            appapi.TuyaAppAPI._plain_rsa_encrypt(
                int(MODULUS_1024), 3, bytes([1])).hex()})
    return cases


# MARK: - normalisation vectors

SAMPLE_BEANS = [
    {"category": {"category": "switch_1", "status": 1},
     "groups": [
         {"id": "g1", "timers": [
             {"time": "08:30", "loops": "1111100", "status": 1,
              "aliasName": "Morning", "dps": "{\"1\":true,\"20\":false}"},
             {"time": "", "loops": None, "dps": {"2": "x"}, "alias_name": "legacy"},
             {"time": 830, "loops": "0000000", "status": 0, "dps": "not json"},
             "junk",
         ]},
         {"groupId": "g2", "timers": []},
         "junk",
         {"id": "", "groupId": 7},
     ]},
    {"category": "plain_cat", "groups": "bad"},
    {"category": None},
    "junk",
]

SAMPLE_SCHEMA = [
    {"id": 1, "code": "switch_1", "type": "obj", "property": {"type": "bool"}},
    {"id": 4, "code": "mode", "property": {"type": "enum", "range": ["a", "b"]}},
    {"id": 5, "code": "bright", "property": {
        "type": "value", "min": 10, "max": 1000, "scale": 0, "step": 1, "unit": "%", "extra": 1}},
    {"id": 6, "code": "txt", "property": {"type": "string"}},
    {"id": 7, "code": "bits", "property": {"type": "BITMAP", "label": ["x"]}},
    {"id": 8, "code": "blob", "type": "raw"},
    {"id": 9, "code": "odd", "type": "obj", "property": {"type": "mystery"}},
    {"id": 0, "code": "zero", "property": {"type": "bool"}},
    {"id": None, "code": "nodp"},
    {"id": 10, "code": ""},
    "junk",
]


def normalise_vectors():
    spec, codes = appapi._normalise_schema(SAMPLE_SCHEMA)
    return {
        "timerBeans": SAMPLE_BEANS,
        "timerEntries": appapi._normalise_timer_entries(SAMPLE_BEANS),
        "schema": SAMPLE_SCHEMA,
        "schemaResult": {"spec": spec, "codes": codes},
    }


# MARK: - scenario vectors

DEV_A = {"devId": "bf01fake", "name": "Lamp", "mac": "aabbccddeeff",
         "localKey": "k1fake", "uuid": "u1", "category": "dj",
         "productId": "pid1", "virtual": False, "iconUrl": "icon-a",
         "moduleMap": {"wifi": {"isOnline": True}, "ble": {"isOnline": False}}}
DEV_B = {"devId": "bf02fake", "name": "", "mac": "short", "virtual": True,
         "moduleMap": {"wifi": {"isOnline": False}, "other": {"x": 1}}}
TOKEN_REPLY = {"publicKey": MODULUS_1024, "exponent": EXPONENT, "token": "tok-fake"}
LOGIN_REPLY = {"sid": "sid-new-fake", "at": "at-new-fake"}
OLD_SID = "sid-old-fake"
PW = "pw-fake"

TIMER_BODY = {
    "category": "switch_1", "loops": "1111100", "time_zone": "+08:00",
    "alias_name": "Café timer",
    "instruct": [{"time": "07:15", "functions": [
        {"code": "switch_1", "value": True}, {"code": "", "value": 1},
        {"code": "bright", "value": 500}, {"code": "switch_1", "value": False}]}],
}
TIMER_LIST = [{"category": {"category": "switch_1", "status": 1}, "groups": [
    {"id": "gnew", "timers": [{"time": "07:15", "loops": "1111100", "status": 1,
                               "dps": "{\"switch_1\":false}"}]}]}]

SCENARIOS = [
    {"name": "getdevices_ok", "sid": OLD_SID, "password": "",
     "call": {"method": "getdevices"},
     "responses": [ok([{"groupId": 111}, {"groupId": "222"}, {"name": "x"}, "junk", {"groupId": 0}]),
                   ok([DEV_A, {"name": "nodevid"}, "x"]), ok([DEV_B]).copy()]},
    {"name": "getdevices_retry_with_password", "sid": OLD_SID, "password": PW,
     "call": {"method": "getdevices"},
     "responses": [err("USER_SESSION_INVALID"), ok(TOKEN_REPLY), ok(LOGIN_REPLY),
                   ok([{"groupId": 1}]), ok([DEV_A])]},
    {"name": "getdevices_session_error_passwordless", "sid": OLD_SID, "password": "",
     "call": {"method": "getdevices"}, "responses": [err("USER_TOKEN_INVALID")]},
    {"name": "getdevices_login_first_rejected", "sid": None, "password": PW,
     "call": {"method": "getdevices"},
     "responses": [err("USER_NOT_FOUND")]},
    {"name": "getdevices_ttl_refresh_rejected", "sid": OLD_SID, "password": PW,
     "savedAt": int(FIXED_TIME) - 4000, "call": {"method": "getdevices"},
     "responses": [err("USER_NOT_FOUND")]},
    {"name": "getdevices_fresh_session_no_login", "sid": OLD_SID, "password": PW,
     "savedAt": int(FIXED_TIME) - 100, "call": {"method": "getdevices"},
     "responses": [ok([])]},
    {"name": "login_bad_token_reply", "sid": None, "password": PW,
     "call": {"method": "login"}, "responses": [ok({"token": "only"})]},
    {"name": "email_code_flow_send", "sid": None, "password": "",
     "call": {"method": "send_email_code"}, "responses": [ok(True)]},
    {"name": "email_code_flow_login", "sid": None, "password": "",
     "call": {"method": "login_with_code", "args": {"code": "123456"}},
     "responses": [ok(LOGIN_REPLY)]},
    {"name": "device_status_ok", "sid": OLD_SID, "password": "",
     "call": {"method": "device_status", "args": {"deviceId": "bf01fake"}},
     "responses": [ok({"dataPointInfo": {"dps": {"1": True, "20": 3, "5": "x"}}})]},
    {"name": "device_status_bad", "sid": OLD_SID, "password": "",
     "call": {"method": "device_status", "args": {"deviceId": "bf01fake"}},
     "responses": [ok({"dataPointInfo": {}})]},
    {"name": "device_status_no_session", "sid": None, "password": "",
     "call": {"method": "device_status", "args": {"deviceId": "bf01fake"}},
     "responses": []},
    {"name": "device_status_retry_login_rejected", "sid": OLD_SID, "password": PW,
     "call": {"method": "device_status", "args": {"deviceId": "bf01fake"}},
     "responses": [err("USER_SESSION_EXPIRED"), err("USER_NOT_FOUND")]},
    {"name": "device_status_server_error", "sid": OLD_SID, "password": "",
     "call": {"method": "device_status", "args": {"deviceId": "bf01fake"}},
     "responses": [{"success": False, "code": "SOME_CODE"}]},
    {"name": "device_status_unknown_error", "sid": OLD_SID, "password": "",
     "call": {"method": "device_status", "args": {"deviceId": "bf01fake"}},
     "responses": [{"success": False}]},
    {"name": "response_not_json", "sid": OLD_SID, "password": "",
     "call": {"method": "device_status", "args": {"deviceId": "bf01fake"}},
     "responses": [{"__raw__": "<html>"}]},
    {"name": "response_not_object", "sid": OLD_SID, "password": "",
     "call": {"method": "device_status", "args": {"deviceId": "bf01fake"}},
     "responses": [[1, 2]]},
    {"name": "publish_dps_ok", "sid": OLD_SID, "password": "",
     "call": {"method": "publish_dps", "args": {
         "deviceId": "bf01fake", "dps": {"1": True, "2": 150, "3": "Café"}}},
     "responses": [ok(True)]},
    {"name": "publish_dps_false", "sid": OLD_SID, "password": "",
     "call": {"method": "publish_dps", "args": {"deviceId": "bf01fake", "dps": {"1": False}}},
     "responses": [ok(False)]},
    {"name": "rename_non_ascii", "sid": OLD_SID, "password": "",
     "call": {"method": "rename_device", "args": {
         "deviceId": "bf01fake", "name": "客厅 \U0001F4A1 lamp"}},
     "responses": [ok(True)]},
    {"name": "rename_false", "sid": OLD_SID, "password": "",
     "call": {"method": "rename_device", "args": {"deviceId": "bf01fake", "name": "n"}},
     "responses": [ok(False)]},
    {"name": "device_online", "sid": OLD_SID, "password": "",
     "call": {"method": "device_online"},
     "responses": [ok([{"groupId": 1}]), ok([DEV_A, DEV_B, {"devId": "bf03fake"}])]},
    {"name": "room_map", "sid": OLD_SID, "password": "",
     "call": {"method": "room_map"},
     "responses": [ok([{"groupId": 5}, {"groupId": 6}]),
                   ok([{"id": 70, "name": "Kitchen"}, {"id": 71, "name": ""}, {"id": 72, "name": "Hall"}]),
                   ok({"deviceSortList": [{"bizType": 6, "bizId": "bf01fake"},
                                          {"bizType": 5, "bizId": "grp"}, "junk"]}),
                   err("SOME_ROOM_ERROR"),
                   err("SOME_LIST_ERROR")]},
    {"name": "product_specs", "sid": OLD_SID, "password": "",
     "call": {"method": "product_specs", "args": {"productIds": ["pid1", "", "pid2", "pid1", "pid3"]}},
     "responses": [ok([
         {"id": "pid1", "schemaInfo": {"schema": json.dumps(SAMPLE_SCHEMA)}},
         {"id": "pid2", "schemaInfo": {"schema": SAMPLE_SCHEMA[:2]}},
         {"id": "pid3", "schemaInfo": {"schema": "not json"}},
         "junk"])]},
    {"name": "product_specs_empty", "sid": OLD_SID, "password": "",
     "call": {"method": "product_specs", "args": {"productIds": []}}, "responses": []},
    {"name": "dp_last_change_value", "sid": OLD_SID, "password": "",
     "call": {"method": "dp_last_change", "args": {
         "deviceId": "bf01fake", "dpId": "1", "lookbackSeconds": 172800, "limit": 1}},
     "responses": [ok({"dps": [{"timeStamp": 1699999000, "value": "false"},
                               {"timeStamp": 1699999500, "value": "True"}, {"x": 1}]})]},
    {"name": "dp_last_change_empty", "sid": OLD_SID, "password": "",
     "call": {"method": "dp_last_change", "args": {
         "deviceId": "bf01fake", "dpId": "1", "lookbackSeconds": 172800, "limit": 1}},
     "responses": [ok({"dps": []})]},
    {"name": "timer_list_all", "sid": OLD_SID, "password": "",
     "call": {"method": "timer_list", "args": {"deviceId": "bf01fake"}},
     "responses": [ok(SAMPLE_BEANS)]},
    {"name": "timer_list_category", "sid": OLD_SID, "password": "",
     "call": {"method": "timer_list", "args": {"deviceId": "bf01fake", "category": "plain_cat"}},
     "responses": [ok(SAMPLE_BEANS)]},
    {"name": "timer_add_with_id", "sid": OLD_SID, "password": "",
     "call": {"method": "timer_add", "args": {"deviceId": "bf01fake", "body": TIMER_BODY}},
     "responses": [ok({"groupId": 4242})]},
    {"name": "timer_add_recover_id", "sid": OLD_SID, "password": "",
     "call": {"method": "timer_add", "args": {"deviceId": "bf01fake", "body": TIMER_BODY}},
     "responses": [ok({}), ok(TIMER_LIST)]},
    {"name": "timer_update", "sid": OLD_SID, "password": "",
     "call": {"method": "timer_update", "args": {
         "deviceId": "bf01fake", "groupId": "gnew", "category": "switch_1", "body": TIMER_BODY}},
     "responses": [ok({})]},
    {"name": "timer_remove", "sid": OLD_SID, "password": "",
     "call": {"method": "timer_remove", "args": {
         "deviceId": "bf01fake", "groupId": "gnew", "category": "switch_1"}},
     "responses": [ok(True)]},
    {"name": "timer_status_update", "sid": OLD_SID, "password": "",
     "call": {"method": "timer_status_update", "args": {
         "deviceId": "bf01fake", "groupId": "gnew", "category": "switch_1", "enabled": False}},
     "responses": [ok(True)]},
]


def _error_code(value):
    """appapi error dict -> its code (Payload)."""
    if isinstance(value, dict) and "Error" in value and "Payload" in value:
        return value["Payload"]
    return None


def _pair(result):
    value, code = result
    return {"result": value, "error": code}


def run_call(api, method, args):
    if method == "getdevices":
        value = api.getdevices()
        code = _error_code(value)
        return {"result": None if code else value, "error": code}
    if method in ("login", "send_email_code", "login_with_code"):
        value = (api.login() if method == "login" else
                 api.send_email_code() if method == "send_email_code"
                 else api.login_with_code(args["code"]))
        return {"result": None, "error": _error_code(value)}
    if method == "device_status":
        return _pair(api.device_status(args["deviceId"]))
    if method == "publish_dps":
        return _pair(api.publish_dps(args["deviceId"], args["dps"]))
    if method == "rename_device":
        return _pair(api.rename_device(args["deviceId"], args["name"]))
    if method == "device_online":
        return _pair(api.device_online())
    if method == "room_map":
        return _pair(api.room_map())
    if method == "product_specs":
        specs, code = api.product_specs(args["productIds"])
        if code is not None:
            return {"result": None, "error": code}
        return {"result": {pid: {"spec": pair[0], "codes": pair[1]}
                           for pid, pair in specs.items()}, "error": None}
    if method == "dp_last_change":
        value = api.dp_last_change(
            args["deviceId"], args["dpId"], args["lookbackSeconds"])
        code = _error_code(value)
        return {"result": None if code else value, "error": code}
    if method == "timer_list":
        return _pair(api.timer_list(args["deviceId"], args.get("category")))
    if method == "timer_add":
        return _pair(api.timer_add(args["deviceId"], args["body"]))
    if method == "timer_update":
        return _pair(api.timer_update(
            args["deviceId"], args["groupId"], args["category"], args["body"]))
    if method == "timer_remove":
        return _pair(api.timer_remove(
            args["deviceId"], args["category"], args["groupId"]))
    if method == "timer_status_update":
        return _pair(api.timer_status_update(
            args["deviceId"], args["groupId"], args["category"], args["enabled"]))
    raise SystemExit("unknown method " + method)


def scenario_vectors():
    vectors = []
    for scenario in SCENARIOS:
        api = make_api(scenario["responses"], password=scenario["password"])
        if scenario.get("sid"):
            api.restore_session(
                scenario["sid"], "at-old-fake", scenario.get("savedAt", int(FIXED_TIME)))
        outcome = run_call(api, scenario["call"]["method"], scenario["call"].get("args", {}))
        if api._session.responses:
            raise SystemExit("unused responses in " + scenario["name"])
        vector = {key: scenario[key] for key in scenario if key != "responses"}
        vector["responses"] = scenario["responses"]
        # Headers/timeout are pinned by the "requests" vectors; scenarios keep
        # only the url and body to stay small.
        sent = [{"url": item["url"], "body": item["body"]}
                for item in api._session.requests]
        vector["expected"] = {"requests": sent,
                              "result": outcome["result"], "error": outcome["error"],
                              "session": api.session_state()}
        vectors.append(vector)
    return vectors


def main():
    document = {
        "config": CONFIG,
        "email": "user@example.invalid",
        "country": "1",
        "fixedTime": int(FIXED_TIME),
        "mobileHash": hash_vectors(),
        "sign": sign_vectors(),
        "rsa": rsa_vectors(),
        "requests": request_vectors(),
        "normalise": normalise_vectors(),
        "scenarios": scenario_vectors(),
    }
    # One entry per line keeps the committed fixture diffable.
    lines = ["{"]
    keys = list(document)
    for index, key in enumerate(keys):
        value = document[key]
        tail = "," if index < len(keys) - 1 else ""
        if isinstance(value, list):
            lines.append(json.dumps(key) + ": [")
            for item_index, item in enumerate(value):
                comma = "," if item_index < len(value) - 1 else ""
                lines.append(json.dumps(item, separators=(",", ":")) + comma)
            lines.append("]" + tail)
        else:
            lines.append(json.dumps(key) + ": " + json.dumps(value, separators=(",", ":")) + tail)
    lines.append("}")
    sys.stdout.write("\n".join(lines) + "\n")


if __name__ == "__main__":
    main()
