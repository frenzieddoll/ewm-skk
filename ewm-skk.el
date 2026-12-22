;;; ewm-skk.el --- DDSKK as an input method for EWM text fields -*- lexical-binding: t -*-

;; Copyright (C) 2026 frenzieddoll
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Author: frenzieddoll
;; URL: https://codeberg.org/frenzieddoll/ewm-skk
;; Version: 0.1.0
;; Package-Requires: ((emacs "30.1"))
;; Keywords: i18n

;;; Commentary:

;; EWM serves client text fields through the surface buffer's
;; `input-method-function', as quail does in Emacs buffers.  DDSKK has
;; none: `japanese-skk' turns `skk-mode' on, which converts in commands
;; that edit the buffer, so EWM would commit the raw romaji.
;;
;; `ewm-skk-mode' gives a surface buffer in `japanese-skk' an
;; `input-method-function' that runs each key as the DDSKK command it is
;; bound to, as the command loop would, and goes on reading keys while a
;; conversion (▽/▼) or a romaji prefix is open.  Text DDSKK confirms is
;; committed at once, the rest shows as preedit.  A key DDSKK has no
;; command for confirms the conversion and goes back to the client.
;;
;; The compositor applies a surface's `ewm-surface-emulate-keys' and
;; `ewm-mode-map' before any input method sees a key, so C-h emulating
;; Backspace would delete in the client, and C-h as the help prefix would
;; take the keyboard to Emacs.  While a conversion is open the surface's
;; own emulations are lifted, and so are the `ewm-mode-map' keys DDSKK
;; binds or the surface emulates; a key DDSKK has no command for runs as
;; the key it emulates (C-h as Backspace).
;;
;; DDSKK's own minibuffer (registering a word, purging one) takes the
;; keyboard from the field, which then loses focus.  The client would
;; keep its preedit as typed text, so the preedit is cleared first; EWM
;; would end the composition, so that is held off while the minibuffer
;; is open; and the reading shows again once the field has focus back.
;;
;; It serves Wayland fields and, with ewm-xim, X clients alike.  It
;; needs EWM's `ewm-im' relay (EWM PR #269), and for the last two
;; points it advises EWM internals (`ewm--mode-map-entries',
;; `ewm-im-stop', `ewm--handle-text-input-activated'), so an EWM update
;; can break it.
;;
;; Usage:
;;   (require 'ewm-skk)
;;   (ewm-skk-mode 1)
;; then turn on japanese-skk (C-\), or `skk-mode' itself (C-x j), in an
;; app's buffer.  There `skk-mode' turns the input method on and off with
;; it, since EWM only serves a buffer that has an input method.

;;; Code:

(require 'cl-lib)
(require 'ewm-im)
(require 'ewm-input)

(defvar skk-mode)
(defvar skk-henkan-mode)
(defvar skk-henkan-start-point)
(defvar skk-prefix-overlay)
(declare-function skk-henkan-inactivate "skk")
(declare-function skk-henkan-off-by-quit "skk")
(declare-function skk-erase-prefix "skk-macs")
(declare-function skk-kakutei "skk")

(defcustom ewm-skk-commands
  '(keyboard-quit newline delete-backward-char backward-delete-char-untabify
    self-insert-command)
  "Non-SKK commands a key may run while a conversion is under way.
Commands named skk-* always run.  Any other key confirms the conversion,
then goes to the client."
  :type '(repeat symbol)
  :group 'ewm-input-methods)

(defconst ewm-skk--key-translations
  '((backspace . ?\d) (return . ?\r) (kp-enter . ?\r) (tab . ?\t)
    (escape . ?\e) (delete . ?\d))
  "Function keys as the ASCII keys `local-function-key-map' turns them into.")

(defconst ewm-skk--command-remaps '((newline-and-indent . newline))
  "Commands run as another one: a text field does its own indenting.")

(defconst ewm-skk--marks '(?▽ ?▼)
  "Characters DDSKK puts before the text it is converting.")

(defconst ewm-skk--abort 'ewm-im--abort
  "The event EWM queues when the field goes away mid-composition.")

(defvar-local ewm-skk--last-command nil
  "The `this-command' of the last key DDSKK ran in this surface buffer.")

(defvar-local ewm-skk--preedit ""
  "Text last shown as preedit for this surface buffer's field.")

(defvar-local ewm-skk--emulations nil
  "This surface's own `ewm-surface-emulate-keys', lifted while converting.")

(defvar ewm-skk--lifted nil
  "Surface buffer whose intercepted keys are lifted, else nil.")

(defvar ewm-skk--reading nil
  "Surface buffer this input method reads keys for, else nil.")

(defvar ewm-skk--depth 0
  "Minibuffer depth when the input method started reading.")

(defvar ewm-skk--lent nil
  "Non-nil once DDSKK's minibuffer took the keyboard from the field.")


;;; State

(defun ewm-skk--prefix ()
  "The romaji DDSKK is still reading, as displayed, or nil."
  (when-let* ((ov (bound-and-true-p skk-prefix-overlay))
              ((overlayp ov))
              ((eq (overlay-buffer ov) (current-buffer)))
              (text (overlay-get ov 'after-string))
              ((not (string-empty-p text))))
    text))

(defun ewm-skk--open-p ()
  "Non-nil while DDSKK converts or reads romaji in the current buffer."
  (or (bound-and-true-p skk-henkan-mode) (ewm-skk--prefix)))

(defun ewm-skk--boundary ()
  "Position before which the current buffer's text is confirmed."
  (let ((start (and (bound-and-true-p skk-henkan-mode)
                    (markerp skk-henkan-start-point)
                    (marker-position skk-henkan-start-point))))
    (cond ((null start) (point-max))
          ((memq (char-before start) ewm-skk--marks) (1- start))
          (t start))))

(defun ewm-skk--preedit-text ()
  "The current buffer's unconfirmed text with the pending romaji in place."
  (let ((text (buffer-substring-no-properties (point-min) (point-max))))
    (if-let* ((prefix (ewm-skk--prefix))
              (at (- (overlay-start skk-prefix-overlay) (point-min)))
              ((<= 0 at (length text))))
        (concat (substring text 0 at) (substring-no-properties prefix)
                (substring text at))
      text)))

(defun ewm-skk--text-p (key)
  "Non-nil for a KEY DDSKK reads as text."
  (and (characterp key) (>= key ?\s) (/= key 127)))

;;; Emulations

(defun ewm-skk--send-intercepts ()
  "Tell the compositor which keys to intercept now."
  (when (bound-and-true-p ewm--module-mode)
    (ewm--send-intercept-keys)))

(defun ewm-skk--lift-emulations ()
  "Lift the current surface's intercepted keys DDSKK needs while converting."
  (unless (eq ewm-skk--lifted (current-buffer))
    (setq ewm-skk--lifted (current-buffer))
    (when (and (local-variable-p 'ewm-surface-emulate-keys)
               ewm-surface-emulate-keys)
      (setq ewm-skk--emulations ewm-surface-emulate-keys)
      (setq-local ewm-surface-emulate-keys nil))
    (ewm-skk--send-intercepts)))

(defun ewm-skk--restore-emulations ()
  "Give the current surface back the keys lifted from it."
  (when (eq ewm-skk--lifted (current-buffer))
    (setq ewm-skk--lifted nil)
    (when ewm-skk--emulations
      (setq-local ewm-surface-emulate-keys ewm-skk--emulations)
      (setq ewm-skk--emulations nil))
    (ewm-skk--send-intercepts)))

(defun ewm-skk--needs-p (event)
  "Non-nil when the converting surface wants EVENT for DDSKK."
  (or (ewm-skk--emulated event)
      (ewm-skk--skk-command-p (ewm-skk--binding event))))

(defun ewm-skk--mode-map-entries (entries)
  "ENTRIES of `ewm-mode-map' without those the converting surface needs."
  (if-let* ((buf ewm-skk--lifted)
            ((buffer-live-p buf)))
      (with-current-buffer buf
        (seq-remove (lambda (entry) (ewm-skk--needs-p (car entry))) entries))
    entries))

(defun ewm-skk--emulated (key)
  "The key KEY emulates on this surface, when it is a single key, else nil."
  (cl-loop for (from . to) in ewm-skk--emulations
           when (and (stringp from) (stringp to)
                     (equal (key-parse from) (vector key)))
           return (let ((keys (key-parse to)))
                    (and (= (length keys) 1) (aref keys 0)))))

;;; Running keys

(defun ewm-skk--binding (key)
  "The command KEY runs in the current buffer, or nil."
  (let* ((key (alist-get key ewm-skk--key-translations key))
         (cmd (key-binding (vector key) t))
         (cmd (alist-get cmd ewm-skk--command-remaps cmd)))
    (and (commandp cmd) cmd)))

(defun ewm-skk--skk-command-p (cmd)
  "Non-nil when CMD belongs to DDSKK or to `ewm-skk-commands'."
  (and (symbolp cmd)
       (or (string-prefix-p "skk-" (symbol-name cmd))
           (memq cmd ewm-skk-commands))))

(defun ewm-skk--run-hook (hook)
  "Run HOOK, reporting instead of raising its errors."
  (condition-case err
      (run-hooks hook)
    (error (message "ewm-skk: %s: %s" hook (error-message-string err)))))

(defun ewm-skk--execute (key &optional cmd)
  "Run CMD, else what KEY is bound to, in the current buffer.
It runs as the command loop would, with KEY as the key that invoked it."
  (let* ((event (alist-get key ewm-skk--key-translations key))
         (cmd (or cmd (ewm-skk--binding key))))
    (when cmd
      (let ((last-command ewm-skk--last-command)
            (this-command cmd)
            (real-this-command cmd)
            (this-original-command cmd)
            (last-command-event event)
            (last-nonmenu-event event)
            (current-prefix-arg nil)
            (deactivate-mark nil))
        ;; DDSKK replays a key's original binding from `this-command-keys'.
        (when (characterp event)
          (set--this-command-keys (string event)))
        (save-current-buffer
          (ewm-skk--run-hook 'pre-command-hook)
          (condition-case err
              (command-execute cmd nil (vector event))
            ;; DDSKK quits or errors where the command loop would beep.
            (quit nil)
            (error (message "%s" (error-message-string err))))
          (ewm-skk--run-hook 'post-command-hook))
        (setq ewm-skk--last-command this-command)))))

(defun ewm-skk--show (surface-id)
  "Show SURFACE-ID's client the current buffer's unconfirmed text."
  (let ((text (ewm-skk--preedit-text)))
    (unless (equal text ewm-skk--preedit)
      (setq ewm-skk--preedit text)
      (ewm-im-preedit text surface-id))))

(defun ewm-skk--flush (surface-id)
  "Commit to SURFACE-ID what DDSKK confirmed, and show the rest.
Return the newline Return left at the end of the confirmed text, if any,
so that the key can go to the client as a key instead."
  (let* ((end (ewm-skk--boundary))
         (text (buffer-substring-no-properties (point-min) end))
         (newline (string-suffix-p "\n" text)))
    (let ((inhibit-modification-hooks t))
      (delete-region (point-min) end))
    (when newline (setq text (substring text 0 -1)))
    (unless (string-empty-p text)
      ;; A commit replaces the preedit.
      (setq ewm-skk--preedit "")
      (ewm-im-commit text surface-id))
    (ewm-skk--show surface-id)
    newline))

(defun ewm-skk--abandon (surface-id)
  "Drop the current buffer's unfinished conversion without learning it.
Clear SURFACE-ID's preedit too."
  (condition-case err
      (progn
        (when (eq skk-henkan-mode 'active) (skk-henkan-inactivate))
        (when (eq skk-henkan-mode 'on) (skk-henkan-off-by-quit))
        (skk-erase-prefix 'clean))
    (error (message "ewm-skk: %s" (error-message-string err))))
  (let ((inhibit-modification-hooks t))
    (erase-buffer))
  (unless (string-empty-p ewm-skk--preedit)
    (setq ewm-skk--preedit "")
    (ewm-im-preedit "" surface-id)))

(defun ewm-skk--hand-back (key field)
  "Give KEY back: to EWM, which types it into the client, when FIELD.
Otherwise it is a command key, which the command loop runs once the
field's queued keys are through."
  (if field
      (push (cons 'no-record key) unread-command-events)
    (setq unread-command-events
          (nconc unread-command-events (list (cons t key))))))

(defun ewm-skk--runs-p (key)
  "Non-nil when DDSKK takes KEY: text, or a command of its mid-conversion."
  (or (ewm-skk--text-p key)
      (and (ewm-skk--open-p)
           (ewm-skk--skk-command-p (ewm-skk--binding key)))))

(defun ewm-skk--next ()
  "The next key, with non-nil when it came from the field: (KEY . FIELD)."
  (let ((queued (eq (car-safe (car unread-command-events)) 'no-record))
        (raw (length ewm-im--raw))
        (key (read-event)))
    ;; At typing speed the field's key comes while `read-event' waits:
    ;; EWM queues it, and its raw event, only then.
    (cons key (or queued (> (length ewm-im--raw) raw)))))

(defun ewm-skk--minibuffer-setup ()
  "Clear the field's preedit before DDSKK's minibuffer takes the keyboard.
A client losing focus may keep its preedit as typed text."
  (when (and (buffer-live-p ewm-skk--reading)
             (= (minibuffer-depth) (1+ ewm-skk--depth)))
    (setq ewm-skk--lent t)
    (with-current-buffer ewm-skk--reading
      (unless (string-empty-p ewm-skk--preedit)
        (setq ewm-skk--preedit "")
        (ewm-im-preedit "" ewm-surface-id)))))

(defun ewm-skk--hold-stop (surface-id)
  "Non-nil, keeping SURFACE-ID's composition, while DDSKK's minibuffer has it."
  (and ewm-skk--lent
       (buffer-live-p ewm-skk--reading)
       (eql surface-id (buffer-local-value 'ewm-surface-id ewm-skk--reading))))

(defun ewm-skk--field-back (&rest _)
  "Show the reading again once the field DDSKK reads for has focus back."
  (when (and ewm-skk--lent (buffer-live-p ewm-skk--reading)
             (= (minibuffer-depth) ewm-skk--depth))
    (setq ewm-skk--lent nil)
    (with-current-buffer ewm-skk--reading
      (setq ewm-skk--preedit "")
      (ewm-skk--show ewm-surface-id))))

(defun ewm-skk-input-method (key)
  "Run KEY, and the keys that follow while a conversion is open, in DDSKK.
The `input-method-function' of a surface buffer in `japanese-skk'.
What DDSKK confirms is committed as it goes, so the value is nil."
  (let ((surface-id ewm-surface-id)
        (input-method-function nil)
        ;; This method shows its own preedit, with the pending romaji.
        (pre-redisplay-functions (remq 'ewm-im--preedit-sync
                                       pre-redisplay-functions))
        (ewm-skk--reading (current-buffer))
        (ewm-skk--depth (minibuffer-depth))
        (ewm-skk--lent nil)
        (field t)
        (more t))
    (setq ewm-skk--preedit "")
    (unwind-protect
        (while more
          (let ((run (cond ((eq key ewm-skk--abort) nil)
                           ((ewm-skk--runs-p key) key)
                           ((when-let* ((to (ewm-skk--emulated key))
                                        ((ewm-skk--runs-p to)))
                              to)))))
            (cond
             ((eq key ewm-skk--abort)
              (ewm-skk--abandon surface-id)
              (setq more nil))
             (run
              (ewm-skk--execute run)
              (when (ewm-skk--flush surface-id)
                (ewm-skk--hand-back key field))
              (setq more (ewm-skk--open-p)))
             (t
              ;; Leaving the conversion for another key confirms it, as
              ;; `C-j' does.
              (when (ewm-skk--open-p)
                (ewm-skk--execute ?\C-j #'skk-kakutei)
                (ewm-skk--flush surface-id))
              (ewm-skk--hand-back key field)
              (setq more nil))))
          (when more
            (ewm-skk--lift-emulations)
            (pcase-setq `(,key . ,field) (ewm-skk--next))))
      (ewm-skk--restore-emulations))
    nil))

;;; Setup

(defun ewm-skk--surface-skk-p ()
  "Non-nil when the current buffer is a surface buffer in `skk-mode'."
  (and (bound-and-true-p ewm-surface-id) (bound-and-true-p skk-mode)))

(defun ewm-skk--on-activate ()
  "Serve the current surface buffer's fields with DDSKK, once it is on."
  (when (ewm-skk--surface-skk-p)
    (setq-local input-method-function #'ewm-skk-input-method)))

(defvar ewm-skk-mode)

(defvar ewm-skk--syncing nil
  "Non-nil while `skk-mode' and the input method are being put in step.")

(defun ewm-skk--sync-input-method (&rest _)
  "Turn `japanese-skk' on or off with `skk-mode' in a surface buffer."
  (when (and ewm-skk-mode (not ewm-skk--syncing)
             (bound-and-true-p ewm-surface-id))
    (let ((ewm-skk--syncing t))
      (cond ((and (bound-and-true-p skk-mode) (not current-input-method))
             (activate-input-method "japanese-skk"))
            ((and (not (bound-and-true-p skk-mode))
                  (equal current-input-method "japanese-skk"))
             (deactivate-input-method))))))

(defun ewm-skk--on-deactivate ()
  "Stop serving the current surface buffer with DDSKK."
  (when (eq input-method-function #'ewm-skk-input-method)
    (kill-local-variable 'input-method-function)))

;;;###autoload
(define-minor-mode ewm-skk-mode
  "Type into EWM text fields with DDSKK.
Surface buffers in `japanese-skk' convert in Emacs and show the reading
as preedit in the client's field."
  :global t
  :group 'ewm-input-methods
  (let ((add (if ewm-skk-mode #'add-hook #'remove-hook)))
    (funcall add 'input-method-activate-hook #'ewm-skk--on-activate)
    (funcall add 'input-method-deactivate-hook #'ewm-skk--on-deactivate))
  (if ewm-skk-mode
      (progn
        (advice-add 'skk-mode :after #'ewm-skk--sync-input-method)
        (advice-add 'ewm--mode-map-entries :filter-return
                    #'ewm-skk--mode-map-entries)
        (advice-add 'ewm-im-stop :before-until #'ewm-skk--hold-stop)
        (advice-add 'ewm--handle-text-input-activated :after
                    #'ewm-skk--field-back)
        (add-hook 'minibuffer-setup-hook #'ewm-skk--minibuffer-setup))
    (advice-remove 'skk-mode #'ewm-skk--sync-input-method)
    (advice-remove 'ewm--mode-map-entries #'ewm-skk--mode-map-entries)
    (advice-remove 'ewm-im-stop #'ewm-skk--hold-stop)
    (advice-remove 'ewm--handle-text-input-activated #'ewm-skk--field-back)
    (remove-hook 'minibuffer-setup-hook #'ewm-skk--minibuffer-setup))
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (if (and ewm-skk-mode current-input-method)
          (ewm-skk--on-activate)
        (ewm-skk--on-deactivate)))))

(provide 'ewm-skk)
;;; ewm-skk.el ends here
