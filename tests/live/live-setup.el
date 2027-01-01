;;; live-setup.el --- Emacs side of the live scenario test -*- lexical-binding: t; no-byte-compile: t -*-

;; Loaded by run-live.sh after init.el, in a test EWM session of its own
;; (server name ewm-live).  It
;;   - points DDSKK's private dictionary, its record and kkc's learning
;;     file at the run directory, so the test never writes the user's;
;;   - traces what the input methods send (ewm-im-commit, -preedit,
;;     -forward, XIM delivery) and the text-input events;
;;   - answers the runner (live-runner.py) through `live-rpc';
;;   - starts the runner once EWM, Xwayland and ewm-xim are up.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'ewm-im)
(require 'ewm-skk)
(require 'ewm-xim)

(defconst live--dir (file-name-directory (or load-file-name buffer-file-name)))
(defvar live-run-dir (file-name-as-directory
                      (or (getenv "LIVE_RUN_DIR")
                          (make-temp-file "ewm-live-" t))))

;;; Isolation

(defvar kkc-init-file-name)
(defvar kkc-init-file-flag)
(defvar kkc-lookup-cache)

(defconst live--skk-dir (expand-file-name "ddskk/" live-run-dir))
(defconst live--skk-jisyo (expand-file-name "jisyo" live--skk-dir))

(defun live--isolate-vars ()
  "Point every file DDSKK and kkc write, or learn from, into the run."
  (make-directory live--skk-dir t)
  (dolist (pair `((skk-user-directory . ,live--skk-dir)
                  (skk-jisyo . ,live--skk-jisyo)
                  (skk-backup-jisyo . ,(concat live--skk-jisyo ".bak"))
                  (skk-record-file . ,(expand-file-name "record" live--skk-dir))
                  (skk-study-file . ,(expand-file-name "study" live--skk-dir))
                  (skk-study-backup-file
                   . ,(expand-file-name "study.bak" live--skk-dir))
                  (skk-emacs-id-file . ,(expand-file-name "emacs-id" live--skk-dir))
                  ;; The user's own dictionary, searched first: it learns.
                  (skk-initial-search-jisyo . nil)
                  (kkc-init-file-name . ,(expand-file-name "kkcrc" live-run-dir))))
    (set-default (car pair) (cdr pair))))

(defun live--isolate ()
  "Keep DDSKK and kkc away from the user's files."
  (live--isolate-vars)
  ;; Again once DDSKK defines them, in case it was not loaded yet.
  (with-eval-after-load 'skk-vars (live--isolate-vars))
  (with-eval-after-load 'skk-study (live--isolate-vars))
  ;; DDSKK may have read the user's dictionary already.
  (live--reset-skk-jisyo))

(defun live--reset-skk-jisyo ()
  "Start over with an empty private dictionary."
  ;; DDSKK keeps the dictionary in " *FILE*" (`skk-get-jisyo-buffer'), and
  ;; learns into it: killed, it reads the file again.
  (dolist (buf (buffer-list))
    (when (member (buffer-name buf)
                  (list (concat " *" (file-name-nondirectory live--skk-jisyo) "*")
                        " *skk-jisyo*"))
      (with-current-buffer buf (set-buffer-modified-p nil))
      (let ((kill-buffer-query-functions nil)
            (kill-buffer-hook nil))
        (kill-buffer buf))))
  (with-temp-file live--skk-jisyo
    (insert ";; okuri-ari entries.\n;; okuri-nasi entries.\n")))

(defun live--reset-kkc ()
  "Forget what kkc learnt."
  (setq kkc-lookup-cache nil
        kkc-init-file-flag nil)
  (when (file-exists-p kkc-init-file-name)
    (delete-file kkc-init-file-name)))

;;; Trace

(defvar live--events nil "Trace events since the last mark, newest first.")
(defvar live--trace-file (expand-file-name "trace.log" live-run-dir))

(defun live--log (fmt &rest args)
  "Append FMT with ARGS to the trace file."
  (let ((coding-system-for-write 'utf-8)
        (line (concat (format-time-string "%H:%M:%S.%3N ")
                      (apply #'format fmt args) "\n")))
    (write-region line nil live--trace-file t 'silent)))

(defun live--event (kind &rest args)
  "Record trace event KIND with ARGS."
  (push (cons kind args) live--events)
  (live--log "%s %s" kind (mapconcat (lambda (a) (format "%S" a)) args " ")))

(defvar live--advices nil)

(defmacro live--advise (symbol how args &rest body)
  "Add advice HOW to SYMBOL, a lambda over ARGS running BODY."
  (declare (indent 3))
  `(let ((fn (lambda ,args ,@body)))
     (advice-add ',symbol ,how fn)
     (push (cons ',symbol fn) live--advices)))

(defun live--trace-on ()
  "Trace the relay and the input methods."
  (pcase-dolist (`(,sym . ,fn) live--advices) (advice-remove sym fn))
  (setq live--advices nil)
  (live--advise ewm-im-commit :before (text surface-id)
    (live--event 'commit text surface-id))
  (live--advise ewm-im-preedit :before (text surface-id)
    (live--event 'preedit text surface-id))
  (live--advise ewm-im-forward :before (event)
    (live--event 'forward (alist-get 'keysym event) (alist-get 'mods event)))
  (live--advise ewm-im-stop :before (surface-id)
    (live--event 'im-stop surface-id ewm-im--composing))
  (live--advise ewm--handle-key :before (event)
    (live--event 'key (alist-get 'keysym event) (alist-get 'utf8 event)
                 (alist-get 'mods event) (and (alist-get 'xim event) 'xim)))
  (live--advise ewm--handle-text-input-activated :before (&rest _)
    (live--event 'ti-activated))
  (live--advise ewm--handle-text-input-deactivated :before (&rest _)
    (live--event 'ti-deactivated))
  (live--advise ewm--handle-intercepted-command :before (event)
    (live--event 'intercepted event))
  (live--advise ewm-xim--deliver :around (orig op arg surface-id)
    (let ((ret (funcall orig op arg surface-id)))
      (live--event 'xim op (if (eq op 'forward) 'key arg) surface-id ret)
      ret))
  (live--advise ewm-xim--send :before (req _client)
    (live--event 'xim-send (eieio-object-class-name req)
                 (and (slot-exists-p req 'string) (slot-boundp req 'string)
                      (decode-coding-string (slot-value req 'string)
                                            'compound-text-with-extensions))))
  ;; What the echo area shows once DDSKK has listed its candidates.
  (live--advise skk-henkan-show-candidate-subr :around (orig &rest args)
    (prog1 (apply orig args)
      (live--event 'candidates (let ((m (current-message)))
                                 (and m (substring-no-properties m))))))
  (live--advise ewm-skk--abandon :before (&rest _)
    (live--event 'skk-abandon))
  (live--advise ewm-skk--hand-back :before (key field)
    (live--event 'skk-hand-back key field))
  ;; Where a key goes once queued: its input method, and DDSKK's command.
  (live--advise ewm-im--input :before (surface-id key)
    (let ((buf (ewm--surface-buffer surface-id)))
      (live--event 'im-input surface-id key
                   (and buf (buffer-local-value 'input-method-function buf))
                   (and buf (buffer-local-value 'current-input-method buf))
                   (and buf (boundp 'skk-latin-mode)
                        (buffer-local-value 'skk-latin-mode buf)))))
  ;; What the command loop does with each key of a conversion.
  (live--advise ewm-skk--filter :around (orig event)
    (let ((verdict (funcall orig event)))
      (live--event 'skk-key event verdict)
      verdict))
  (live--advise ewm-skk-loop-reset :before (&rest _)
    (live--event 'skk-session-end))
  (live--advise skk-latin-mode :before (&rest _)
    (live--event 'skk-latin-mode (buffer-name)))
  ;; When the emulations DDSKK needs are lifted, and what the compositor is
  ;; then told: an emulated C-g or C-h reaches the client without a trace.
  (live--advise ewm-skk--lift-emulations :after (&rest _)
    (live--event 'lift (buffer-name) (live--watched-emulations
                                      ewm-surface-emulate-keys)))
  (live--advise ewm-skk--restore-emulations :after (&rest _)
    (live--event 'restore (buffer-name) (live--watched-emulations
                                         ewm-surface-emulate-keys)))
  (live--advise ewm-intercept-keys-module :before (specs)
    (live--event 'intercepts (length specs) (live--emulated-specs specs)))
  (live--advise ewm-keyboard-capture-begin-module :before (reason)
    (live--event 'capture-begin reason ewm-im--composing))
  (live--advise ewm-keyboard-capture-end-module :before (token)
    (live--event 'capture-end token))
  (add-hook 'minibuffer-setup-hook #'live--mb-setup)
  (add-hook 'minibuffer-exit-hook #'live--mb-exit))

(defconst live--watched-keys '("C-g" "C-h")
  "Keys DDSKK reads mid-conversion that the user's emulations also take.")

(defun live--watched-emulations (table)
  "The entries of emulation TABLE for `live--watched-keys'."
  (cl-loop for (from . to) in table
           when (member from live--watched-keys) collect (cons from to)))

(defun live--emulated-specs (specs)
  "(KEY . SURFACE) for each emulation in intercept SPECS of a watched key."
  (cl-loop for spec across specs
           for dispatch = (plist-get spec :dispatch)
           when (and (eq (car-safe dispatch) 'emulate)
                     (member (plist-get spec :description) live--watched-keys))
           collect (cons (plist-get spec :description)
                         (plist-get spec :surface))))

(defun live--mb-setup () (live--event 'minibuffer-setup (minibuffer-depth)))
(defun live--mb-exit () (live--event 'minibuffer-exit (minibuffer-depth)))

;;; Messages

(defun live--messages-size ()
  (with-current-buffer (messages-buffer) (point-max)))

(defvar live--messages-mark 1)

(defun live--new-messages ()
  "Lines added to *Messages* since the last mark."
  (with-current-buffer (messages-buffer)
    (let ((from (min live--messages-mark (point-max))))
      (split-string (buffer-substring-no-properties from (point-max))
                    "\n" t))))

;;; Targets

(defconst live--ref-name "*imtest-ref*")

(defun live--ref-buffer ()
  (or (get-buffer live--ref-name)
      (with-current-buffer (get-buffer-create live--ref-name)
        ;; Not text-mode: the user's completion-at-point there (corfu,
        ;; ispell) has nothing to do with input methods and errs.
        (fundamental-mode)
        (current-buffer))))

(defun live--surface-buffer (title-re)
  "The surface buffer whose title matches TITLE-RE."
  (cl-find-if (lambda (buf)
                (and (buffer-local-value 'ewm-surface-id buf)
                     (string-match-p title-re
                                     (or (buffer-local-value 'ewm-surface-title buf)
                                         ""))))
              (buffer-list)))

(defun live--target-buffer (target)
  "The buffer of TARGET, an alist from the runner."
  (if (equal (alist-get 'kind target) "ref")
      (live--ref-buffer)
    (live--surface-buffer (alist-get 'title target))))

(defun live--show (buf)
  "Show BUF alone in the selected frame, so it gets the focus."
  (let ((frame (or (cl-find-if (lambda (f) (frame-visible-p f)) (frame-list))
                   (selected-frame))))
    (select-frame-set-input-focus frame)
    (with-selected-frame frame
      (delete-other-windows)
      (switch-to-buffer buf))))

(defun live--quit-minibuffers ()
  "Leave any minibuffer a failed run left open."
  (when (> (minibuffer-depth) 0)
    (live--event 'cleanup-minibuffer (minibuffer-depth))
    (run-at-time 0 nil #'abort-recursive-edit)))

(defun live--end-composition ()
  "End a composition a failed run left waiting for keys.
Its input method would otherwise take the next run's keys, the reset
key among them, and every run after it would fail too."
  (when ewm-im--composing
    (live--event 'cleanup-composing ewm-im--composing)
    (ewm-im-stop ewm-im--composing)))

(defun live--set-input-method (buf im)
  "Give BUF input method IM afresh, and nothing pending."
  (with-current-buffer buf
    (when (and (bound-and-true-p skk-mode)
               (bound-and-true-p skk-henkan-mode))
      (ignore-errors (skk-kakutei)))
    (when current-input-method (deactivate-input-method))
    (when (bound-and-true-p skk-mode) (skk-mode -1))
    (when (buffer-local-value 'ewm-surface-id buf)
      ;; The surface buffer is DDSKK's scratch space.
      (let ((inhibit-modification-hooks t)
            (after-change-functions nil))
        (erase-buffer)))
    (activate-input-method im)
    (when (fboundp 'ewm-im--refresh-auto-state)
      (ewm-im--refresh-auto-state))))

;;; State

(defun live--b (x) (if x t :false))
(defun live--s (x) (if (null x) :null (format "%s" x)))

(defvar my/ewm-simulation-keys)

(defun live--state (buf)
  "What the runner checks after a run in BUF."
  (let* ((sid (and buf (buffer-local-value 'ewm-surface-id buf)))
         (focused (and (fboundp 'ewm-get-focused-id)
                       (ignore-errors (ewm-get-focused-id)))))
    `((buffer . ,(live--s (and buf (buffer-name buf))))
      (surface . ,(or sid :null))
      (focused_id . ,(or focused :null))
      (selected . ,(live--b (and buf (eq (window-buffer (selected-window)) buf))))
      (client_active . ,(live--b ewm-im--client-active))
      (composing . ,(live--s ewm-im--composing))
      (minibuffer_depth . ,(minibuffer-depth))
      (lifted . ,(live--b ewm-skk--lifted))
      (xim_clients . ,(hash-table-count ewm-xim--clients))
      (xim_conn . ,(live--b ewm-xim--conn))
      ,@(when (buffer-live-p buf)
          (with-current-buffer buf
            `((input_method . ,(live--s current-input-method))
              (skk_mode . ,(live--b (bound-and-true-p skk-mode)))
              (henkan . ,(live--s (bound-and-true-p skk-henkan-mode)))
              (text . ,(buffer-substring-no-properties (point-min) (point-max)))
              (emulations_ok
               . ,(live--b (or (not sid)
                               (not (boundp 'my/ewm-simulation-keys))
                               (equal ewm-surface-emulate-keys
                                      my/ewm-simulation-keys))))))))))

(defun live--events-json ()
  (vconcat (mapcar (lambda (e) (format "%S" e)) (reverse live--events))))

;;; RPC

(defvar live--reply-file (expand-file-name "rpc-reply.json" live-run-dir))

(defun live--reply (value)
  (let ((coding-system-for-write 'utf-8))
    (with-temp-file live--reply-file
      (insert (json-serialize value))))
  t)

(defun live-rpc (name args-json)
  "Run the runner's request NAME with ARGS-JSON, reply in a file."
  (let ((args (json-parse-string args-json :object-type 'alist)))
    (condition-case err
        (live--reply (live--dispatch (intern name) args))
      (error (live--reply `((error . ,(format "%S" err))))))))

(defun live--dispatch (name args)
  (pcase name
    ('ready
     `((ready . ,(live--b (and (bound-and-true-p ewm--compositor-ready)
                               ewm-xim--conn
                               (getenv "DISPLAY")
                               (getenv "WAYLAND_DISPLAY"))))))
    ('find
     `((found . ,(live--b (live--target-buffer args)))))
    ('prepare
     ;; Show the target, give it the input method, and start a trace.
     (live--quit-minibuffers)
     (live--end-composition)
     (when (eq (alist-get 'reset_skk args) t) (live--reset-skk-jisyo))
     (when (eq (alist-get 'reset_kkc args) t) (live--reset-kkc))
     (let ((buf (live--target-buffer args)))
       (unless buf (error "No buffer for %S" args))
       (when (equal (alist-get 'kind args) "ref")
         (with-current-buffer buf (erase-buffer)))
       (live--show buf)
       (live--set-input-method buf (alist-get 'im args))
       (live--state buf)))
    ('force-end
     ;; ewm-skk holds `ewm-im-stop' while it believes DDSKK's minibuffer
     ;; has the field: let go of that belief, then abort.
     (live--event 'force-end ewm-im--composing (live--b ewm-skk--lent))
     (setq ewm-skk--lent nil)
     (live--end-composition)
     '((ok . t)))
    ('state
     (live--state (live--target-buffer args)))
    ('mark
     (setq live--events nil
           live--messages-mark (live--messages-size))
     (live--log "==== %s" (alist-get 'label args))
     '((ok . t)))
    ('collect
     (let ((buf (live--target-buffer args)))
       `((state . ,(live--state buf))
         (events . ,(live--events-json))
         (messages . ,(vconcat (live--new-messages))))))
    ('title
     (let ((buf (live--target-buffer args)))
       `((title . ,(live--s (and buf (buffer-local-value 'ewm-surface-title buf)))))))
    ('progress
     (let ((message-log-max nil))
       (message "%s" (alist-get 'text args)))
     '((ok . t)))
    ('finish
     (live--log "==== finished")
     (unless (getenv "LIVE_KEEP")
       (run-at-time 2 nil #'kill-emacs 0))
     '((ok . t)))
    (_ (error "Unknown request %s" name))))

;;; Start

(defvar live--runner nil)

(defun live--start-runner ()
  "Start live-runner.py once everything it drives is up."
  ;; Command-line -l and -f run before a daemon starts its server, so the
  ;; runner's emacsclient would find no server yet.
  (if (not (and (bound-and-true-p server-process)
                (process-live-p server-process)
                (bound-and-true-p ewm--compositor-ready)
                ewm-xim--conn
                (getenv "DISPLAY")
                (getenv "WAYLAND_DISPLAY")))
      (run-at-time 1 nil #'live--start-runner)
    ;; Again, now that the module has defined its functions: defining
    ;; them anew may have dropped the advice put on them at load.
    (live--trace-on)
    (live--log "==== starting the runner (server %s)" server-name)
    ;; A daemon names its server only as it starts it, after this file.
    (setenv "LIVE_SERVER" server-name)
    (setq live--runner
          (make-process
           :name "live-runner"
           :buffer (get-buffer-create " *live-runner*")
           ;; :stderr takes a buffer, not a file: redirect in a shell.
           :command (list "sh" "-c" "exec python3 \"$0\" 2>>\"$1\""
                          (expand-file-name "live-runner.py" live--dir)
                          (expand-file-name "runner.stderr" live-run-dir))
           :connection-type 'pipe
           :sentinel (lambda (proc event)
                       (live--log "==== runner %s" (string-trim event))
                       (unless (or (zerop (process-exit-status proc))
                                   (getenv "LIVE_KEEP"))
                         (message "live-runner failed: %s (see %s); quitting in 5 s"
                                  (string-trim event) live-run-dir)
                         (run-at-time 5 nil #'kill-emacs 1)))))))

;; Which EWM Lisp the session runs, next to the module's checkout.
(with-temp-buffer
  (insert (format "ewm lisp: %s\n" (locate-library "ewm-im")))
  (append-to-file (point-min) (point-max)
                  (expand-file-name "versions.txt" live-run-dir)))

(live--isolate)
(live--reset-kkc)
(live--trace-on)
(setenv "LIVE_RUN_DIR" live-run-dir)
(unless (getenv "LIVE_NO_RUNNER")
  (run-at-time 3 nil #'live--start-runner))

(provide 'live-setup)
;;; live-setup.el ends here
