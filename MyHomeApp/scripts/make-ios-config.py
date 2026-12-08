#!/usr/bin/env python3
"""Write the gitignored MyHomeApp/Config/TuyaCloud.plist for the iOS app.

The committed TuyaCloud.example.plist supplies the key set and any value you
do not override. No real client id or secret lives in the repo: pass them as
arguments or environment variables.

  MYHOME_TUYA_CLIENT_ID=... MYHOME_TUYA_SECRET=... \
      MyHomeApp/scripts/make-ios-config.py --region <region>

Every key may be given as --<key-with-dashes> or MYHOME_TUYA_<KEY_UPPER>.
clientId and secret are required; the rest fall back to the example file.
"""
import argparse
import os
import plistlib
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EXAMPLE = os.path.join(ROOT, "Config", "TuyaCloud.example.plist")
OUTPUT = os.path.join(ROOT, "Config", "TuyaCloud.plist")
REQUIRED = ("clientId", "secret")
NUMERIC = ("requestTimeoutSeconds", "sessionTTLSeconds", "statusConfirmDelaySeconds")
INTEGER = ("statusConfirmAttempts",)


def option_name(key):
    return "".join("-" + c.lower() if c.isupper() else c for c in key)


def env_name(key):
    return "MYHOME_TUYA_" + option_name(key).replace("-", "_").upper()


def main():
    with open(EXAMPLE, "rb") as handle:
        values = plistlib.load(handle)
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    for key in values:
        parser.add_argument("--" + option_name(key), dest=key, help="or env " + env_name(key))
    parser.add_argument("--output", default=OUTPUT)
    args = parser.parse_args()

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

    fd = os.open(args.output, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "wb") as handle:
        plistlib.dump(values, handle)
    os.chmod(args.output, 0o600)
    leftover = [k for k, v in values.items() if isinstance(v, str) and v.startswith("REPLACE_WITH")]
    print("wrote " + args.output)
    if leftover:
        print("still placeholders: " + ", ".join(leftover))


if __name__ == "__main__":
    main()
