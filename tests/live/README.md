# Live scenario test

The ERT suites drive DDSKK and ewm-xim in batch, with the compositor
stubbed.  This test types into real apps in a real EWM session instead,
through ydotool, so every key takes a keyboard's path: the compositor, the
user's key emulations and `ewm-mode-map`, then text-input-v3 or Xwayland
and XIM.  Nothing is checked by eye: each app records what reached its
field, and the runner compares it with what the same keys left in an
Emacs buffer.

| target | path |
|---|---|
| ref | an Emacs buffer: the expectation |
| gtk-x11 | XIM on-the-spot, GTK 3 under Xwayland (ewm-xim) |
| xterm | XIM root style, Xlib (ewm-xim) |
| gtk-wayland | text-input-v3, GTK 3 |
| brave | text-input-v3, Chromium |

Input methods: DDSKK (ewm-skk), and quail `japanese` (kkc),
`latin-1-postfix`, `korean-hangul` and `chinese-py` without it.  Every
scenario runs at two speeds (`normal`: 60 ms between key events, `fast`:
4 ms).  The scenarios are in `scenarios.py`.

A run passes when the field ends with the expected text, no preedit is
left, no conversion or minibuffer is open, the app's key emulations are
back, and *Messages* has no new error.

## Running

Needs ydotool (with access to /dev/uinput), xterm, Brave, python-gobject
with GTK 3, and a built EWM module (`~/.emacs.d/elpa/ewm` by default).

1. Switch to a free TTY (Ctrl+Alt+F2) and log in.
2. Run `tests/live/run-live.sh`.
3. Keep off the keyboard and the mouse.  The full run takes about 20 to
   30 minutes; switching to another VT pauses it.
4. At the end the session closes and the TTY shows the totals and the
   path of `summary.md`.

For a short check first:

```sh
LIVE_ONLY='skk-kana|skk-kanji|hangul' LIVE_SPEEDS=normal tests/live/run-live.sh
```

Other knobs: `LIVE_TARGETS=gtk-x11,xterm`, `LIVE_REPEAT=2`, `LIVE_KEEP=1`
(leave the session up), `EWM_SOURCE`, `EWM_XIM_DIR`.  To stop early,
touch `STOP` in the run directory.

## Results

Each run writes `~/ewm-live-test/<date>/`:

- `summary.md`: the matrix, and for every run that did not pass, its
  problems and the trace of what the input method sent.
- `results.jsonl`: one record per run.
- `trace.log`: every commit, preedit, forwarded key and text-input event,
  with a `====` line at the start of each run.
- `runner.log`, `emacs.log`, the apps' own logs.

The test session uses the user's init.el, but DDSKK's dictionary, record
and study files and kkc's learning file point into the run directory, so
the user's are never written.  The DDSKK private dictionary starts empty.
