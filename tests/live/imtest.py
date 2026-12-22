#!/usr/bin/env python3
"""A GTK 3 text field that records what reaches it, for live-runner.py.

Each change of the text and of the preedit is appended to --log as a
JSON line.  SIGUSR1 empties the field.  Run it with GDK_BACKEND=x11 and
GTK_IM_MODULE=xim to get XIM (ewm-xim), or GDK_BACKEND=wayland for
text-input-v3.
"""

import argparse
import json
import os
import signal
import time
import warnings

import gi

warnings.filterwarnings("ignore", category=DeprecationWarning)

gi.require_version("Gtk", "3.0")
from gi.repository import GLib, Gtk, Pango  # noqa: E402


def main():
    ap = argparse.ArgumentParser()
    # Not --name: GTK takes that one from argv.
    ap.add_argument("--id", required=True)
    ap.add_argument("--log", required=True)
    args = ap.parse_args()

    GLib.set_prgname(args.id)
    log = open(args.log, "a", encoding="utf-8", buffering=1)

    def record(kind, **kw):
        kw.update(t=time.time(), kind=kind)
        log.write(json.dumps(kw, ensure_ascii=False) + "\n")

    win = Gtk.Window(title=args.id)
    win.set_default_size(900, 500)
    view = Gtk.TextView()
    view.set_wrap_mode(Gtk.WrapMode.CHAR)
    view.override_font(Pango.FontDescription("Sans 24"))
    buf = view.get_buffer()

    def text():
        return buf.get_text(buf.get_start_iter(), buf.get_end_iter(), True)

    buf.connect("changed", lambda _b: record("text", value=text()))
    view.connect("preedit-changed", lambda _v, s: record("preedit", value=s))
    view.connect("focus-in-event", lambda *_: record("focus", value=True))
    view.connect("focus-out-event", lambda *_: record("focus", value=False))

    def reset():
        buf.set_text("")
        record("reset")
        return GLib.SOURCE_CONTINUE

    GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGUSR1, reset)
    GLib.unix_signal_add(GLib.PRIORITY_DEFAULT, signal.SIGTERM, Gtk.main_quit)

    scroll = Gtk.ScrolledWindow()
    scroll.add(view)
    win.add(scroll)
    win.connect("destroy", Gtk.main_quit)
    win.show_all()
    view.grab_focus()
    record("ready", pid=os.getpid(),
           backend=os.environ.get("GDK_BACKEND", ""),
           im_module=os.environ.get("GTK_IM_MODULE", ""))
    Gtk.main()


if __name__ == "__main__":
    main()
