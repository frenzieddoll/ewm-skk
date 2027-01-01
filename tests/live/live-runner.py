#!/usr/bin/env python3
"""Type scenarios into real apps under EWM and check what they got.

Started by live-setup.el inside the test session (run-live.sh), with
LIVE_RUN_DIR and LIVE_SERVER in the environment.  Keys go in through
ydotool (uinput), so they take a real keyboard's path: compositor, key
emulations, ewm-mode-map, text-input-v3 or Xwayland and XIM.

Every scenario runs first in an Emacs buffer (target ref), whose result
is the expectation unless the scenario gives one, then in each app at
each speed.  A run passes when the app ends with the expected text, no
preedit, no open conversion or minibuffer, its key emulations restored,
and no error in *Messages*.

Results: results.jsonl and summary.md in the run directory.  Touch STOP
there to end early.  While another VT is active the runner waits, so
keys never land in another session.
"""

import json
import os
import re
import signal
import subprocess
import sys
import time
import traceback
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from scenarios import SCENARIOS, SPEEDS, TARGETS  # noqa: E402

HERE = Path(__file__).resolve().parent
RUN = Path(os.environ["LIVE_RUN_DIR"])
SERVER = os.environ.get("LIVE_SERVER", "ewm-live")
VT = os.environ.get("LIVE_VT")  # e.g. "2"
ONLY = os.environ.get("LIVE_ONLY")  # regexp on scenario ids
ONLY_TARGETS = os.environ.get("LIVE_TARGETS")  # comma separated
ONLY_SPEEDS = os.environ.get("LIVE_SPEEDS")
REPEAT = int(os.environ.get("LIVE_REPEAT", "1"))

TIMEOUT = 10.0      # for the expected text to show
STABLE = 0.6        # a result must hold this long
MB_TIMEOUT = 8.0

# Linux input keycodes, US layout.
KEYCODES = {
    **{c: k for c, k in zip("qwertyuiop", range(16, 26))},
    **{c: k for c, k in zip("asdfghjkl", range(30, 39))},
    **{c: k for c, k in zip("zxcvbnm", range(44, 51))},
    **{str(d): 2 + (d - 1) % 10 for d in range(1, 10)}, "0": 11,
    "-": 12, "=": 13, "[": 26, "]": 27, ";": 39, "'": 40, "`": 41,
    "\\": 43, ",": 51, ".": 52, "/": 53,
    "SPC": 57, "RET": 28, "BS": 14, "TAB": 15, "ESC": 1, "F9": 67,
    "<left>": 105, "<right>": 106, "<up>": 103, "<down>": 108,
}
CTRL, SHIFT, ALT = 29, 42, 56

LOG = open(RUN / "runner.log", "a", encoding="utf-8", buffering=1)


def say(*parts):
    line = time.strftime("%H:%M:%S ") + " ".join(str(p) for p in parts)
    print(line, flush=True)
    LOG.write(line + "\n")


# --- Emacs ------------------------------------------------------------------

def elisp_string(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


class RpcError(RuntimeError):
    pass


def rpc(name, /, **args):
    reply = RUN / "rpc-reply.json"
    reply.unlink(missing_ok=True)
    expr = f"(live-rpc {elisp_string(name)} {elisp_string(json.dumps(args))})"
    done = subprocess.run(["emacsclient", "-s", SERVER, "-e", expr],
                          capture_output=True, text=True, timeout=20)
    if done.returncode != 0:
        raise RpcError(f"rpc {name}: emacsclient exited {done.returncode}: "
                       + done.stderr.strip())
    value = json.loads(reply.read_text(encoding="utf-8"))
    if isinstance(value, dict) and "error" in value:
        raise RpcError(f"rpc {name}: {value['error']}")
    return value


def progress(text):
    try:
        rpc("progress", text=text)
    except Exception:  # noqa: BLE001
        pass


# --- Safety -----------------------------------------------------------------

def active_vt():
    try:
        return Path("/sys/class/tty/tty0/active").read_text().strip()
    except OSError:
        return None


def guard():
    """Stop on STOP; wait while the test session's VT is not shown."""
    if (RUN / "STOP").exists():
        raise SystemExit("STOP file")
    if not VT:
        return
    waited = False
    while active_vt() != f"tty{VT}":
        if not waited:
            say(f"paused: tty{VT} is not the active VT")
            waited = True
        time.sleep(1)
        if (RUN / "STOP").exists():
            raise SystemExit("STOP file")
    if waited:
        say("resumed")
        time.sleep(2)


# --- Keys -------------------------------------------------------------------

def key_events(token):
    """ydotool events for one key token."""
    mods = []
    while re.match(r"^[CMS]-.", token):
        mods.append({"C": CTRL, "M": ALT, "S": SHIFT}[token[0]])
        token = token[2:]
    if token in KEYCODES:
        code = KEYCODES[token]
    elif len(token) == 1 and token.isalpha() and token.isupper():
        mods.append(SHIFT)
        code = KEYCODES[token.lower()]
    else:
        raise ValueError(f"unknown key {token!r}")
    return ([f"{m}:1" for m in mods] + [f"{code}:1", f"{code}:0"]
            + [f"{m}:0" for m in reversed(mods)])


def tokens(keys):
    """Split KEYS into key tokens and waits."""
    for word in keys.split():
        if word.startswith("~") or word in KEYCODES or re.match(r"^[CMS]-", word):
            yield word
        elif word.isalpha():
            yield from word
        else:
            yield word


def type_keys(keys, delay, target):
    batch = []

    def flush():
        if batch:
            subprocess.run(["ydotool", "key", "-d", str(delay), *batch],
                           check=True, capture_output=True, timeout=60)
            batch.clear()

    for tok in tokens(keys):
        if tok == "~mb":
            flush()
            wait_for(lambda: rpc("state", **target)["minibuffer_depth"] > 0,
                     MB_TIMEOUT, "a minibuffer")
        elif tok == "~mb0":
            flush()
            wait_for(lambda: rpc("state", **target)["minibuffer_depth"] == 0,
                     MB_TIMEOUT, "the minibuffer to close")
        elif tok.startswith("~"):
            flush()
            time.sleep(float(tok[1:]))
        else:
            batch.extend(key_events(tok))
    flush()


class Timeout(Exception):
    pass


def wait_for(pred, timeout, what):
    end = time.time() + timeout
    while time.time() < end:
        if pred():
            return
        time.sleep(0.1)
    raise Timeout(f"timed out waiting for {what}")


# --- Apps -------------------------------------------------------------------

class App:
    proc = None

    def __init__(self, target):
        self.t = target

    def find(self):
        return rpc("find", **self.t)["found"]


class Gtk(App):
    def __init__(self, target, backend):
        super().__init__(target)
        self.name = "imtest-" + backend
        self.log = RUN / f"{self.name}.jsonl"
        self.backend = backend

    def start(self):
        env = dict(os.environ, GDK_BACKEND=self.backend)
        env.pop("GTK_IM_MODULE", None)
        if self.backend == "x11":
            env["GTK_IM_MODULE"] = "xim"
        cmd = [sys.executable, str(HERE / "imtest.py"), "--id", self.name,
               "--log", str(self.log)]
        if os.environ.get("LIVE_STRACE") and self.backend == "x11":
            # What the app reads and writes on its X connection, timed.
            cmd = ["strace", "-f", "-tt", "-xx", "-s", "65536",
                   "-e", "trace=recvmsg,recvfrom,read,readv,sendmsg,writev,write,poll,ppoll",
                   "-o", str(RUN / f"{self.name}.strace")] + cmd
        self.proc = subprocess.Popen(cmd, env=env,
            stdout=open(RUN / f"{self.name}.out", "w"), stderr=subprocess.STDOUT)

    def entries(self):
        try:
            lines = self.log.read_text(encoding="utf-8").splitlines()
        except FileNotFoundError:
            return []
        out = []
        for line in lines:
            try:
                out.append(json.loads(line))
            except json.JSONDecodeError:
                pass
        return out

    def reset(self):
        # The app itself, not strace around it.
        ready = [e for e in self.entries() if e.get("kind") == "ready"]
        if ready:
            os.kill(ready[-1]["pid"], signal.SIGUSR1)
        else:
            self.proc.send_signal(signal.SIGUSR1)
        wait_for(lambda: self.read()[0] == "", 5, "the field to empty")

    def read(self):
        """(text, preedit) since the last reset."""
        text, preedit = "", ""
        for e in self.entries():
            if e["kind"] == "reset":
                text, preedit = "", ""
            elif e["kind"] == "text":
                text = e["value"]
            elif e["kind"] == "preedit":
                preedit = e["value"]
        return text, preedit


class Xterm(App):
    def __init__(self, target):
        super().__init__(target)
        self.out = RUN / "xterm.bytes"

    def start(self):
        self.out.write_bytes(b"")
        self.proc = subprocess.Popen(
            ["xterm", "-T", "imtest-xterm", "-name", "imtest-xterm",
             "-fa", "Monospace", "-fs", "18", "-geometry", "60x12",
             "-xrm", "XTerm*allowTitleOps: false",
             "-e", "sh", "-c", 'stty raw; exec cat >> "$1"', "sh",
             str(self.out)],
            stdout=open(RUN / "xterm.out", "w"), stderr=subprocess.STDOUT)

    def reset(self):
        self.out.write_bytes(b"")

    @staticmethod
    def normalize(data):
        """The text a terminal line would show after DATA."""
        s = data.decode("utf-8", errors="replace")
        out = []
        i = 0
        while i < len(s):
            c = s[i]
            if c == "\x1b":
                m = re.match(r"\x1b(\[[0-9;?]*[ -/]*[@-~]|O.|.)?", s[i:])
                i += len(m.group(0))
                continue
            if c in "\x7f\x08":
                if out:
                    out.pop()
            elif c == "\r":
                out.append("\n")
            elif c == "\n" or ord(c) >= 0x20:
                out.append(c)
            i += 1
        return "".join(out)

    def read(self):
        return self.normalize(self.out.read_bytes()), None


class Brave(App):
    def start(self):
        profile = RUN / "brave-profile"
        profile.mkdir(exist_ok=True)
        self.proc = subprocess.Popen(
            ["brave", f"--user-data-dir={profile}", "--no-first-run",
             "--no-default-browser-check", "--disable-sync",
             "--ozone-platform=wayland", "--enable-wayland-ime",
             "--wayland-text-input-version=3",
             f"--app=file://{HERE / 'imtest.html'}"],
            stdout=open(RUN / "brave.out", "w"), stderr=subprocess.STDOUT)

    def page(self):
        title = rpc("title", **self.t)["title"] or ""
        _, _, rest = title.partition(" ")
        try:
            return json.loads(rest)
        except json.JSONDecodeError:
            return {}

    def reset(self):
        type_keys("F9", 20, self.t)
        wait_for(lambda: self.read()[0] == "", 5, "the field to empty")

    def read(self):
        p = self.page()
        return p.get("v", ""), p.get("c") or ""


class Ref(App):
    def start(self):
        pass

    def find(self):
        return True

    def reset(self):
        pass  # prepare empties it

    def read(self):
        return rpc("state", **self.t).get("text", ""), None


def make_app(target):
    kind = target["kind"]
    if kind == "ref":
        return Ref(target)
    if kind == "gtk":
        return Gtk(target, "x11" if "x11" in target["name"] else "wayland")
    if kind == "xterm":
        return Xterm(target)
    if kind == "brave":
        return Brave(target)
    raise ValueError(kind)


# --- Runs -------------------------------------------------------------------

ERROR_RE = re.compile(r"error|Error|ewm-skk:|ewm-xim:|wrong-type|void-")


def end_composition(target):
    """Wait for a failed run's composition to read its abort; force it after
    a while, so one stuck composition does not fail every run after it."""
    try:
        wait_for(lambda: rpc("state", **target)["composing"] is None, 3,
                 "the composition to end")
    except Timeout:
        say("cleanup: the composition ignored its abort; forcing it to end")
        rpc("force-end", **target)
        wait_for(lambda: rpc("state", **target)["composing"] is None, 5,
                 "the forced composition to end")


def wait_ready(app, target, im):
    """The target is focused and its field can take keys."""
    def ok():
        s = rpc("state", **target)
        if not s["selected"] or s.get("input_method") != im:
            return False
        if target["kind"] == "ref":
            return True
        if s["focused_id"] != s["surface"]:
            return False
        # A Wayland field says so over text-input-v3; XIM ones do not.
        return s["client_active"] or not target.get("wayland")
    wait_for(ok, 10, "the target to take the focus")
    time.sleep(0.3)


def settle(app, target, expect):
    """Wait for the field to show EXPECT (or to stop changing)."""
    end = time.time() + TIMEOUT
    last, since = None, time.time()
    while time.time() < end:
        text, preedit = app.read()
        state = rpc("state", **target)
        quiet = (state["minibuffer_depth"] == 0 and state["composing"] is None
                 and state.get("henkan") is None)
        now = (text, preedit, quiet)
        if now != last:
            last, since = now, time.time()
        elif time.time() - since >= STABLE:
            if expect is None or (text == expect and not preedit and quiet):
                return
        time.sleep(0.1)


def judge(sc, target, app, expect):
    text, preedit = app.read()
    got = rpc("collect", **target)
    state = got["state"]
    problems = []
    if expect is not None and text != expect:
        problems.append(f"text {text!r}, expected {expect!r}")
    if preedit:
        problems.append(f"preedit left: {preedit!r}")
    if state["minibuffer_depth"]:
        problems.append(f"minibuffer open (depth {state['minibuffer_depth']})")
    if state["composing"] is not None:
        problems.append(f"still composing for {state['composing']}")
    if state.get("henkan") is not None:
        problems.append(f"DDSKK still in henkan mode {state['henkan']}")
    if state["lifted"]:
        problems.append("ewm-skk left the intercepts lifted")
    if not state.get("emulations_ok", True):
        problems.append("the surface's key emulations were not restored")
    if target["kind"] != "ref" and state.get("text"):
        problems.append(f"text left in the surface buffer: {state['text']!r}")
    if sc.get("echo"):
        shown = [t for k, t in map(eval_event, got["events"]) if k == "candidates"]
        if not any(t.startswith(sc["echo"]) for t in shown):
            problems.append(f"echo area never showed {sc['echo']!r}: {shown[:2]!r}")
    errors = [m for m in got["messages"] if ERROR_RE.search(m)]
    if errors:
        problems.append("messages: " + " | ".join(errors[:5]))
    commits = "".join(eval_event(e)[1] for e in got["events"]
                      if eval_event(e)[0] == "commit")
    return text, preedit, problems, got, commits


def eval_event(e):
    """(kind, text) of a trace event printed as a Lisp list."""
    m = re.match(r'^\(([^\s)]+)(?: "((?:[^"\\]|\\.)*)")?', e)
    if not m:
        return "", ""
    text = re.sub(r"\\(.)", r"\1", m.group(2) or "", flags=re.S)
    return m.group(1), text


def resets_skk(sc):
    """DDSKK learns the candidates picked: start each run from an empty
    private dictionary, but where a scenario builds on the one before."""
    if "reset_skk" in sc:
        return bool(sc["reset_skk"])
    return sc["im"] == "japanese-skk" and not sc.get("chain")


def run_one(sc, target, app, speed, expect, rep):
    label = f"{sc['id']} {target['name']} {speed['name']}#{rep}"
    guard()
    rpc("prepare", **target, im=sc["im"],
                reset_skk=resets_skk(sc),
                reset_kkc=bool(sc.get("reset_kkc")))
    end_composition(target)
    wait_ready(app, target, sc["im"])
    app.reset()
    rpc("mark", label=label)
    t0 = time.time()
    error = None
    try:
        type_keys(sc["keys"], speed["delay"], target)
        settle(app, target, expect)
    except Timeout as e:
        error = str(e)
    text, preedit, problems, got, commits = judge(sc, target, app, expect)
    if error:
        problems.insert(0, error)
    xfail = (sc.get("xfail") or {})
    reason = xfail.get(target["name"]) or xfail.get("*")
    if target["kind"] == "ref":
        reason = None
    status = "PASS" if not problems else "FAIL"
    if reason:
        status = "XPASS" if status == "PASS" else "XFAIL"
    rec = dict(scenario=sc["id"], target=target["name"], speed=speed["name"],
               rep=rep, im=sc["im"], keys=sc["keys"], status=status,
               expect=expect, text=text, preedit=preedit, commits=commits,
               problems=problems, xfail=reason, seconds=round(time.time() - t0, 2),
               state=got["state"], events=got["events"] if status != "PASS" else [],
               messages=got["messages"] if status != "PASS" else [])
    say(f"{status:5} {label}" + (f"  -- {'; '.join(problems)}" if problems else ""))
    return rec


def ready():
    try:
        return rpc("ready")["ready"]
    except (RpcError, OSError, ValueError) as e:
        say(f"not ready: {e}")  # the server may not be up yet
        time.sleep(0.9)
        return False


def main():
    say(f"run directory {RUN}")
    targets = [t for t in TARGETS
               if not ONLY_TARGETS or t["name"] in ONLY_TARGETS.split(",")
               or t["name"] == "ref"]
    speeds = [s for s in SPEEDS
              if not ONLY_SPEEDS or s["name"] in ONLY_SPEEDS.split(",")]
    scenarios = [s for s in SCENARIOS if not ONLY or re.search(ONLY, s["id"])]
    apps = {t["name"]: make_app(t) for t in targets}

    wait_for(ready, 60, "EWM, Xwayland and ewm-xim")
    for t in targets:
        app = apps[t["name"]]
        app.start()
        try:
            wait_for(app.find, 30, f"the {t['name']} window")
        except Timeout:
            say(f"no window for {t['name']}: dropped")
            targets = [x for x in targets if x is not t]
    time.sleep(2)

    results = []
    out = open(RUN / "results.jsonl", "a", encoding="utf-8", buffering=1)
    refs = {}
    total = len(scenarios) * (1 + (len(targets) - 1) * len(speeds) * REPEAT)
    n = 0

    def record(rec):
        results.append(rec)
        out.write(json.dumps(rec, ensure_ascii=False) + "\n")

    try:
        # The expectations first, at the normal speed.
        ref_t = next(t for t in targets if t["name"] == "ref")
        for sc in scenarios:
            n += 1
            progress(f"live test {n}/{total}: {sc['id']} in ref")
            try:
                rec = run_one(sc, ref_t, apps["ref"], SPEEDS[0], sc.get("expect"), 0)
            except (Timeout, RuntimeError, subprocess.SubprocessError) as e:
                say(f"ERROR {sc['id']} ref: {e}")
                rec = dict(scenario=sc["id"], target="ref", speed=SPEEDS[0]["name"],
                           rep=0, im=sc["im"], keys=sc["keys"], status="ERROR",
                           text=None, problems=[str(e)])
            # Without an expectation of its own a scenario expects what
            # Emacs did, if Emacs ended quiet.
            if sc.get("expect") is None and rec["status"] == "PASS":
                rec["status"] = "REF"
                refs[sc["id"]] = rec["text"]
            record(rec)
        for rep in range(1, REPEAT + 1):
            for speed in speeds:
                for t in targets:
                    if t["kind"] == "ref":
                        continue
                    for sc in scenarios:
                        n += 1
                        if t["name"] in (sc.get("skip") or {}):
                            continue
                        expect = sc.get("expect", refs.get(sc["id"]))
                        if expect is None:
                            say(f"SKIP  {sc['id']} {t['name']}: no expectation")
                            continue
                        progress(f"live test {n}/{total}: {sc['id']} in "
                                 f"{t['name']} ({speed['name']})")
                        try:
                            record(run_one(sc, t, apps[t["name"]], speed, expect, rep))
                        except (Timeout, RuntimeError, subprocess.SubprocessError) as e:
                            say(f"ERROR {sc['id']} {t['name']}: {e}")
                            record(dict(scenario=sc["id"], target=t["name"],
                                        speed=speed["name"], rep=rep, im=sc["im"],
                                        keys=sc["keys"], status="ERROR",
                                        problems=[str(e)]))
    except SystemExit as e:
        say(f"stopped: {e}")
    except Exception:  # noqa: BLE001
        say("runner crashed:\n" + traceback.format_exc())
    finally:
        write_summary(results, targets, speeds, scenarios)
        for app in apps.values():
            if app.proc and app.proc.poll() is None:
                if isinstance(app, Gtk) and os.environ.get("LIVE_STRACE"):
                    # strace would only let go of the app.
                    for e in app.entries():
                        if e.get("kind") == "ready":
                            try:
                                os.kill(e["pid"], signal.SIGTERM)
                            except ProcessLookupError:
                                pass
                app.proc.terminate()
        rpc_safe("finish")


def rpc_safe(name):
    try:
        rpc(name)
    except Exception:  # noqa: BLE001
        pass


def write_summary(results, targets, speeds, scenarios):
    by = {}
    for r in results:
        by.setdefault((r["scenario"], r["target"], r["speed"]), []).append(r)
    counts = {}
    for r in results:
        counts[r["status"]] = counts.get(r["status"], 0) + 1
    lines = ["# EWM live input method test", "",
             f"- run: `{RUN}`",
             "- totals: " + ", ".join(f"{k} {v}" for k, v in sorted(counts.items())),
             "", "PASS: as expected. FAIL: not. XFAIL: a known failure. "
             "XPASS: a known failure that passed. REF: the Emacs buffer run that "
             "sets the expectation.", ""]
    cols = [(t["name"], s["name"]) for t in targets if t["kind"] != "ref"
            for s in speeds]
    lines.append("| scenario | im | ref | " + " | ".join(f"{t} {s}" for t, s in cols)
                 + " |")
    lines.append("|---" * (3 + len(cols)) + "|")
    for sc in scenarios:
        ref = by.get((sc["id"], "ref", SPEEDS[0]["name"]), [{}])[0]
        row = [sc["id"], sc["im"],
               f"{ref.get('status', '-')} `{ref.get('text', '')!r}`"]
        for t, s in cols:
            rs = by.get((sc["id"], t, s))
            if not rs:
                row.append("skip" if t in (sc.get("skip") or {}) else "-")
            else:
                row.append("/".join(r["status"] for r in rs))
        lines.append("| " + " | ".join(row) + " |")
    lines += ["", "## Not passing", ""]
    for r in results:
        if r["status"] in ("PASS", "REF", "XFAIL"):
            continue
        lines.append(f"### {r['scenario']} in {r['target']} ({r['speed']}#{r['rep']}):"
                     f" {r['status']}")
        lines.append("")
        lines.append(f"- keys: `{r['keys']}`")
        for p in r.get("problems", []):
            lines.append(f"- {p}")
        if r.get("commits") is not None:
            lines.append(f"- commits seen by Emacs: {r.get('commits')!r}")
        if r.get("events"):
            lines.append("- trace:")
            lines.append("")
            lines.append("```")
            lines.extend(r["events"][-60:])
            lines.append("```")
        lines.append("")
    xfails = [r for r in results if r["status"] == "XFAIL"]
    if xfails:
        lines += ["## Known failures", ""]
        for r in xfails:
            lines.append(f"- {r['scenario']} in {r['target']} ({r['speed']}):"
                         f" {r['xfail']} -- {'; '.join(r['problems'])}")
    (RUN / "summary.md").write_text("\n".join(lines) + "\n", encoding="utf-8")
    say(f"summary: {RUN / 'summary.md'}")


if __name__ == "__main__":
    try:
        main()
    except Exception:
        say("runner crashed:\n" + traceback.format_exc())
        raise
