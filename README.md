# ewm-skk

> The home of this package is <https://codeberg.org/frenzieddoll/ewm-skk>.
> <https://github.com/frenzieddoll/ewm-skk> is a read-only mirror: please
> send issues and pull requests to Codeberg.

[DDSKK](https://github.com/skk-dev/ddskk) as an input method for
[EWM](https://codeberg.org/ezemtsov/ewm) text fields: Wayland apps over
text-input-v3, and X apps through [ewm-xim](https://codeberg.org/frenzieddoll/ewm-xim).

DDSKK converts inside editing commands and leaves `input-method-function`
alone, so EWM's relay would commit the raw romaji.  `ewm-skk-mode` gives each
app buffer that uses `japanese-skk` an `input-method-function` that runs
Emacs's own command loop on the keys typed while a conversion is open, so
DDSKK behaves as it does in an Emacs buffer, with your own settings and key
translations.  Confirmed text is committed to the app, the rest shows there as
preedit.  Registering and purging words in the minibuffer work too.

## Keys mid-conversion

A key does what it does in an Emacs buffer, as far as the app can show it:

- Keys DDSKK binds, and `ewm-skk-commands` (Return, Backspace, C-g, ...),
  run as usual.
- A move out of the conversion (C-a, Home, ...) drops the conversion: the
  app's cursor cannot follow point.
- A move inside it (Left, C-b, ...) moves point where the field shows a
  cursor inside its preedit: X apps drawing their own preedit, with ewm-xim.
  Elsewhere it does nothing for now: EWM keeps a Wayland field's preedit
  cursor at the end.
- `ewm-mode-map` commands run, and the conversion stays open.
- Any other key does nothing.

`ewm-skk-motion-commands` lists the commands taken as moves.  Should a
conversion ever get stuck, `M-x ewm-skk-reset` puts everything back.

## Known limitations

- EWM does not tell Emacs what kind of field has focus, so ewm-skk converts in
  password fields too.

## Requirements

- EWM with the `ewm-im` relay: its master since PR #269 (or that PR's branch,
  `text-input-seam`).
- [DDSKK](https://github.com/skk-dev/ddskk).

Neither is in `Package-Requires`: EWM is in no package archive, and both are
often installed outside package.el (Nix, a distribution package, DDSKK's
`make install`).  package.el would then refuse to activate this package.

## Setup

```elisp
(leaf ewm-skk
  :vc (:url "https://codeberg.org/frenzieddoll/ewm-skk")
  :after ewm skk
  :require t
  :config (ewm-skk-mode 1))
```

Then turn on `japanese-skk` (`C-\`) or `skk-mode` (`C-x j`) in an app's
buffer.

## Caveat

Beyond EWM's public input method interface, ewm-skk advises some EWM
internals:

- `ewm--mode-map-entries` and `ewm--send-intercept-keys`: while a conversion
  is open, keys DDSKK uses (C-h, C-j, ...) go to DDSKK, not to
  `ewm-surface-emulate-keys` or `ewm-mode-map`.
- `ewm-im-stop` and `ewm--handle-text-input-activated`: DDSKK's minibuffer
  (registering a word) does not end the conversion, and the reading shows
  again when the field gets focus back.
- `ewm--handle-key`: an `ewm-mode-map` key (C-j, say) that DDSKK took over
  while a conversion was open, and that arrives just after it closed, runs
  its command instead of reaching the app.
- It also drops `ewm-im--preedit-sync` while it shows its own preedit, and
  knows the abort event (`ewm-im-abort`, `ewm-im--abort` on `text-input-seam`).

An EWM update can rename these.  Public hooks for them have been proposed
upstream.

## Tests

The tests drive the real DDSKK with a small dictionary in
`tests/fixtures`, and load the module stubs from an EWM source tree named by
`EWM_DIR`.  Keep `</dev/null`: a missing word would open a registration
prompt that waits on stdin.

```sh
EWM_DIR=~/src/ewm emacs -Q -batch -L . -L /path/to/ddskk -L /path/to/ccc \
  -l tests/ewm-skk-tests.el -f ert-run-tests-batch-and-exit </dev/null
```

`tests/ewm-skk-xim-tests.el` runs DDSKK in xterm over ewm-xim.  Load
ewm-xim's tests first, then this package's, then it: each test file loads
EWM's stubs, and this package's own must come last.

## License

GPL-3.0-or-later.
