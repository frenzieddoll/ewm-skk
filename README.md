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
DDSKK's commands and keeps reading while a conversion is open.  Confirmed text
is committed to the app, the rest shows there as preedit.  Registering and
purging words in the minibuffer work too.

## Requirements

- EWM with the `ewm-im` relay (EWM PR #269, branch `text-input-seam`, until
  it is merged).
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
- It also drops `ewm-im--preedit-sync` while it shows its own preedit, and
  knows the abort event `ewm-im--abort`.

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

`tests/ewm-skk-xim-tests.el` runs DDSKK in xterm over ewm-xim; load it after
ewm-xim's and this package's tests.

## License

GPL-3.0-or-later.
