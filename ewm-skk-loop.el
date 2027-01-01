;;; ewm-skk-loop.el --- Emacs's command loop, fed one key at a time -*- lexical-binding: t -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is part of ewm-skk.

;;; Commentary:

;; `ewm-skk-loop-run' runs Emacs's own command loop in a buffer, from a
;; first key, and gives it the next keys one at a time while the caller
;; says the session goes on.  DDSKK then runs as it does in an Emacs
;; buffer: `last-command', `this-command-keys', key translation, remaps,
;; pre/post-command-hook, the minibuffer and the keys a command reads
;; itself (the candidate list) are all Emacs's.
;;
;; The first key runs as a keyboard macro, and `post-command-hook' puts
;; the next key in `unread-command-events' (ddskk-bridge's
;; lisp/ddskk-engine-loop.el, 400c767).  Unlike there, Emacs here is the
;; user's own, so:
;;
;; - The command loop reads `unread-command-events' before a macro's
;;   keys.  The keys queued behind the first wait in the session instead,
;;   and go back to `unread-command-events' only while a command runs, for
;;   the keys it reads itself.
;; - The loop waits for the next key without setting
;;   `executing-kbd-macro', which the manual forbids: it lets processes
;;   run (`accept-process-output') until a key is queued.
;; - The command loop runs commands in the selected window's buffer, so
;;   the buffer must be shown in a window.
;; - The hooks and advice are there only while a session runs, and are
;;   taken away whatever happens (`ewm-skk-loop-reset').
;;
;; This file does not use EWM or DDSKK.

;;; Code:

(require 'cl-lib)

(cl-defstruct (ewm-skk-loop--session (:constructor ewm-skk-loop--make))
  buffer macro queue kept ran fed filter after continue aborted depth)

(defvar ewm-skk-loop--session nil
  "The running session, or nil.")

(defvar ewm-skk-loop-wait-function #'ewm-skk-loop--wait
  "Function that waits until a key is in `unread-command-events'.
It may return without one, which ends the session.")

(defun ewm-skk-loop--wait ()
  "Let processes run until an event is queued.
Keys meant for the session come from process output (EWM's events).  An
event of Emacs's own (a key on a frame, a focus change) is read, as
`kbd-macro-query' reads one mid-macro, and queued for the filter to judge.
Input that `read-event' does not give, a frame switch it puts back for
later, leaves it pending: then the wait goes on as when none is."
  (while (null unread-command-events)
    (let ((event (and (input-pending-p)
                      (let (executing-kbd-macro defining-kbd-macro)
                        (read-event nil nil 0)))))
      (if event
          (push event unread-command-events)
        (redisplay)
        (accept-process-output nil 0.5)))))

(defun ewm-skk-loop--in-macro-p (session)
  "Non-nil when the command loop runs SESSION's macro, after its first key."
  (and (ewm-skk-loop--session-ran session)
       (eq executing-kbd-macro (ewm-skk-loop--session-macro session))))

(defun ewm-skk-loop-fed ()
  "The event the session gave the command loop last, or nil."
  (and ewm-skk-loop--session
       (ewm-skk-loop--session-fed ewm-skk-loop--session)))

(defun ewm-skk-loop--take-unread (session)
  "Move the keys in `unread-command-events' behind SESSION's queue."
  (setf (ewm-skk-loop--session-queue session)
        (nconc (ewm-skk-loop--session-queue session) unread-command-events))
  (setq unread-command-events nil))

(defun ewm-skk-loop--before-command ()
  "Give the command about to run the queued keys, for those it reads."
  (when-let* ((s ewm-skk-loop--session))
    (setf (ewm-skk-loop--session-ran s) t)
    (setq unread-command-events
          (nconc (ewm-skk-loop--session-queue s) unread-command-events))
    (setf (ewm-skk-loop--session-queue s) nil)))

(defun ewm-skk-loop--abort (session)
  "Mark SESSION as ended, leaving any minibuffer it opened."
  (setf (ewm-skk-loop--session-aborted session) t)
  (when (> (minibuffer-depth) (ewm-skk-loop--session-depth session))
    (abort-recursive-edit)))

(defun ewm-skk-loop--next-key ()
  "After a command: report it, then queue the next key while the session goes on.
An error or quit here ends the session; it must not escape, or the command
loop would take this function off `post-command-hook'."
  (when-let* ((s ewm-skk-loop--session)
              ((ewm-skk-loop--in-macro-p s)))
    (condition-case err
        (ewm-skk-loop--feed s)
      (quit (ewm-skk-loop--abort s))
      (error (message "ewm-skk: %s" (error-message-string err))
             (ewm-skk-loop--abort s)))))

(defun ewm-skk-loop--feed (s)
  "Report the last command to session S, and queue its next key."
  (progn
    (funcall (ewm-skk-loop--session-after s))
    (ewm-skk-loop--take-unread s)
    (cl-loop
     while (and (not (ewm-skk-loop--session-aborted s))
                (funcall (ewm-skk-loop--session-continue s)))
     do (if-let* ((event (car (ewm-skk-loop--session-queue s))))
            (pcase (funcall (ewm-skk-loop--session-filter s) event)
              ('run
               (setf (ewm-skk-loop--session-fed s)
                     (pop (ewm-skk-loop--session-queue s)))
               (push (ewm-skk-loop--session-fed s) unread-command-events)
               (cl-return))
              ('abort
               (pop (ewm-skk-loop--session-queue s))
               (ewm-skk-loop--abort s))
              ('end (cl-return))
              ('keep (push (pop (ewm-skk-loop--session-queue s))
                           (ewm-skk-loop--session-kept s)))
              (_ (pop (ewm-skk-loop--session-queue s))))
          (funcall ewm-skk-loop-wait-function)
          (ewm-skk-loop--take-unread s)
          (unless (ewm-skk-loop--session-queue s)
            ;; Nothing came: the session ends with the macro.
            (cl-return))))))

(defun ewm-skk-loop--command-execute (orig &rest args)
  "Call ORIG with ARGS; in a session an error or quit ends only the command."
  (if ewm-skk-loop--session
      (condition-case err
          (apply orig args)
        (quit nil)
        (error (message "%s" (error-message-string err))))
    (apply orig args)))

(defun ewm-skk-loop--read (orig &rest args)
  "Call ORIG with ARGS, in a session once a key is queued.
Inside the macro, reading with nothing queued would end it."
  (when (and ewm-skk-loop--session (null unread-command-events)
             (ewm-skk-loop--in-macro-p ewm-skk-loop--session))
    (let ((s ewm-skk-loop--session))
      (if (ewm-skk-loop--session-queue s)
          (ewm-skk-loop--before-command)
        (funcall ewm-skk-loop-wait-function))))
  (apply orig args))

(defun ewm-skk-loop--minibuffer (orig &rest args)
  "Call ORIG with ARGS, reading the user's keys rather than the macro's.
In a session the minibuffer (DDSKK registering a word) would otherwise
end with the macro, taking what it has so far.  As `kbd-macro-query'
does, the macro is put aside while the user edits; keys queued for the
session reach the minibuffer through `unread-command-events'."
  (if (and ewm-skk-loop--session
           (ewm-skk-loop--in-macro-p ewm-skk-loop--session))
      (let (executing-kbd-macro defining-kbd-macro)
        (ewm-skk-loop--before-command)
        (apply orig args))
    (apply orig args)))

(defun ewm-skk-loop--message (orig &rest args)
  "Call ORIG with ARGS, shown in the echo area in a session's macro too.
Emacs shows no message while a keyboard macro runs, and DDSKK lists its
candidates with `message'."
  (if (and ewm-skk-loop--session
           (ewm-skk-loop--in-macro-p ewm-skk-loop--session))
      (let (executing-kbd-macro)
        (apply orig args))
    (apply orig args)))

(defconst ewm-skk-loop--read-functions
  '(read-event read-char read-char-exclusive read-key)
  "Functions that read a key, which a session makes wait.")

(defun ewm-skk-loop--install (on)
  "Add the session's hooks and advice when ON, else take them away."
  (if on
      (progn
        (add-hook 'pre-command-hook #'ewm-skk-loop--before-command)
        ;; Last, so that DDSKK's own hook has run.
        (add-hook 'post-command-hook #'ewm-skk-loop--next-key 100)
        (advice-add 'command-execute :around #'ewm-skk-loop--command-execute)
        (advice-add 'read-from-minibuffer :around #'ewm-skk-loop--minibuffer)
        (advice-add 'message :around #'ewm-skk-loop--message)
        (dolist (f ewm-skk-loop--read-functions)
          (advice-add f :around #'ewm-skk-loop--read)))
    (remove-hook 'pre-command-hook #'ewm-skk-loop--before-command)
    (remove-hook 'post-command-hook #'ewm-skk-loop--next-key)
    (advice-remove 'command-execute #'ewm-skk-loop--command-execute)
    (advice-remove 'read-from-minibuffer #'ewm-skk-loop--minibuffer)
    (advice-remove 'message #'ewm-skk-loop--message)
    (dolist (f ewm-skk-loop--read-functions)
      (advice-remove f #'ewm-skk-loop--read))))

(defun ewm-skk-loop-reset ()
  "Take away the session's hooks and advice, and forget it."
  (ewm-skk-loop--install nil)
  (setq ewm-skk-loop--session nil))

(defun ewm-skk-loop-running-p ()
  "Non-nil while a session runs."
  (and ewm-skk-loop--session t))

(cl-defun ewm-skk-loop-run (buffer key &key filter after continue)
  "Run Emacs's command loop in BUFFER from KEY, then on while CONTINUE says.
FILTER is called with each queued event before the loop gets it, and says
`run' (give it to the loop), `abort' (drop it and end the session), `end'
\(end the session, keeping it queued), `keep' (set it aside for after the
session) or anything else (drop it).  AFTER
is called after each command, CONTINUE before each key.
Return the events left queued, oldest first, for the caller to put back;
or `no-window' when BUFFER is in no window, having run nothing."
  (cond
   (ewm-skk-loop--session (error "ewm-skk: a session is already running"))
   ((not (get-buffer-window buffer t)) 'no-window)
   (t
    (let* ((window (if (eq (window-buffer (selected-window)) buffer)
                       (selected-window)
                     (get-buffer-window buffer t)))
           (session (ewm-skk-loop--make
                     :buffer buffer :macro (vector key)
                     :queue (prog1 unread-command-events
                              (setq unread-command-events nil))
                     :filter filter :after after :continue continue
                     :depth (minibuffer-depth))))
      (unwind-protect
          (progn
            (setq ewm-skk-loop--session session)
            (ewm-skk-loop--install t)
            (with-selected-window window
              (condition-case err
                  (execute-kbd-macro (ewm-skk-loop--session-macro session))
                (quit nil)
                (error (message "ewm-skk: %s" (error-message-string err))))))
        (ewm-skk-loop-reset)
        (ewm-skk-loop--take-unread session))
      (append (reverse (ewm-skk-loop--session-kept session))
              (ewm-skk-loop--session-queue session))))))

(provide 'ewm-skk-loop)
;;; ewm-skk-loop.el ends here
