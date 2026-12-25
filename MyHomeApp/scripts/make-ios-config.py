#!/usr/bin/env python3
"""Write the gitignored MyHomeApp/Config/TuyaCloud.plist for the iOS app.

The committed TuyaCloud.example.plist supplies the key set and any value you
do not override. No real client id or secret lives in the repo: pass them as
arguments or environment variables.

  MYHOME_TUYA_CLIENT_ID=... MYHOME_TUYA_SECRET=... \
      MyHomeApp/scripts/make-ios-config.py --region <region>

Every key may be given as --<key-with-dashes> or MYHOME_TUYA_<KEY_UPPER>.
clientId and secret are required; the rest fall back to the example file.
Briturn values (nested "briturn" dict) are --briturn-<key> / MYHOME_BRITURN_<KEY>.
"""
import argparse
import os
import plistlib
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EXAMPLE = os.path.join(ROOT, "Config", "TuyaCloud.example.plist")
OUTPUT = os.path.join(ROOT, "Config", "TuyaCloud.plist")
REQUIRED = ("clientId", "secret")
NUMERIC = ("requestTimeoutSeconds", "sessionTTLSeconds", "statusConfirmDelaySeconds", "statusPollSeconds", "launchReadRetrySeconds")
INTEGER = ("statusConfirmAttempts", "unconfirmedWriteRetries", "briturnIdSuffixLength", "deviceSyncEveryPolls")


def option_name(key):
    return "".join("-" + c.lower() if c.isupper() else c for c in key)


def env_name(key):
    return "MYHOME_TUYA_" + option_name(key).replace("-", "_").upper()


BRITURN_KEY = "briturn"
HOME_KEY = "home"
VOICE_KEY = "voice"
AGENT_KEY = "agent"
TUYA_BLE_KEY = "tuyaBLE"
# Dictionaries copied through from the example as-is. "reach" is required by the app (it is not optional),
# but like the others it has no command-line overrides.
OPTIONAL_SECTION_KEYS = ("nearbyBluetooth", "tuyaBLEActivation", "wifiConnect", "briturnAdd", "briturnGroups", "reach")


def briturn_env_name(key):
    return "MYHOME_BRITURN_" + option_name(key).replace("-", "_").upper()


def main():
    with open(EXAMPLE, "rb") as handle:
        values = plistlib.load(handle)
    # The nested Briturn dictionary is flattened to --briturn-<key> options
    # and MYHOME_BRITURN_<KEY> variables, then written back as a dict.
    briturn = values.pop(BRITURN_KEY, {})
    # Its own dictionaries (how states are read) are copied through as-is, without options.
    briturn_sections = {key: briturn.pop(key) for key in list(briturn) if isinstance(briturn[key], dict)}
    # The "home" layout dictionary is copied through from the example as-is.
    home = values.pop(HOME_KEY, {})
    # The "voice" (speech, history, model-settings) and "agent" dictionaries are
    # copied through as-is too; they have no command-line overrides.
    voice = values.pop(VOICE_KEY, {})
    agent = values.pop(AGENT_KEY, {})
    # The optional Bluetooth-first section is copied through as-is; leaving it out of the
    # example (so it is absent here) keeps the feature off.
    tuya_ble = values.pop(TUYA_BLE_KEY, None)
    # The optional nearby-screen pacing and Bluetooth device-adding dictionaries are copied through too.
    optional_sections = {key: values.pop(key) for key in OPTIONAL_SECTION_KEYS if key in values}
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    for key in values:
        parser.add_argument("--" + option_name(key), dest=key, help="or env " + env_name(key))
    for key in briturn:
        parser.add_argument("--" + BRITURN_KEY + "-" + option_name(key), dest=BRITURN_KEY + "." + key,
                            help="or env " + briturn_env_name(key))
    parser.add_argument("--output", default=OUTPUT)
    args = parser.parse_args()

    for key in briturn:
        given = getattr(args, BRITURN_KEY + "." + key) or os.environ.get(briturn_env_name(key))
        if given:
            briturn[key] = given

    for key in values:
        given = getattr(args, key) or os.environ.get(env_name(key))
        if given:
            if key in INTEGER:
                values[key] = int(given)
            else:
                values[key] = float(given) if key in NUMERIC else given
    missing = [k for k in REQUIRED if values[k].startswith("REPLACE_WITH")]
    if missing:
        sys.exit("missing required value(s): " + ", ".join(missing))

    values[BRITURN_KEY] = {**briturn, **briturn_sections}
    values[HOME_KEY] = home
    values[VOICE_KEY] = voice
    values[AGENT_KEY] = agent
    if tuya_ble is not None:
        values[TUYA_BLE_KEY] = tuya_ble
    values.update(optional_sections)
    fd = os.open(args.output, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "wb") as handle:
        plistlib.dump(values, handle)
    os.chmod(args.output, 0o600)
    leftover = [k for k, v in values.items() if isinstance(v, str) and v.startswith("REPLACE_WITH")]
    leftover += [BRITURN_KEY + "." + k for k, v in briturn.items() if v.startswith("REPLACE_WITH")]
    print("wrote " + args.output)
    if leftover:
        print("still placeholders: " + ", ".join(leftover))


if __name__ == "__main__":
    main()
