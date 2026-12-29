#!/usr/bin/env bash
# Run the live input method test in an EWM session of its own.
#
# Start it from a free TTY (Ctrl+Alt+F2, log in), not from a running EWM.
# It starts EWM with the user's init.el and this checkout of ewm-skk and
# ewm-xim, opens the test apps and types every scenario through ydotool.
# Do not touch the keyboard or the mouse until it ends (about 30 minutes);
# switching to another VT pauses it.  At the end the session closes and
# the summary is printed here.
#
# Environment (all optional):
#   EWM_SOURCE     EWM checkout with a built module (~/.emacs.d/elpa/ewm)
#   EWM_XIM_DIR    ewm-xim checkout (~/projects/lisp/ewm-xim)
#   LIVE_ONLY      regexp: only the scenarios whose id matches
#   LIVE_TARGETS   comma list: only these apps (gtk-x11,xterm,gtk-wayland,brave)
#   LIVE_SPEEDS    comma list: normal,fast
#   LIVE_REPEAT    times to run the whole matrix (1)
#   LIVE_KEEP      set: leave the session running at the end
#   LIVE_STRACE    set: run the X11 GTK app under strace (imtest-x11.strace)
# To stop early: touch STOP in the run directory, or switch VT and kill emacs.

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SKK_DIR="$(cd "$HERE/../.." && pwd)"
XIM_DIR="${EWM_XIM_DIR:-$HOME/projects/lisp/ewm-xim}"
EWM_SOURCE="${EWM_SOURCE:-$HOME/.emacs.d/elpa/ewm}"
EMACS_BIN="${EMACS_BIN:-emacs}"
SERVER=ewm-live

if [[ -n "${WAYLAND_DISPLAY:-}" || -n "${DISPLAY:-}" ]]; then
    echo "Run this from a TTY, not inside a graphical session." >&2
    exit 1
fi
tty_dev="$(tty)"
if [[ ! "$tty_dev" =~ ^/dev/tty([0-9]+)$ ]]; then
    echo "Not on a virtual console: $tty_dev" >&2
    exit 1
fi
export LIVE_VT="${BASH_REMATCH[1]}"

export LIVE_RUN_DIR="${LIVE_RUN_DIR:-$HOME/ewm-live-test/$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$LIVE_RUN_DIR"

export EWM_MODULE_PATH="$EWM_SOURCE/compositor/target/release/libewm_core.so"
[[ -f "$EWM_MODULE_PATH" ]] || { echo "No module: $EWM_MODULE_PATH" >&2; exit 1; }

for cmd in ydotool xterm brave python3 emacsclient; do
    command -v "$cmd" >/dev/null || { echo "Missing: $cmd" >&2; exit 1; }
done
python3 -c 'import gi; gi.require_version("Gtk", "3.0")' ||
    { echo "Missing: python-gobject with GTK 3" >&2; exit 1; }

started_ydotoold=
if ! pgrep -u "$USER" -x ydotoold >/dev/null; then
    ydotoold >"$LIVE_RUN_DIR/ydotoold.log" 2>&1 &
    started_ydotoold=$!
    sleep 1
fi

{
    echo "date: $(date -Is)"
    echo "ewm: $(git -C "$EWM_SOURCE" log -1 --format='%h %s' 2>/dev/null)"
    echo "ewm-skk: $(git -C "$SKK_DIR" log -1 --format='%h %s' 2>/dev/null)"
    echo "ewm-xim: $(git -C "$XIM_DIR" log -1 --format='%h %s' 2>/dev/null)"
    echo "emacs: $("$EMACS_BIN" --version | head -1)"
} >"$LIVE_RUN_DIR/versions.txt"

export EWM=enable
export LANG=ja_JP.UTF-8
unset GTK_IM_MODULE QT_IM_MODULE
export XMODIFIERS=@im=ewm-xim
export RUST_LOG="${RUST_LOG:-ewm=info,smithay=warn}"

echo "Live test: $LIVE_RUN_DIR"
echo "Hands off the keyboard and mouse until it ends."
sleep 3

status=0
"$EMACS_BIN" -Q --fg-daemon="$SERVER" \
    --eval '(setq load-prefer-newer t)' \
    --eval '(package-activate-all)' \
    -L "$EWM_SOURCE/lisp" -L "$XIM_DIR" -L "$SKK_DIR" \
    -l ewm \
    -l "$XIM_DIR/ewm-xim.el" \
    -l "$SKK_DIR/ewm-skk.el" \
    -l "$HOME/.emacs.d/init.el" \
    -l "$HERE/live-setup.el" \
    -f ewm-start-module \
    >"$LIVE_RUN_DIR/emacs.log" 2>&1 || status=$?

[[ -n "$started_ydotoold" ]] && kill "$started_ydotoold" 2>/dev/null || true

echo "Emacs exited ($status)."
if [[ -f "$LIVE_RUN_DIR/summary.md" ]]; then
    grep -m1 '^- totals:' "$LIVE_RUN_DIR/summary.md" || true
    echo "Summary: $LIVE_RUN_DIR/summary.md"
else
    echo "No summary; see $LIVE_RUN_DIR/runner.log and emacs.log"
fi
