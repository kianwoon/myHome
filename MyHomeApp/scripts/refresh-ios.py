#!/usr/bin/python3
"""Keep MyHomeMobile signed on the user's iPhone and iPad.

A free Apple ID team signs with 7-day provisioning profiles. When the profile on a
device lapses, iOS says "MyHome is no longer available". This script, run by a
per-user LaunchAgent, re-signs and reinstalls the app on every paired device that
has it, before the profile on that device runs out.

Xcode reuses a cached profile while it is still valid, so a plain rebuild does not
extend anything (checked 2026-12-16). Each re-sign therefore moves this app's cached
profiles aside first; the build then fetches a fresh 7-day profile.

    refresh-ios.py              one pass: re-sign the devices that are due
    refresh-ios.py --force      re-sign every reachable device that has the app, now
    refresh-ios.py --status     show the recorded profile expiry per device
    refresh-ios.py --install    write and load the LaunchAgent (main checkout only)
    refresh-ios.py --uninstall  unload and delete the LaunchAgent

Settings: MyHomeApp/Config/ios-refresh.env (copy ios-refresh.example.env).
The app is installed but never launched; installing closes it if it is open.
When a device gets close to expiry without being re-signed, the script writes
ATTENTION.txt in its state folder and opens it.
"""
import datetime
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile

SCRIPT = os.path.realpath(__file__)
APP_DIR = os.path.dirname(os.path.dirname(SCRIPT))
REPO_ROOT = os.path.dirname(APP_DIR)
PROJECT = os.path.join(APP_DIR, "MyHome.xcodeproj")
KEYS = (
    "MYHOME_IOS_TEAM", "MYHOME_IOS_SCHEME", "MYHOME_IOS_CONFIGURATION", "MYHOME_IOS_SIGN_IDENTITY",
    "MYHOME_REFRESH_BRANCH", "MYHOME_REFRESH_LEAD_HOURS", "MYHOME_REFRESH_ALERT_HOURS",
    "MYHOME_REFRESH_RUN_HOURS", "MYHOME_REFRESH_LABEL", "MYHOME_REFRESH_STATE_DIR",
    "MYHOME_PROFILES_DIR", "MYHOME_LAUNCH_AGENTS_DIR", "MYHOME_REFRESH_LOCK_STALE_HOURS",
    "MYHOME_REFRESH_LOG_MAX_BYTES",
)


def log(msg):
    print(datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S"), msg, flush=True)


def die(msg):
    log("error: " + msg)
    sys.exit(1)


def load_config():
    path = os.environ.get("MYHOME_REFRESH_CONF") or os.path.join(APP_DIR, "Config", "ios-refresh.env")
    if not os.path.isfile(path):
        die(f"missing {path} (copy ios-refresh.example.env next to it)")
    cfg = {}
    with open(path) as fh:
        for line in fh:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            cfg[key.strip()] = os.path.expandvars(value.strip().strip('"').strip("'"))
    for key in KEYS:
        if os.environ.get(key):
            cfg[key] = os.environ[key]
        if not cfg.get(key):
            die(f"{key} is not set in {path}")
    return cfg


C = load_config()
STATE = C["MYHOME_REFRESH_STATE_DIR"]
TMP = os.path.join(STATE, "tmp")
BACKUP = os.path.join(STATE, "profile-backup")
LOGF = os.path.join(STATE, "refresh.log")
PLIST = os.path.join(C["MYHOME_LAUNCH_AGENTS_DIR"], C["MYHOME_REFRESH_LABEL"] + ".plist")
TEAM = C["MYHOME_IOS_TEAM"]
os.makedirs(TMP, exist_ok=True)


def run(cmd, out=None):
    """Run a command; return (exit code, stdout text). Output goes to `out` when given."""
    if out:
        with open(out, "w") as fh:
            return subprocess.run(cmd, stdout=fh, stderr=subprocess.STDOUT).returncode, ""
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    return p.returncode, p.stdout


def now():
    return datetime.datetime.now(datetime.timezone.utc)


def alert(msg):
    """Put a problem in front of the user: a text file opened with their default app."""
    log("ALERT: " + msg)
    path = os.path.join(STATE, "ATTENTION.txt")
    with open(path, "w") as fh:
        fh.write(f"{datetime.datetime.now():%Y-%m-%d %H:%M}\n{msg}\n\nLog: {LOGF}\n")
    run(["/usr/bin/open", path])


# ---------------------------------------------------------------- profiles

def read_profile(path):
    code, _ = run(["/usr/bin/security", "cms", "-D", "-i", path, "-o", os.path.join(TMP, "profile.plist")])
    if code != 0:
        return None
    with open(os.path.join(TMP, "profile.plist"), "rb") as fh:
        return plistlib.load(fh)


def expiry_path(udid):
    return os.path.join(STATE, udid + ".expiry")


def recorded_expiry(udid):
    try:
        with open(expiry_path(udid)) as fh:
            return datetime.datetime.fromisoformat(fh.read().strip())
    except (OSError, ValueError):
        return None


def set_aside_profiles(bundle_id):
    """Move this app's cached profiles aside so the next build fetches a fresh one."""
    shutil.rmtree(BACKUP, ignore_errors=True)
    os.makedirs(BACKUP)
    pdir = C["MYHOME_PROFILES_DIR"]
    for name in os.listdir(pdir) if os.path.isdir(pdir) else []:
        path = os.path.join(pdir, name)
        prof = read_profile(path) if name.endswith(".mobileprovision") else None
        if prof and prof.get("Entitlements", {}).get("application-identifier") == f"{TEAM}.{bundle_id}":
            shutil.move(path, os.path.join(BACKUP, name))


def restore_profiles():
    pdir = C["MYHOME_PROFILES_DIR"]
    for name in os.listdir(BACKUP):
        if not os.path.exists(os.path.join(pdir, name)):
            shutil.move(os.path.join(BACKUP, name), os.path.join(pdir, name))


# ---------------------------------------------------------------- devices

def paired_devices():
    """Paired physical iOS devices with Developer Mode on."""
    out = os.path.join(TMP, "devices.json")
    if run(["/usr/bin/xcrun", "devicectl", "list", "devices", "--json-output", out])[0] != 0:
        return []
    with open(out) as fh:
        devices = json.load(fh).get("result", {}).get("devices", [])
    found = []
    for d in devices:
        hp, cp, dp = d.get("hardwareProperties", {}), d.get("connectionProperties", {}), d.get("deviceProperties", {})
        if (hp.get("reality") == "physical" and hp.get("platform") == "iOS"
                and cp.get("pairingState") == "paired" and dp.get("developerModeStatus") == "enabled"):
            found.append(hp.get("udid"))
    return found


def has_app(udid, bundle_id):
    """True / False when the device answered, None when it could not be reached."""
    out = os.path.join(TMP, f"apps-{udid}.json")
    cmd = ["/usr/bin/xcrun", "devicectl", "device", "info", "apps", "--device", udid,
           "--bundle-id", bundle_id, "--json-output", out]
    if run(cmd)[0] != 0:
        return None
    with open(out) as fh:
        return bool(json.load(fh).get("result", {}).get("apps"))


# ---------------------------------------------------------------- build

def xcodebuild(destination, *extra, out=None):
    cmd = ["/usr/bin/xcodebuild", "-project", PROJECT, "-scheme", C["MYHOME_IOS_SCHEME"],
           "-configuration", C["MYHOME_IOS_CONFIGURATION"], "-destination", destination, *extra]
    return run(cmd, out=out)


def build_setting(destination, name):
    _, text = xcodebuild(destination, "-showBuildSettings")
    for line in text.splitlines():
        key, _, value = line.strip().partition(" = ")
        if key == name:
            return value
    return ""


def build_for(udid):
    log(f"building {C['MYHOME_IOS_SCHEME']} for {udid}")
    code, _ = xcodebuild(
        "id=" + udid, "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration",
        "CODE_SIGN_STYLE=Automatic", "DEVELOPMENT_TEAM=" + TEAM,
        "CODE_SIGN_IDENTITY=" + C["MYHOME_IOS_SIGN_IDENTITY"], "build",
        out=os.path.join(STATE, "build.log"))
    return code == 0


def build_errors():
    with open(os.path.join(STATE, "build.log"), errors="replace") as fh:
        return " | ".join([line.strip() for line in fh if "error:" in line][:3])


def git(*args):
    return run(["/usr/bin/git", "-C", REPO_ROOT, *args])


def resign(due, bundle_id):
    branch = git("rev-parse", "--abbrev-ref", "HEAD")[1].strip()
    if branch != C["MYHOME_REFRESH_BRANCH"]:
        return log(f"skipped: checkout is on '{branch}', not {C['MYHOME_REFRESH_BRANCH']}")
    if git("status", "--porcelain", "--untracked-files=no")[1].strip():
        return log(f"skipped: {REPO_ROOT} has uncommitted changes")
    if run(["/usr/bin/pgrep", "-x", "xcodebuild"])[0] == 0:
        return log("another xcodebuild is running; will retry next run")

    log(f"re-signing {' '.join(due)} from {branch} @ {git('rev-parse', '--short', 'HEAD')[1].strip()}")
    set_aside_profiles(bundle_id)
    if not build_for(due[0]):
        restore_profiles()
        return log("build failed; nothing installed: " + build_errors())
    app = build_setting("id=" + due[0], "CODESIGNING_FOLDER_PATH")
    prof_path = os.path.join(app, "embedded.mobileprovision")
    prof = read_profile(prof_path) if os.path.isfile(prof_path) else None
    if not prof:
        return log(f"build produced no signed app at '{app}'; nothing installed")

    # A device missing from the profile gets its own build, which registers it.
    for udid in due:
        if udid not in prof.get("ProvisionedDevices", []):
            if build_for(udid):
                prof = read_profile(prof_path) or prof
            else:
                log(f"build for {udid} failed: " + build_errors())

    expires = prof["ExpirationDate"].replace(tzinfo=datetime.timezone.utc)
    log(f"profile {prof.get('UUID')} expires {expires.isoformat()}")
    for udid in due:
        if udid not in prof.get("ProvisionedDevices", []):
            log(f"{udid} not in the profile; skipped")
            continue
        out = os.path.join(TMP, f"install-{udid}.log")
        if run(["/usr/bin/xcrun", "devicectl", "device", "install", "app", "--device", udid, app], out=out)[0] == 0:
            with open(expiry_path(udid), "w") as fh:
                fh.write(expires.isoformat())
            log(f"{udid} re-signed; profile expires {expires.isoformat()}")
        else:
            with open(out, errors="replace") as fh:
                log(f"{udid} install failed: " + " ".join(fh.read().split()[-40:]))


def refresh(force):
    bundle_id = build_setting("generic/platform=iOS", "PRODUCT_BUNDLE_IDENTIFIER")
    if not bundle_id:
        die(f"cannot read the bundle id of {C['MYHOME_IOS_SCHEME']} from {PROJECT}")
    lead = datetime.timedelta(hours=int(C["MYHOME_REFRESH_LEAD_HOURS"]))
    due, managed = [], []
    for udid in paired_devices():
        expires = recorded_expiry(udid)
        if expires:
            managed.append(udid)
        present = has_app(udid, bundle_id)
        if present is None:
            log(f"{udid} not reachable; will retry next run")
        elif not present:
            log(f"{udid} does not have {bundle_id}; skipped")
        elif force or not expires or expires - now() < lead:
            due.append(udid)
        else:
            log(f"{udid} ok: {int((expires - now()).total_seconds() // 3600)}h left")
    if due:
        resign(due, bundle_id)

    # Any device we manage that is close to lapsing and was not renewed: tell the user.
    alert_window = datetime.timedelta(hours=int(C["MYHOME_REFRESH_ALERT_HOURS"]))
    late = []
    for udid in managed:
        expires = recorded_expiry(udid)
        if expires and expires - now() < alert_window:
            late.append(f"{udid}: {int((expires - now()).total_seconds() // 3600)}h left")
    if late:
        alert("MyHome could not be re-signed automatically on: " + "; ".join(late))


# ---------------------------------------------------------------- LaunchAgent

def install_agent():
    if git("rev-parse", "--git-dir")[1] != git("rev-parse", "--git-common-dir")[1]:
        die("--install must run from the main checkout, not a worktree (worktrees get deleted)")
    agent = {
        "Label": C["MYHOME_REFRESH_LABEL"],
        "ProgramArguments": [SCRIPT],
        "RunAtLoad": True,
        "StartCalendarInterval": [{"Hour": int(h), "Minute": 0} for h in C["MYHOME_REFRESH_RUN_HOURS"].split()],
        "StandardOutPath": LOGF,
        "StandardErrorPath": LOGF,
    }
    os.makedirs(os.path.dirname(PLIST), exist_ok=True)
    with tempfile.NamedTemporaryFile("wb", dir=os.path.dirname(PLIST), delete=False) as fh:
        plistlib.dump(agent, fh)
    os.replace(fh.name, PLIST)
    domain = f"gui/{os.getuid()}"
    run(["/bin/launchctl", "bootout", f"{domain}/{C['MYHOME_REFRESH_LABEL']}"])
    if run(["/bin/launchctl", "bootstrap", domain, PLIST])[0] != 0:
        die("launchctl bootstrap failed")
    log(f"installed {PLIST} (runs at load and at hours {C['MYHOME_REFRESH_RUN_HOURS']}); log: {LOGF}")


def uninstall_agent():
    run(["/bin/launchctl", "bootout", f"gui/{os.getuid()}/{C['MYHOME_REFRESH_LABEL']}"])
    if os.path.exists(PLIST):
        os.remove(PLIST)
    log(f"removed {PLIST} (state kept in {STATE})")


def show_status():
    files = sorted(f for f in os.listdir(STATE) if f.endswith(".expiry"))
    if not files:
        log("no device re-signed yet")
    for name in files:
        udid = name[:-len(".expiry")]
        expires = recorded_expiry(udid)
        if expires:
            log(f"{udid} profile expires {expires.isoformat()} ({int((expires - now()).total_seconds() // 3600)}h left)")


def main():
    arg = sys.argv[1] if len(sys.argv) > 1 else ""
    # Keep the log from growing without bound.
    max_bytes = int(C["MYHOME_REFRESH_LOG_MAX_BYTES"])
    if os.path.isfile(LOGF) and os.path.getsize(LOGF) > max_bytes:
        with open(LOGF, "rb") as fh:
            fh.seek(-(max_bytes // 2), os.SEEK_END)
            tail = fh.read()
        with open(LOGF, "wb") as fh:
            fh.write(tail[tail.find(b"\n") + 1:])
    if arg == "--install":
        return install_agent()
    if arg == "--uninstall":
        return uninstall_agent()
    if arg == "--status":
        return show_status()
    if arg not in ("", "--force"):
        die(f"unknown option {arg} (use --force, --status, --install, --uninstall)")
    lock = os.path.join(STATE, "lock")
    try:
        os.mkdir(lock)
    except FileExistsError:
        # A lock left by a run that died long ago is stale.
        if now().timestamp() - os.path.getmtime(lock) < float(C["MYHOME_REFRESH_LOCK_STALE_HOURS"]) * 3600:
            return log("another refresh is running; exiting")
        os.utime(lock)
    try:
        refresh(arg == "--force")
    finally:
        os.rmdir(lock)


if __name__ == "__main__":
    main()
