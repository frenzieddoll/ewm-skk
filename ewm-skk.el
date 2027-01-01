;;; ewm-skk.el --- DDSKK as an input method for EWM text fields -*- lexical-binding: t -*-

;; Copyright (C) 2026 frenzieddoll
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Author: frenzieddoll
;; URL: https://codeberg.org/frenzieddoll/ewm-skk
;; Version: 0.2.3
;; Package-Requires: ((emacs "30.1"))
;; Keywords: i18n

;;; Commentary:

;; EWM serves client text fields through the surface buffer's
;; `input-method-function', as quail does in Emacs buffers.  DDSKK has
;; none: `japanese-skk' turns `skk-mode' on, which converts in commands
;; that edit the buffer, so EWM would commit the raw romaji.
;;
;; `ewm-skk-mode' gives a surface buffer in `japanese-skk' an
;; `input-method-function' that runs Emacs's own command loop on the key,
;; and on the keys that follow while a conversion (▽/▼) or a romaji
;; prefix is open (ewm-skk-loop.el).  DDSKK runs as in an Emacs buffer,
;; with the user's own key translation and settings.  Text DDSKK confirms
;; is committed at once, the rest shows as preedit.
;;
;; Mid-conversion, a key does what it does in an Emacs buffer as far as
;; the app can show it (ewm-skk-keys.el, docs/rewrite-plan.org): DDSKK's
;; keys run; a key that moves point out of the conversion drops it, one
;; that moves inside stays only where the field shows a cursor in its
;; preedit (an X client through ewm-xim, which this package tells where
;; point is); an `ewm-mode-map' command runs with the conversion kept;
;; any other key does nothing.
;;
;; The compositor applies a surface's `ewm-surface-emulate-keys' and
;; `ewm-mode-map' before any input method sees a key, so C-h emulating
;; Backspace would delete in the client, and C-h as the help prefix would
;; take the keyboard to Emacs.  While a conversion is open the surface's
;; own emulations are lifted, and so are the `ewm-mode-map' keys DDSKK
;; takes or the surface emulates.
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
;; can break it.  `ewm-skk-reset' puts everything back should a
;; conversion get stuck.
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
(require 'ewm-skk-adapter)
(require 'ewm-skk-keys)
(require 'ewm-skk-loop)

(defvar skk-mode)

(defconst ewm-skk--abort '(ewm-im-abort ewm-im--abort)
  "Events EWM queues when the field goes away mid-composition.
EWM's master names it `ewm-im-abort', its branch text-input-seam
`ewm-im--abort'.")

(defconst ewm-skk--leaving-events '(ewm-focus-change ewm-im--key)
  "Events, other than keys, that end a conversion: focus went elsewhere.")

(defvar-local ewm-skk--preedit ""
  "Text last shown as preedit for this surface buffer's field.")

(defvar-local ewm-skk--emulations nil
  "This surface's own `ewm-surface-emulate-keys', lifted while converting.")

(defvar ewm-skk--lifted nil
  "Surface buffer whose intercepted keys are lifted, else nil.")

(defvar ewm-skk--lifted-keys nil
  "`ewm-mode-map' keys the current or last lift took from the compositor.")

(defvar ewm-skk--restored-at nil
  "When the last lift ended, as a `float-time', else nil.")

(defconst ewm-skk--overshoot-time 1.0
  "Seconds after a lift ends that a lifted key may still come late.
The compositor takes the intercepts back in milliseconds; this is slack.")

(defvar ewm-skk--reading nil
  "Surface buffer this input method reads keys for, else nil.")

(defvar ewm-skk--surface-id nil
  "Surface id of the field `ewm-skk--reading' serves.")

(defvar ewm-skk--depth 0
  "Minibuffer depth when the input method started reading.")

(defvar ewm-skk--lent nil
  "Non-nil once DDSKK's minibuffer took the keyboard from the field.")

(defvar ewm-skk--hand-back nil
  "Field keys to type into the client after the session, newest first.")

(defvar ewm-skk--motion nil
  "Point before the motion key the command loop runs now, else nil.")

;;; Keys

(defun ewm-skk--key-use (key)
  "What KEY does mid-conversion in the current buffer, as `ewm-skk--use'.
`ewm-mode-map' is EWM's, not DDSKK's."
  (let ((ewm-skk-keys-other-maps
         (if (boundp 'ewm-mode-map) (list ewm-mode-map))))
    (ewm-skk--use key)))

(defun ewm-skk--emulated (key)
  "The key KEY emulates on this surface, when it is a single key, else nil."
  (cl-loop for (from . to) in ewm-skk--emulations
           when (and (stringp from) (stringp to)
                     (equal (key-parse from) (vector key)))
           return (let ((keys (key-parse to)))
                    (and (= (length keys) 1) (aref keys 0)))))

(defun ewm-skk--shows-cursor-p ()
  "Non-nil when the field shows a cursor inside its preedit.
An on-the-spot XIM field does, through ewm-xim; a Wayland field cannot
yet (EWM puts the preedit cursor at the end)."
  (and ewm-skk--surface-id
       (run-hook-with-args-until-success 'ewm-im-functions
                                         'ewm-xim-preedit-cursor nil
                                         ewm-skk--surface-id)))

;;; Emulations

(defun ewm-skk--send-intercepts ()
  "Tell the compositor which keys to intercept now."
  (when (bound-and-true-p ewm--module-mode)
    (ewm--send-intercept-keys)))

(defun ewm-skk--lift-emulations ()
  "Lift the current surface's intercepted keys while converting."
  (unless (eq ewm-skk--lifted (current-buffer))
    (setq ewm-skk--lifted (current-buffer))
    (setq ewm-skk--lifted-keys nil)
    (when (and (local-variable-p 'ewm-surface-emulate-keys)
               ewm-surface-emulate-keys)
      (setq ewm-skk--emulations ewm-surface-emulate-keys)
      (setq-local ewm-surface-emulate-keys nil))
    (ewm-skk--send-intercepts)))

(defun ewm-skk--restore-emulations ()
  "Give the surface the keys lifted from it back."
  (when-let* ((buf ewm-skk--lifted))
    (setq ewm-skk--lifted nil)
    (setq ewm-skk--restored-at (float-time))
    (when (buffer-live-p buf)
      (with-current-buffer buf
        (when ewm-skk--emulations
          (setq-local ewm-surface-emulate-keys ewm-skk--emulations)
          (setq ewm-skk--emulations nil))))
    (ewm-skk--send-intercepts)))

(defun ewm-skk--needs-p (event)
  "Non-nil when the converting surface wants EVENT from `ewm-mode-map'."
  (or (ewm-skk--emulated event)
      (ewm-skk--key-use event)))

(defun ewm-skk--mode-map-entries (entries)
  "ENTRIES of `ewm-mode-map' without those the converting surface needs."
  (if-let* ((buf ewm-skk--lifted)
            ((buffer-live-p buf)))
      (with-current-buffer buf
        (seq-remove (lambda (entry)
                      (when (ewm-skk--needs-p (car entry))
                        (cl-pushnew (car entry) ewm-skk--lifted-keys
                                    :test #'equal)
                        t))
                    entries))
    entries))

;;; The client

(defun ewm-skk--show (surface-id)
  "Show SURFACE-ID's client the current buffer's unconfirmed text.
Where the field shows a cursor in its preedit, the text says where point
is (ewm-xim's `ewm-xim-cursor')."
  (let ((text (ewm-skk--preedit-text)))
    (when (and (not (string-empty-p text)) (ewm-skk--shows-cursor-p))
      (put-text-property 0 1 'ewm-xim-cursor (ewm-skk--preedit-cursor) text))
    (unless (equal-including-properties text ewm-skk--preedit)
      (setq ewm-skk--preedit text)
      (ewm-im-preedit text surface-id))))

(defun ewm-skk--flush (surface-id)
  "Commit to SURFACE-ID what DDSKK confirmed, and show the rest.
Return non-nil when Return left a newline at the end of the confirmed
text: the key then goes to the client as a key instead."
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
  (ewm-skk--drop-conversion)
  (unless (string-empty-p ewm-skk--preedit)
    (setq ewm-skk--preedit "")
    (ewm-im-preedit "" surface-id)))

;;; The session

(defun ewm-skk--filter (event)
  "What the session does with queued EVENT, as `ewm-skk-loop-run' wants."
  (let ((key (if (memq (car-safe event) '(no-record t)) (cdr event) event)))
    (cond
     ((memq key ewm-skk--abort) 'abort)
     ;; An `ewm-mode-map' key: its command runs, as in an Emacs buffer.
     ((eq (car-safe event) t) (setq ewm-skk--motion nil) 'run)
     ((not (eq (car-safe event) 'no-record))
      (if (or (characterp event) (symbolp event)
              (memq (car-safe event) ewm-skk--leaving-events))
          ;; A key on an Emacs frame, or a focus change: the user went
          ;; elsewhere.
          'end
        ;; Help echo, a frame's focus, and the like: theirs after the session.
        'keep))
     (t (with-current-buffer ewm-skk--reading
          (pcase (ewm-skk--key-use key)
            ('run (setq ewm-skk--motion nil) 'run)
            ('motion (setq ewm-skk--motion (point)) 'run)))))))

(defun ewm-skk--after-command ()
  "After each command of the session: keep the field in step with DDSKK."
  (with-current-buffer ewm-skk--reading
    (let ((surface-id ewm-skk--surface-id)
          (before (prog1 ewm-skk--motion (setq ewm-skk--motion nil))))
      (when (ewm-skk--open-p)
        ;; First, before the client is shown anything (slow over XIM):
        ;; the compositor takes the list a moment later, and keys typed
        ;; fast behind this one would still be intercepted, overtaking
        ;; the rest.
        (ewm-skk--lift-emulations))
      (when (and before (ewm-skk--open-p))
        (cond ((not (ewm-skk--inside-p))
               ;; The app's cursor cannot leave the preedit with point.
               (ewm-skk--abandon surface-id))
              ((not (ewm-skk--shows-cursor-p))
               (goto-char before))))
      (when (and ewm-skk--lent (= (minibuffer-depth) ewm-skk--depth))
        ;; Back from DDSKK's minibuffer: an X client says nothing on
        ;; getting focus back, unlike a Wayland field.
        (setq ewm-skk--lent nil)
        (setq ewm-skk--preedit ""))
      (when (ewm-skk--flush surface-id)
        (let ((fed (ewm-skk-loop-fed)))
          (when (eq (car-safe fed) 'no-record)
            (push fed ewm-skk--hand-back)))))))

(defun ewm-skk--continue-p ()
  "Non-nil while the session goes on: a conversion is open."
  (with-current-buffer ewm-skk--reading
    (ewm-skk--open-p)))

(defun ewm-skk-input-method (key)
  "Run KEY, and the keys that follow while a conversion is open, in DDSKK.
The `input-method-function' of a surface buffer in `japanese-skk'.
What DDSKK confirms is committed as it goes, so the value is nil."
  (let ((buffer (current-buffer))
        (input-method-function nil)
        ;; This method shows its own preedit, with the pending romaji.
        (pre-redisplay-functions (remq 'ewm-im--preedit-sync
                                       pre-redisplay-functions))
        (ewm-skk--reading (current-buffer))
        (ewm-skk--surface-id ewm-surface-id)
        (ewm-skk--depth (minibuffer-depth))
        (ewm-skk--lent nil)
        (ewm-skk--hand-back nil)
        (ewm-skk--motion nil)
        (rest nil))
    (setq ewm-skk--preedit "")
    (unwind-protect
        (if (not (or (ewm-skk--text-p key) (ewm-skk--open-p)))
            (push (cons 'no-record key) ewm-skk--hand-back)
          (setq rest (ewm-skk-loop-run buffer key
                                       :filter #'ewm-skk--filter
                                       :after #'ewm-skk--after-command
                                       :continue #'ewm-skk--continue-p))
          (when (eq rest 'no-window)
            (message "ewm-skk: %s is in no window" (buffer-name buffer))
            (setq rest nil)
            (push (cons 'no-record key) ewm-skk--hand-back)))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer
          ;; Leaving the conversion, or the field going, drops it.
          (when (ewm-skk--open-p)
            (ewm-skk--abandon ewm-skk--surface-id))))
      (ewm-skk--restore-emulations)
      (setq unread-command-events
            (append (reverse ewm-skk--hand-back)
                    (ewm-skk--as-commands rest ewm-skk--surface-id)
                    unread-command-events)))
    nil))

(defun ewm-skk--overshot-p (key)
  "Non-nil when KEY is an `ewm-mode-map' key a lift let through to the field.
That is a key the lift took, coming while it lasts, or just after, before
the compositor has the list back.  Any other `ewm-mode-map' key the field
hands over did not come from the keyboard: an emulation the compositor
typed into an X client (C-k as S-<end> C-x), which XIM passes on.  It
belongs to the client."
  (and (boundp 'ewm-mode-map)
       (member key ewm-skk--lifted-keys)
       (or ewm-skk--lifted
           (and ewm-skk--restored-at
                (< (- (float-time) ewm-skk--restored-at)
                   ewm-skk--overshoot-time)))
       (ewm--event-entry key)
       t))

(defun ewm-skk--as-commands (events surface-id)
  "EVENTS, with the `ewm-mode-map' keys left over from a session as commands.
A key the session lifted but did not take, typed as the conversion
ended, does what it does when intercepted, not what the client makes of
it.  Order is kept: EWM types back only the keys before the command, so
the first text key behind it starts a composition on SURFACE-ID's field,
with the keys after that queued for it, as EWM queues keys that come
while one waits to start."
  (let ((command nil))
    (mapcar (lambda (event)
              (let ((key (and (eq (car-safe event) 'no-record) (cdr event))))
                (cond ((not key) event)
                      ((ewm-skk--overshot-p key)
                       (setq command 'after)
                       (cons t key))
                      ((and (eq command 'after) (ewm-im--text-p key))
                       (setq command 'composing)
                       (list 'ewm-im--key surface-id key))
                      (t event))))
            events)))

(defun ewm-skk--idle-command (orig event)
  "Call ORIG with compositor key EVENT, unless it is a lifted command key.
Around `ewm--handle-key'.  An `ewm-mode-map' key that comes from a field
ewm-skk serves, with nothing composing, just after a conversion that
lifted it, came late for it; it runs as the command it is when
intercepted.  Other such keys are the client's (`ewm-skk--overshot-p')."
  (let* ((key (ewm-im--event event))
         (buf (ewm--surface-buffer (alist-get 'surface_id event))))
    (if (and key (not ewm-im--composing) (not (ewm-im--pending-p))
             (not (ewm-im--text-p key))
             (buffer-live-p buf)
             (eq (buffer-local-value 'input-method-function buf)
                 #'ewm-skk-input-method)
             (ewm-skk--overshot-p key))
        (setq unread-command-events
              (nconc unread-command-events (list (cons t key))))
      (funcall orig event))))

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
  (when (and (buffer-live-p ewm-skk--reading)
             (= (minibuffer-depth) ewm-skk--depth))
    (setq ewm-skk--lent nil)
    (with-current-buffer ewm-skk--reading
      (setq ewm-skk--preedit "")
      (ewm-skk--show ewm-surface-id))))

(defun ewm-skk-reset ()
  "Put back everything ewm-skk changed for a conversion.
For a conversion that got stuck: end the session, give the surface its
emulations back and EWM its intercepts, and end the composition."
  (interactive)
  (ewm-skk-loop-reset)
  (setq ewm-skk--lent nil)
  (ewm-skk--restore-emulations)
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (when (and (bound-and-true-p ewm-surface-id) (ewm-skk--open-p))
        (ewm-skk--abandon ewm-surface-id))))
  (when (bound-and-true-p ewm-im--composing)
    (ewm-im-stop ewm-im--composing)))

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
        (advice-add 'ewm--handle-key :around #'ewm-skk--idle-command)
        (advice-add 'ewm--handle-text-input-activated :after
                    #'ewm-skk--field-back)
        (add-hook 'minibuffer-setup-hook #'ewm-skk--minibuffer-setup))
    (advice-remove 'skk-mode #'ewm-skk--sync-input-method)
    (advice-remove 'ewm--mode-map-entries #'ewm-skk--mode-map-entries)
    (advice-remove 'ewm-im-stop #'ewm-skk--hold-stop)
    (advice-remove 'ewm--handle-key #'ewm-skk--idle-command)
    (advice-remove 'ewm--handle-text-input-activated #'ewm-skk--field-back)
    (remove-hook 'minibuffer-setup-hook #'ewm-skk--minibuffer-setup))
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (if (and ewm-skk-mode current-input-method)
          (ewm-skk--on-activate)
        (ewm-skk--on-deactivate)))))

(provide 'ewm-skk)
;;; ewm-skk.el ends here
