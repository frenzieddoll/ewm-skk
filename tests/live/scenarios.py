"""Scenarios for live-runner.py.

keys: tokens separated by spaces.
  Nihon        each letter; an upper-case letter is typed with Shift
  SPC RET BS TAB ESC F9 <left> <right> <up> <down>
  / , . - ;    the key of that character (US layout)
  C-h          Ctrl with a key (also M- for Alt)
  ~mb          wait until a minibuffer is open (DDSKK registration, purge)
  ~mb0         wait until no minibuffer is open
  ~0.5         wait so many seconds

expect: the text the field must end with.  Without it, the text the same
  keys left in an Emacs buffer (the "ref" target) is expected.
skip: targets the scenario does not apply to, with the reason.
xfail: targets (or "*") where it is known to fail, with the reason.
reset_skk: start from an empty DDSKK private dictionary (the default for
  DDSKK scenarios, which would otherwise learn from each other).
chain: a DDSKK scenario that builds on the dictionary the one before left.
reset_kkc: start with kkc's learning forgotten.
"""

NO_CURSOR = "the xterm field is cat in raw mode: no cursor movement"
PREEDIT_CURSOR = ("EWM keeps a Wayland field's preedit cursor at the end, so a move "
                  "inside the conversion does nothing (docs/rewrite-plan.org)")

# korean-hangul inserts the syllables it finishes instead of returning
# them, and ewm-im commits only what the method returns.
HANGUL = ("ewm-im--input drops text the method left in the buffer "
          "(EWM text-input-seam f08d907)")

# chinese-py over text-input-v3: the client turns text input off right
# after the first preedit, which stops the composition (EWM and quail,
# not ewm-skk or ewm-xim).
PINYIN_TI = "the client deactivates text input after chinese-py's first preedit"

SCENARIOS = [
    # --- DDSKK (ewm-skk) -------------------------------------------------
    dict(id="skk-kana", im="japanese-skk", keys="aiueo", expect="あいうえお"),
    dict(id="skk-kanji", im="japanese-skk", keys="Nihon SPC C-j", expect="日本"),
    dict(id="skk-okuri", im="japanese-skk", keys="KaKu SPC C-j"),
    dict(id="skk-type-on", im="japanese-skk", keys="Nihon SPC ga",
         note="typing confirms the conversion"),
    dict(id="skk-egg-newline", im="japanese-skk", keys="Nihon SPC RET a",
         note="skk-egg-like-newline: RET in ▼ only confirms"),
    dict(id="skk-newline", im="japanese-skk", keys="a RET i",
         expect="あ\nい"),
    dict(id="skk-ch-reading", im="japanese-skk", keys="Nihon C-h C-h C-j",
         note="C-h edits the reading instead of reaching the app"),
    dict(id="skk-cg-reading", im="japanese-skk", keys="Nihon C-g a",
         note="C-g drops the reading"),
    dict(id="skk-cg-candidate", im="japanese-skk", keys="Nihon SPC C-g C-j",
         note="C-g in ▼ goes back to ▽"),
    dict(id="skk-ch-plain", im="japanese-skk", keys="aiu C-h",
         expect="あい", note="outside a conversion C-h is the app's Backspace"),
    dict(id="skk-left", im="japanese-skk", keys="Nihon SPC <left> a",
         skip={"xterm": NO_CURSOR},
         xfail={"gtk-wayland": PREEDIT_CURSOR, "brave": PREEDIT_CURSOR},
         note="Left moves point inside ▼, as in Emacs, where the field shows it"),
    dict(id="skk-latin", im="japanese-skk", keys="C-l abc C-j i",
         expect="abcい",
         note="C-l (ewm-mode-map): latin mode, C-j back to hiragana; "
              "l is a prefix in the user's rules (ll)"),
    dict(id="skk-katakana", im="japanese-skk", keys="q aiu q a"),
    dict(id="skk-prev-candidate", im="japanese-skk", keys="Kanji SPC SPC x C-j"),
    dict(id="skk-candidate-list", im="japanese-skk",
         keys="Kanji SPC SPC SPC SPC SPC ~0.5 a", echo="A:",
         note="the fifth SPC shows the candidate list in the echo area, "
              "a picks from it"),
    dict(id="skk-delete-kakutei", im="japanese-skk", keys="Nihon SPC BS",
         note="skk-delete-implies-kakutei"),
    dict(id="skk-sentence", im="japanese-skk",
         keys="Kyou SPC ha Ii SPC Tenki SPC desu C-j"),
    # Registration, in order, from an empty private dictionary.
    dict(id="skk-reg-abort", im="japanese-skk", reset_skk=True,
         keys="Hogehogera SPC SPC ~mb C-g ~mb0 C-j",
         note="giving the registration up keeps the reading"),
    dict(id="skk-reg-confirm", im="japanese-skk", chain=True,
         keys="Hogehogera SPC SPC ~mb kakiku RET ~mb0",
         expect="かきく"),
    dict(id="skk-reg-use", im="japanese-skk", chain=True, keys="Hogehogera SPC C-j",
         expect="かきく"),
    dict(id="skk-purge", im="japanese-skk", chain=True,
         keys="Hogehogera SPC X ~mb y ~mb0"),
    dict(id="skk-after-purge", im="japanese-skk", chain=True, keys="Hogehogera SPC C-j",
         note="the purged word is gone"),

    # --- quail: Japanese (kkc) ------------------------------------------
    dict(id="ja-kana", im="japanese", keys="aiueo RET", reset_kkc=True),
    dict(id="ja-kanji", im="japanese", keys="kanji SPC RET", reset_kkc=True),
    dict(id="ja-next-candidate", im="japanese", keys="kanji SPC SPC RET",
         reset_kkc=True),
    dict(id="ja-type-on", im="japanese", keys="tikyuu SPC a RET", reset_kkc=True,
         xfail={"*": "pr/kkc-fix (the key that ends a kkc conversion) is not "
                     "in EWM yet"},
         note="the key that ends a kkc conversion stays with the field"),

    # --- quail: other languages -----------------------------------------
    dict(id="latin-postfix", im="latin-1-postfix", keys="o / s s SPC"),
    dict(id="hangul", im="korean-hangul", keys="gksrmf SPC", expect="한글 ",
         xfail={"*": HANGUL}),
    dict(id="hangul-bs", im="korean-hangul", keys="gksr BS mf SPC",
         note="BS takes a jamo off the syllable being built",
         xfail={"*": HANGUL}),
    dict(id="pinyin", im="chinese-py", keys="nihao SPC",
         xfail={"gtk-wayland": PINYIN_TI, "brave": PINYIN_TI}),
]

# The ref target runs every scenario in an Emacs buffer, for the
# expectations; the others are the apps under test.
TARGETS = [
    dict(name="ref", kind="ref", path="Emacs buffer"),
    dict(name="gtk-x11", kind="gtk", title="^imtest-x11$",
         path="XIM on-the-spot (GTK 3, Xwayland)"),
    dict(name="xterm", kind="xterm", title="^imtest-xterm$",
         path="XIM root style (Xlib, Xwayland)"),
    dict(name="gtk-wayland", kind="gtk", title="^imtest-wayland$", wayland=True,
         path="text-input-v3 (GTK 3)"),
    dict(name="brave", kind="brave", title="^imtest-brave ", wayland=True,
         path="text-input-v3 (Chromium)"),
]

# Milliseconds ydotool waits between key events (a key is two events).
SPEEDS = [
    dict(name="normal", delay=60),
    dict(name="fast", delay=4),
]
