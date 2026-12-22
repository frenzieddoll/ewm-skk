;;; ewm-skk-keys.el --- Which keys DDSKK takes mid-conversion -*- lexical-binding: t -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is part of ewm-skk.

;;; Commentary:

;; While a conversion is open, every key typed into the field goes to
;; Emacs, as it would in an Emacs buffer.  What it then does follows
;; docs/rewrite-plan.org ("決めること・決めたこと"), since an app cannot
;; show everything Emacs does:
;;
;; - a key DDSKK binds, or one of `ewm-skk-commands', runs;
;; - a key bound to one of `ewm-skk-motion-commands' runs, and the
;;   caller decides afterwards whether the move stays (it may leave the
;;   conversion, or the field may not show a cursor inside the preedit);
;; - any other key does nothing.
;;
;; A key is looked at as the command loop will see it: after
;; `key-translation-map' (the user's C-h as DEL, say) and, for a key with
;; no binding, `local-function-key-map' (<backspace> as DEL).  The same
;; decision in ddskk-bridge is `ddskk-engine--wants-key-p' (400c767).
;; This file does not use EWM.

;;; Code:

(require 'ewm-skk-adapter)

(defcustom ewm-skk-commands
  '(keyboard-quit newline newline-and-indent delete-backward-char
    backward-delete-char-untabify self-insert-command)
  "Commands outside DDSKK's keymaps that a key runs mid-conversion.
DDSKK advises them to act on the conversion.  Keys bound in DDSKK's own
keymaps always run."
  :type '(repeat symbol)
  :group 'ewm-input-methods)

(defcustom ewm-skk-motion-commands
  '(backward-char forward-char left-char right-char
    move-beginning-of-line move-end-of-line beginning-of-line end-of-line
    backward-word forward-word left-word right-word
    next-line previous-line beginning-of-buffer end-of-buffer)
  "Commands that only move point, which a key runs mid-conversion.
A move that leaves the conversion drops it, since the app's cursor cannot
follow; one inside the conversion stays only where the field shows a
cursor in its preedit."
  :type '(repeat symbol)
  :group 'ewm-input-methods)

(defun ewm-skk--translate (key)
  "KEY as the command loop reads it in the current buffer."
  (let* ((tr (and (or (characterp key) (symbolp key))
                  (lookup-key key-translation-map (vector key))))
         (key (if (and (arrayp tr) (= (length tr) 1)) (aref tr 0) key)))
    (if (key-binding (vector key) t)
        key
      (let ((fk (lookup-key local-function-key-map (vector key))))
        (if (and (arrayp fk) (= (length fk) 1)) (aref fk 0) key)))))

(defvar ewm-skk-keys-other-maps nil
  "Active keymaps besides the global one whose keys are not DDSKK's.")

(defun ewm-skk--local-command (key)
  "The command KEY has in a keymap other than the global one, or nil.
That is DDSKK's, or one the user or a mode put there, but not one of
`ewm-skk-keys-other-maps'."
  (let ((binding (seq-some (lambda (map)
                             (and (not (eq map (current-global-map)))
                                  (not (memq map ewm-skk-keys-other-maps))
                                  (let ((b (lookup-key map (vector key))))
                                    (and (not (numberp b)) b))))
                           (current-active-maps))))
    (and (commandp binding) binding)))

(defun ewm-skk--use (key)
  "What KEY does mid-conversion in the current buffer.
`run' for a key DDSKK takes, `motion' for one that only moves point, nil
for one that does nothing."
  (let* ((key (ewm-skk--translate key))
         (cmd (key-binding (vector key) t)))
    (cond
     ((ewm-skk--text-p key) 'run)
     ((ewm-skk--local-command key) 'run)
     ((memq cmd ewm-skk-commands) 'run)
     ((memq cmd ewm-skk-motion-commands) 'motion))))

(provide 'ewm-skk-keys)
;;; ewm-skk-keys.el ends here
