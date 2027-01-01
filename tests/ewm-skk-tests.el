;;; ewm-skk-tests.el --- ERT tests for DDSKK in EWM text fields -*- lexical-binding: t; no-byte-compile: t -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Drives the real DDSKK through EWM's own relay (`ewm-im-key', then
;; `ewm-im--compose' as the command loop would), with a small fixture
;; dictionary, and records what reaches the client.  Each test hands over
;; whole key sequences: batch Emacs cannot wait for a key mid-conversion,
;; so running out of keys there is an error, unless a test says otherwise.
;;
;; EWM_DIR names an EWM source tree, whose tests/ewm-test-stubs.el stands
;; in for the compositor module.  ddskk and ccc come from
;; EWM_TEST_LOAD_PATH (colon separated) or `package-activate-all':
;;   EWM_DIR=~/src/ewm emacs -Q -batch -L . -l tests/ewm-skk-tests.el \
;;         -f ert-run-tests-batch-and-exit </dev/null

;;; Code:

(require 'cl-lib)
(require 'ert)

(load (expand-file-name "tests/ewm-test-stubs"
                        (or (getenv "EWM_DIR") (error "Set EWM_DIR to an EWM tree")))
      nil t)

(defconst ewm-skk-tests--dir
  (file-name-directory (or load-file-name buffer-file-name)))

(dolist (dir (split-string (or (getenv "EWM_TEST_LOAD_PATH") "") ":" t))
  (add-to-list 'load-path (expand-file-name dir)))
(unless (locate-library "skk")
  (require 'package)
  (package-activate-all))

;; Keep the user's SKK setup and dictionaries out of the suite.
(defvar ewm-skk-tests--home (make-temp-file "ewm-skk-tests" t))
(setq skk-user-directory ewm-skk-tests--home
      skk-init-file (expand-file-name "init" ewm-skk-tests--home)
      skk-jisyo (expand-file-name "jisyo" ewm-skk-tests--home)
      skk-jisyo-code 'utf-8
      skk-backup-jisyo (expand-file-name "jisyo.bak" ewm-skk-tests--home)
      skk-record-file (expand-file-name "record" ewm-skk-tests--home)
      skk-large-jisyo nil
      skk-cdb-large-jisyo nil
      skk-server-host nil
      skk-use-color-cursor nil
      skk-show-mode-show nil
      skk-egg-like-newline nil
      skk-search-prog-list
      `((skk-search-jisyo-file
         '(,(expand-file-name "fixtures/skk-jisyo" ewm-skk-tests--dir) . utf-8)
         0)))

(defconst ewm-skk-tests--have-skk
  (ignore-errors
    (require 'ccc nil t)
    (load "ddskk-autoloads" t t)
    (require 'skk)
    (require 'skk-leim)
    t))

(defvar ewm-skk-tests--focused-id nil)
(defvar ewm-skk-tests--sent nil
  "What reached the client, newest first: (commit . TEXT), (preedit . TEXT)
or (key . KEYCODE).")

(defun ewm-im-commit-module (text _surface-id)
  (push (cons 'commit text) ewm-skk-tests--sent))
(defun ewm-im-preedit-module (text _surface-id)
  (push (cons 'preedit text) ewm-skk-tests--sent))
(defun ewm-im-forward-module (_surface-id keycode &rest _mods)
  (push (cons 'key keycode) ewm-skk-tests--sent))
(defun ewm-get-focused-id () ewm-skk-tests--focused-id)
(defvar ewm-skk-tests--intercepts nil "Key descriptions sent to intercept, newest first.")
(defun ewm-intercept-keys-module (specs)
  (push (mapcar (lambda (spec) (plist-get spec :description)) specs)
        ewm-skk-tests--intercepts))

(require 'ewm-skk)

(defvar ewm-skk-tests--on-starve nil
  "Function run when DDSKK waits for a key and none is queued, else an error.")

(defvar ewm-skk-tests--starved nil
  "Non-nil once the session waited for a key and none came.")

(defun ewm-skk-tests--wait ()
  "Stand in for the wait for the next key: batch Emacs has none to wait for."
  (if ewm-skk-tests--on-starve
      (funcall ewm-skk-tests--on-starve)
    (setq ewm-skk-tests--starved t)))

(defmacro ewm-skk-tests--with-surface (&rest body)
  "Run BODY with `ewm-skk-mode' on and surface 10 in DDSKK as `surface'."
  (declare (indent 0) (debug t))
  `(progn
     (skip-unless ewm-skk-tests--have-skk)
     (let ((ewm--surfaces (make-hash-table))
           (ewm-skk-tests--sent nil)
           (ewm-skk-tests--focused-id 10)
           (ewm-skk-tests--on-starve nil)
           (ewm-skk-tests--starved nil)
           (ewm-skk-loop-wait-function #'ewm-skk-tests--wait)
           (ewm-im--raw nil)
           (ewm-im--composing nil)
           (ewm-im--client-active t)
           (ewm-im-functions nil)
           (unread-command-events nil)
           (inhibit-message t)
           (surface (generate-new-buffer " *ewm-skk-surface*")))
       (unwind-protect
           (cl-letf* ((read-event (symbol-function 'read-event))
                      ((symbol-function 'read-event)
                       (lambda (&rest args)
                         (unless unread-command-events
                           (if ewm-skk-tests--on-starve
                               (funcall ewm-skk-tests--on-starve)
                             (error "DDSKK waits for a key, and none is left")))
                         (apply read-event args))))
             (ewm-skk-mode 1)
             (puthash 10 surface ewm--surfaces)
             ;; The command loop runs commands in the selected window.
             (set-window-buffer (selected-window) surface)
             (with-current-buffer surface
               (ewm-surface-mode)
               (setq ewm-surface-id 10)
               (activate-input-method "japanese-skk"))
             ,@body)
         (ewm-skk-mode -1)
         (ewm-skk-loop-reset)
         (set-window-buffer (selected-window) (get-scratch-buffer-create))
         (kill-buffer surface)))))

(defconst ewm-skk-tests--keysyms
  '((backspace . (#xff08 . 22)) (return . (#xff0d . 36)) (left . (#xff51 . 113))
    (tab . (#xff09 . 23)) (home . (#xff50 . 110)))
  "Keysym and keycode of the function keys the suite presses.")

(defun ewm-skk-tests--event (key)
  "Compositor event on surface 10 for KEY: a character, C-x style or a symbol."
  (cond
   ((symbolp key)
    (let ((sym (alist-get key ewm-skk-tests--keysyms)))
      `((surface_id . 10) (keycode . ,(cdr sym)) (keysym . ,(car sym)))))
   ((< key ?\s)
    `((surface_id . 10) (keycode . 99) (utf8 . ,(string (+ key ?`)))
      (mods control)))
   (t `((surface_id . 10) (keycode . 1) (utf8 . ,(string key))))))

(defun ewm-skk-tests--type (&rest keys)
  "Press KEYS, strings standing for their characters, then run what queued.
They all arrive before the command loop runs the first, as a burst does."
  (dolist (k keys)
    (if (eq (car-safe k) :command)
        ;; An `ewm-mode-map' key the compositor intercepted as a command.
        (ewm--handle-intercepted-command `((key . ,(cadr k))))
      (dolist (c (if (stringp k) (string-to-list k) (list k)))
        (ewm-im-key (ewm-skk-tests--event c)))))
  (while (eq (car-safe (car unread-command-events)) 'ewm-im--key)
    (let ((last-input-event (pop unread-command-events)))
      (ewm-im--compose))))

(defun ewm-skk-tests--of (kind)
  "What of KIND reached the client, in order."
  (mapcar #'cdr (seq-filter (lambda (s) (eq (car s) kind))
                            (reverse ewm-skk-tests--sent))))

(defun ewm-skk-tests--preedit ()
  "What the client shows as preedit now."
  ;; A commit clears the preedit.
  (let ((last (seq-find (lambda (s) (memq (car s) '(commit preedit)))
                        ewm-skk-tests--sent)))
    (if (eq (car last) 'preedit) (cdr last) "")))

(defun ewm-skk-tests--clean (surface)
  "Non-nil when nothing is left over for the command loop or SURFACE."
  (and (null unread-command-events)
       (null ewm-im--raw)
       (not ewm-skk-tests--starved)
       (not (ewm-skk-loop-running-p))
       (null ewm-skk--lifted)
       (with-current-buffer surface
         (and (not (ewm-skk--open-p)) (= (point-min) (point-max))))))

(ert-deftest ewm-skk-tests/is-the-input-method ()
  "`japanese-skk' in a surface buffer gets this package's input method."
  (ewm-skk-tests--with-surface
    (with-current-buffer surface
      (should (eq input-method-function #'ewm-skk-input-method))
      (deactivate-input-method)
      (should-not (eq input-method-function #'ewm-skk-input-method)))))

(ert-deftest ewm-skk-tests/romaji-commits-kana-once ()
  "`k' shows as preedit, `a' commits one か."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--type "ka")
    (should (equal (ewm-skk-tests--of 'preedit) '("k")))
    (should (equal (ewm-skk-tests--of 'commit) '("か")))
    (should (equal (ewm-skk-tests--preedit) ""))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/conversion-is-preedit-until-confirmed ()
  "▽にほん → ▼日本 → C-j commits 日本 only, without marks or newline."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--type "Nihonn " ?\C-j)
    (should (equal (ewm-skk-tests--of 'preedit)
                   '("▽n" "▽に" "▽にh" "▽にほ" "▽にほn" "▽にほん" "▼日本")))
    (should (equal (ewm-skk-tests--of 'commit) '("日本")))
    (should (equal (ewm-skk-tests--preedit) ""))
    (should-not (ewm-skk-tests--of 'key))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/typing-on-confirms-the-candidate ()
  "A kana after ▼ confirms the candidate first, as in Emacs."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--type "Nihonn " "ga")
    (should (equal (ewm-skk-tests--of 'commit) '("日本" "が")))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/text-before-a-new-conversion-commits ()
  "Confirmed kana is committed before a later conversion shows."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--type "ka" "Nihonn " ?\C-j)
    (should (equal (seq-take (reverse ewm-skk-tests--sent) 3)
                   '((preedit . "k") (commit . "か") (preedit . "▽n"))))
    (should (equal (ewm-skk-tests--of 'commit) '("か" "日本")))))

(ert-deftest ewm-skk-tests/previous-candidate ()
  "`x' in ▼ steps back to the previous candidate."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--type "Kanji  x" ?\C-j)
    (should (equal (last (ewm-skk-tests--of 'preedit) 3)
                   '("▼漢字" "▼感じ" "▼漢字")))
    (should (equal (ewm-skk-tests--of 'commit) '("漢字")))))

(ert-deftest ewm-skk-tests/candidate-list-reads-the-next-keys ()
  "Keys behind the key opening the candidate list are read by it."
  (ewm-skk-tests--with-surface
    ;; The fifth space lists 合 会 逢 under a s d; s picks 会.
    (ewm-skk-tests--type "Ai     s")
    (should (equal (ewm-skk-tests--of 'commit) '("会")))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/okurigana ()
  "KaKu converts with okurigana and commits 書く."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--type "KaKu" ?\C-j)
    (should (member "▼書く" (ewm-skk-tests--of 'preedit)))
    (should (equal (ewm-skk-tests--of 'commit) '("書く")))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/quit-steps-back-then-cancels ()
  "C-g takes ▼ back to ▽, then drops the reading; nothing reaches the client."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--type "Nihonn " ?\C-g ?\C-g)
    (should (equal (last (ewm-skk-tests--of 'preedit) 3)
                   '("▼日本" "▽にほん" "")))
    (should-not (ewm-skk-tests--of 'commit))
    (should-not (ewm-skk-tests--of 'key))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/backspace-edits-the-reading ()
  "Backspace edits a pending reading, and reaches the client otherwise."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--type "Kak" 'backspace 'backspace ?\C-g 'backspace)
    (should (equal (last (ewm-skk-tests--of 'preedit) 3) '("▽か" "▽" "")))
    (should (equal (ewm-skk-tests--of 'key) '(22)))
    (should-not (ewm-skk-tests--of 'commit))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/return-confirms-then-types-return ()
  "Return in ▼ commits the candidate and reaches the client as Return."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--type "Nihonn " 'return)
    (should (equal (ewm-skk-tests--of 'commit) '("日本")))
    (should (equal (ewm-skk-tests--of 'key) '(36)))
    (should (ewm-skk-tests--clean surface))
    ;; With nothing composing it is just Return.
    (ewm-skk-tests--type 'return)
    (should (equal (ewm-skk-tests--of 'key) '(36 36)))
    (should (equal (ewm-skk-tests--of 'commit) '("日本")))))

(ert-deftest ewm-skk-tests/egg-like-newline-only-confirms ()
  "With `skk-egg-like-newline', Return in ▼ confirms without a Return."
  (ewm-skk-tests--with-surface
    (let ((skk-egg-like-newline t))
      (ewm-skk-tests--type "Nihonn " 'return))
    (should (equal (ewm-skk-tests--of 'commit) '("日本")))
    (should-not (ewm-skk-tests--of 'key))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/newline-and-indent-acts-as-newline ()
  "Return bound to `newline-and-indent' confirms like `newline' does."
  (ewm-skk-tests--with-surface
    (with-current-buffer surface
      (use-local-map (let ((map (make-sparse-keymap)))
                       (set-keymap-parent map (current-local-map))
                       (keymap-set map "RET" #'newline-and-indent)
                       map)))
    (ewm-skk-tests--type "Nihonn " 'return)
    (should (equal (ewm-skk-tests--of 'commit) '("日本")))
    (should (equal (ewm-skk-tests--of 'key) '(36)))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/other-keys-do-nothing-mid-conversion ()
  "A key DDSKK has no use for does nothing mid-conversion, as the global
keys the app cannot show do; the conversion stays open."
  (ewm-skk-tests--with-surface
    ;; Tab is DDSKK's (completion), so not one of these.
    (ewm-skk-tests--type "Nihonn " ?\C-l ?\C-x ?\C-j)
    (should (equal (ewm-skk-tests--of 'commit) '("日本")))
    (should-not (ewm-skk-tests--of 'key))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/moving-inside-the-conversion-does-nothing ()
  "Left in ▽ moves point in an Emacs buffer; the field shows no cursor in
its preedit, so point stays at the end and typing goes on there."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--type "Nihonn" 'left ?\C-b "ka" ?\C-j)
    (should (equal (ewm-skk-tests--of 'commit) '("にほんか")))
    (should-not (ewm-skk-tests--of 'key))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/moving-inside-where-the-field-shows-a-cursor ()
  "Where the field shows a cursor in its preedit (XIM on the spot), a move
inside the conversion stays, the preedit says where point is, and typing
goes on there, as in an Emacs buffer."
  (ewm-skk-tests--with-surface
    (let* ((cursors nil)
           (ewm-im-functions
            (list (lambda (op text _surface-id)
                    (pcase op
                      ('ewm-xim-preedit-cursor t)
                      ('preedit
                       (push (cons (substring-no-properties text)
                                   (and (not (string-empty-p text))
                                        (get-text-property 0 'ewm-xim-cursor text)))
                             cursors)
                       nil))))))
      (ewm-skk-tests--type "Nihonn" 'left "ka" ?\C-j)
      (should (equal (seq-take cursors 4)
                     '(("▽にほかん" . 4) ("▽にほkん" . 4) ("▽にほん" . 3) ("▽にほん" . 4)))))
    (should (equal (ewm-skk-tests--of 'commit) '("にほかん")))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/leaving-the-conversion-drops-it ()
  "A move out of the conversion (C-a, Home) drops it, since the app's
cursor cannot follow point; nothing is committed or typed."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--type "Nihon" ?\C-a)
    (should-not (ewm-skk-tests--of 'commit))
    (should (equal (ewm-skk-tests--preedit) ""))
    (should (ewm-skk-tests--clean surface))
    (ewm-skk-tests--type "Kanji " 'home "ka")
    (should (equal (ewm-skk-tests--of 'commit) '("か")))
    (should-not (ewm-skk-tests--of 'key))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/keys-typed-while-waiting-reach-the-client ()
  "A key the field sends while DDSKK waits for one is still the field's.
At typing speed it arrives during the wait, not queued before it."
  (ewm-skk-tests--with-surface
    (let ((ewm-skk-tests--on-starve
           (lambda ()
             (setq ewm-skk-tests--on-starve nil)
             (ewm-im-key (ewm-skk-tests--event 'return)))))
      (ewm-skk-tests--type "Nihonn "))
    (should (equal (ewm-skk-tests--of 'commit) '("日本")))
    (should (equal (ewm-skk-tests--of 'key) '(36)))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/shortcuts-pass-when-idle ()
  "Control keys reach the client when nothing is composing."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--type ?\C-c)
    (should (equal (ewm-skk-tests--of 'key) '(99)))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/keys-after-the-conversion-start-anew ()
  "Keys behind a confirmed conversion compose on their own."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--type "Nihonn " 'return "ka")
    (should (equal (ewm-skk-tests--of 'commit) '("日本" "か")))
    (should (equal (ewm-skk-tests--of 'key) '(36)))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/field-going-away-drops-the-conversion ()
  "A field going away mid-conversion drops the reading, committing nothing."
  (ewm-skk-tests--with-surface
    (let ((ewm-skk-tests--on-starve #'ewm--handle-text-input-deactivated))
      (ewm-skk-tests--type "Nihon"))
    (should-not (ewm-skk-tests--of 'commit))
    (should (equal (ewm-skk-tests--preedit) ""))
    (should (ewm-skk-tests--clean surface))
    (ewm--handle-text-input-activated)
    (ewm-skk-tests--type "a")
    (should (equal (ewm-skk-tests--of 'commit) '("あ")))))

(ert-deftest ewm-skk-tests/mode-off-leaves-keys-alone ()
  "With `ewm-skk-mode' off DDSKK goes back to its own `input-method-function'."
  (ewm-skk-tests--with-surface
    (ewm-skk-mode -1)
    (with-current-buffer surface
      (should-not (eq input-method-function #'ewm-skk-input-method)))
    (ewm-skk-mode 1)
    (with-current-buffer surface
      (should (eq input-method-function #'ewm-skk-input-method)))))

;;; DDSKK turned on as `skk-mode'

(ert-deftest ewm-skk-tests/bare-skk-mode-is-the-input-method ()
  "`skk-mode' on its own (C-x j) turns the input method on and off with it."
  (ewm-skk-tests--with-surface
    (with-current-buffer surface
      (deactivate-input-method)
      (should-not skk-mode)
      (skk-mode 1)
      (should (equal current-input-method "japanese-skk"))
      (should (eq input-method-function #'ewm-skk-input-method)))
    (ewm-skk-tests--type "ka")
    (should (equal (ewm-skk-tests--of 'commit) '("か")))
    (with-current-buffer surface
      (skk-mode -1)
      (should-not current-input-method)
      (should-not (eq input-method-function #'ewm-skk-input-method)))))

;;; The user's emulations and `ewm-mode-map' keys

(defmacro ewm-skk-tests--emulating (&rest body)
  "Run BODY with the surface emulating Emacs keys, and EWM running."
  (declare (indent 0) (debug t))
  `(let ((ewm--module-mode t)
         (ewm-skk-tests--intercepts nil)
         (ewm-mode-map (copy-keymap ewm-mode-map)))
     (with-current-buffer surface
       (setq-local ewm-surface-emulate-keys
                   '(("C-m" . "<return>") ("C-g" . "<escape>")
                     ("C-h" . "<backspace>") ("C-f" . "<right>"))))
     ,@body))

(ert-deftest ewm-skk-tests/emulations-are-lifted-while-converting ()
  "A conversion lifts the surface's emulations, and gives them back after."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--emulating
      (ewm-skk-tests--type "Nihonn " ?\C-j)
      (should (equal (ewm-skk-tests--of 'commit) '("日本")))
      ;; Lifted for the conversion, then restored: two resends.
      (should (= (length ewm-skk-tests--intercepts) 2))
      ;; C-h goes from the emulations and from `ewm-mode-map' alike.
      (should-not (member "C-h" (cadr ewm-skk-tests--intercepts)))
      (should (member "C-h" (car ewm-skk-tests--intercepts)))
      (should-not (member "C-f" (cadr ewm-skk-tests--intercepts)))
      (should (member "C-f" (car ewm-skk-tests--intercepts)))
      (with-current-buffer surface
        (should (assoc "C-h" ewm-surface-emulate-keys))))))

(ert-deftest ewm-skk-tests/translated-backspace-edits-the-reading ()
  "C-h, which the surface emulates as Backspace, comes lifted while
converting and then does what it does in an Emacs buffer: there the user
translates it to DEL."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--emulating
      (let ((key-translation-map (make-sparse-keymap)))
        (keymap-set key-translation-map "C-h" "DEL")
        (ewm-skk-tests--type "Kak" ?\C-h "i" ?\C-j))
      (should (equal (last (ewm-skk-tests--of 'preedit) 3) '("▽かk" "▽か" "▽かい")))
      (should (equal (ewm-skk-tests--of 'commit) '("かい")))
      (should-not (ewm-skk-tests--of 'key))
      (should (ewm-skk-tests--clean surface)))))

(ert-deftest ewm-skk-tests/command-key-confirms-in-the-conversion ()
  "C-j bound in `ewm-mode-map' reaches DDSKK mid-conversion and confirms."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--type "Nihonn " '(:command "C-j"))
    (should (equal (ewm-skk-tests--of 'commit) '("日本")))
    (should-not (ewm-skk-tests--of 'key))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/command-keys-run-mid-conversion ()
  "An `ewm-mode-map' command runs mid-conversion and leaves it open, as a
command does in an Emacs buffer."
  (ewm-skk-tests--with-surface
    (let ((ran nil))
      (with-current-buffer surface
        (use-local-map (let ((map (make-sparse-keymap)))
                         (set-keymap-parent map (current-local-map))
                         (keymap-set map "s-x" (lambda () (interactive)
                                                 (push (buffer-name) ran)))
                         map)))
      (ewm-skk-tests--type "Nihonn " '(:command "s-x") ?\C-j "ka")
      (should (equal ran (list (buffer-name surface)))))
    (should (equal (ewm-skk-tests--of 'commit) '("日本" "か")))
    (should-not (ewm-skk-tests--of 'key))
    (should (ewm-skk-tests--clean surface))))

;;; Keys EWM would take first, and DDSKK's minibuffer

(ert-deftest ewm-skk-tests/mode-map-keys-are-lifted-while-converting ()
  "`ewm-mode-map' keys DDSKK binds, or the surface emulates, go only while
a conversion is open."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--emulating
      (keymap-set ewm-mode-map "C-h" help-map)
      (keymap-set ewm-mode-map "C-j" #'skk-kakutei)
      (keymap-set ewm-mode-map "s-x" #'forward-char)
      (let ((key-translation-map (make-sparse-keymap)))
        (keymap-set key-translation-map "C-h" "DEL")
        (ewm-skk-tests--type "Nihon" ?\C-h ?\C-j))
      (should (equal (ewm-skk-tests--of 'commit) '("にほ")))
      (let ((lifted (cadr ewm-skk-tests--intercepts))
            (restored (car ewm-skk-tests--intercepts)))
        (should (member "s-x" lifted))
        (should-not (member "C-h" lifted))
        (should-not (member "C-j" lifted))
        (should (member "C-h" restored))
        (should (member "C-j" restored))))))

(ert-deftest ewm-skk-tests/keys-are-lifted-before-the-client-is-shown ()
  "The lift goes to the compositor as soon as a key opens a conversion,
before the client is shown it, so keys typed fast behind come lifted too."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--emulating
      (keymap-set ewm-mode-map "C-j" #'skk-kakutei)
      (let ((at-first-preedit nil))
        (cl-letf* ((preedit (symbol-function 'ewm-im-preedit-module))
                   ((symbol-function 'ewm-im-preedit-module)
                    (lambda (text surface-id)
                      (unless at-first-preedit
                        (setq at-first-preedit (length ewm-skk-tests--intercepts)))
                      (funcall preedit text surface-id))))
          (ewm-skk-tests--type "N" ?\C-j))
        (should (eql at-first-preedit 1))
        (should-not (member "C-j" (cadr ewm-skk-tests--intercepts)))))))

(ert-deftest ewm-skk-tests/a-key-that-opens-nothing-lifts-nothing ()
  "Kana typed straight into the field lift nothing: the surface's
emulations stay, for C-h typed right behind."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--emulating
      (ewm-skk-tests--type "ai")
      (should (equal (ewm-skk-tests--of 'commit) '("あ" "い")))
      (should-not ewm-skk-tests--intercepts))))

(ert-deftest ewm-skk-tests/a-lifted-key-left-over-runs-as-its-command ()
  "An `ewm-mode-map' key typed as the conversion ends runs as the command
it is, not into the client: C-j confirms in an Emacs buffer too.  The keys
behind it stay behind it."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--emulating
      (keymap-set ewm-mode-map "C-j" #'skk-kakutei)
      (ewm-skk-tests--type "ka" ?\C-j "su")
      (should (equal (ewm-skk-tests--of 'commit) '("か")))
      (should-not (ewm-skk-tests--of 'key))
      (should (equal unread-command-events
                     '((t . ?\C-j) (ewm-im--key 10 ?s) (no-record . ?u))))
      ;; The command loop runs the command, then composes the rest.
      (pop unread-command-events)
      (with-current-buffer surface (call-interactively #'skk-kakutei))
      (ewm-skk-tests--type)
      (should (equal (ewm-skk-tests--of 'commit) '("か" "す")))
      (should (ewm-skk-tests--clean surface)))))

(ert-deftest ewm-skk-tests/a-lifted-key-after-the-session-runs-as-its-command ()
  "An `ewm-mode-map' key a conversion lifted, that comes from the field
after the session, before the compositor intercepts it again, runs as
that command."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--emulating
      (keymap-set ewm-mode-map "C-j" #'skk-kakutei)
      (ewm-skk-tests--type "Ka" ?\C-j)
      (should (equal (ewm-skk-tests--of 'commit) '("か")))
      (ewm-skk-tests--type ?\C-j ?\C-c)
      ;; C-c is no `ewm-mode-map' key: the client gets it.
      (should (equal (ewm-skk-tests--of 'key) '(99)))
      (should (equal unread-command-events '((t . ?\C-j))))
      (setq unread-command-events nil)
      (ewm-skk-mode -1)
      (ewm-skk-tests--type ?\C-j)
      (should (equal (ewm-skk-tests--of 'key) '(99 99))))))

(ert-deftest ewm-skk-tests/a-command-key-no-lift-let-through-is-the-clients ()
  "An `ewm-mode-map' key the field hands over that no lift let through
goes to the client: the compositor typed it, as C-k emulated as
S-<end> C-x into an X client, which XIM passes on."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--emulating
      (keymap-set ewm-mode-map "C-j" #'skk-kakutei)
      (keymap-set ewm-mode-map "C-x" #'ignore)
      (ewm-skk-tests--type ?\C-x)
      (should (equal (ewm-skk-tests--of 'key) '(99)))
      (should-not unread-command-events)
      ;; Lifted once, but long ago.
      (ewm-skk-tests--type "Ka" ?\C-j)
      (let ((ewm-skk--restored-at (- (float-time) 60)))
        (ewm-skk-tests--type ?\C-j))
      (should (equal (ewm-skk-tests--of 'key) '(99 99)))
      (should-not unread-command-events)
      ;; Just after a lift, a key it did not take is still the client's.
      (ewm-skk-tests--type "Ka" ?\C-j ?\C-x)
      (should (equal (ewm-skk-tests--of 'key) '(99 99 99)))
      (should-not unread-command-events))))

(ert-deftest ewm-skk-tests/minibuffer-holds-the-composition ()
  "DDSKK's minibuffer clears the preedit, keeps the composition, and the
reading shows again once the field is back."
  (ewm-skk-tests--with-surface
    (with-current-buffer surface
      (let ((ewm-skk--reading surface)
            (ewm-skk--depth (minibuffer-depth))
            (ewm-skk--lent nil)
            (ewm-im--composing 10))
        (setq ewm-skk--preedit "▼日本")
        (let ((after-change-functions nil)) (insert "▼日本"))
        (cl-letf (((symbol-function 'minibuffer-depth)
                   (lambda () (1+ ewm-skk--depth))))
          (ewm-skk--minibuffer-setup)
          (should ewm-skk--lent)
          (should (equal (ewm-skk-tests--preedit) ""))
          ;; The field loses focus while the minibuffer is open.
          (ewm--handle-text-input-deactivated)
          (should (eql ewm-im--composing 10))
          (should-not unread-command-events))
        ;; Back from the minibuffer, the field gets its focus back.
        (ewm--handle-text-input-activated)
        (should-not ewm-skk--lent)
        (should (equal (ewm-skk-tests--preedit) "▼日本"))
        ;; Later, the field going away ends the composition as before.
        (ewm--handle-text-input-deactivated)
        (should-not ewm-im--composing)
        (let ((after-change-functions nil)) (erase-buffer))))))

;;; The command loop

(defun ewm-skk-tests--loop-gone-p ()
  "Non-nil when no session hook or advice is left."
  (and (not (ewm-skk-loop-running-p))
       (not (memq #'ewm-skk-loop--next-key (default-value 'post-command-hook)))
       (not (memq #'ewm-skk-loop--before-command (default-value 'pre-command-hook)))
       (not (advice-member-p #'ewm-skk-loop--read 'read-event))
       (not (advice-member-p #'ewm-skk-loop--minibuffer 'read-from-minibuffer))
       (not (advice-member-p #'ewm-skk-loop--message 'message))
       (not (advice-member-p #'ewm-skk-loop--command-execute 'command-execute))))

(ert-deftest ewm-skk-tests/a-session-leaves-nothing-behind ()
  "The loop's hooks and advice are there only while a conversion runs."
  (ewm-skk-tests--with-surface
    (let (inside)
      (with-current-buffer surface
        (use-local-map (let ((map (make-sparse-keymap)))
                         (set-keymap-parent map (current-local-map))
                         (keymap-set map "s-x" (lambda () (interactive)
                                                 (push (ewm-skk-tests--loop-gone-p)
                                                       inside)))
                         map)))
      (ewm-skk-tests--type "Nihonn " '(:command "s-x") ?\C-j)
      (should (equal inside '(nil))))
    (should (ewm-skk-tests--loop-gone-p))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/an-error-ends-only-its-command ()
  "A command that fails mid-conversion leaves the conversion going, as the
command loop would."
  (ewm-skk-tests--with-surface
    (with-current-buffer surface
      (use-local-map (let ((map (make-sparse-keymap)))
                       (set-keymap-parent map (current-local-map))
                       (keymap-set map "s-x" (lambda () (interactive) (error "Boom")))
                       map)))
    (ewm-skk-tests--type "Nihonn " '(:command "s-x") ?\C-j)
    (should (equal (ewm-skk-tests--of 'commit) '("日本")))
    (should (ewm-skk-tests--loop-gone-p))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/registering-reads-the-users-keys ()
  "DDSKK's registration minibuffer reads the user's keys, not the macro's,
which would end it at once with nothing typed."
  (ewm-skk-tests--with-surface
    (let (seen)
      (cl-letf (((symbol-function 'read-from-minibuffer)
                 (lambda (&rest _)
                   (push (list executing-kbd-macro (minibuffer-depth)) seen)
                   "保毛")))
        (ewm-skk-tests--type "Hoge "))
      (should (equal seen '((nil 0)))))
    (should (equal (ewm-skk-tests--of 'commit) '("保毛")))
    (should (ewm-skk-tests--loop-gone-p))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/candidates-show-in-the-echo-area ()
  "DDSKK lists candidates with `message', shown though the session runs
its keys as a keyboard macro, in which Emacs shows no message."
  (ewm-skk-tests--with-surface
    (let ((skk-show-candidates-nth-henkan-char 2)
          (skk-search-katakana nil)
          (orig (symbol-function 'message))
          seen)
      (cl-letf (((symbol-function 'message)
                 (lambda (format &rest args)
                   (when (and (stringp format) args
                              (string-prefix-p "A:" (substring-no-properties
                                                     (format "%s" (car args)))))
                     (push executing-kbd-macro seen))
                   (apply orig format args))))
        (ewm-skk-tests--type "Ai  s"))
      (should (equal seen '(nil))))
    (should (equal (ewm-skk-tests--of 'commit) '("相")))
    (should (ewm-skk-tests--loop-gone-p))
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/the-wait-outlasts-input-it-cannot-read ()
  "Pending input that `read-event' does not give, as a frame switch it
puts back, does not make the wait spin: it waits for process output."
  (let ((reads 0)
        (unread-command-events nil)
        (timer (run-at-time 0.3 nil (lambda () (push ?a unread-command-events)))))
    (unwind-protect
        (cl-letf (((symbol-function 'input-pending-p) (lambda (&rest _) t))
                  ((symbol-function 'read-event)
                   (lambda (&rest _) (cl-incf reads) nil)))
          (with-timeout (5 (error "The wait never ended"))
            (ewm-skk-loop--wait)))
      (cancel-timer timer))
    (should (equal unread-command-events '(?a)))
    (should (< reads 5))))

(ert-deftest ewm-skk-tests/other-events-wait-for-the-session ()
  "An event of Emacs's own that is not a key waits until the session ends."
  (ewm-skk-tests--with-surface
    (let ((ewm-skk-tests--on-starve
           (lambda ()
             (setq ewm-skk-tests--on-starve nil)
             (push '(help-echo nil "tip") unread-command-events)
             (ewm-im-key (ewm-skk-tests--event ?\C-j)))))
      (ewm-skk-tests--type "Nihonn "))
    (should (equal (ewm-skk-tests--of 'commit) '("日本")))
    (should (equal unread-command-events '((help-echo nil "tip"))))
    (setq unread-command-events nil)
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/a-key-elsewhere-drops-the-conversion ()
  "A key typed on an Emacs frame mid-conversion: the user left the field."
  (ewm-skk-tests--with-surface
    (let ((ewm-skk-tests--on-starve
           (lambda ()
             (setq ewm-skk-tests--on-starve nil)
             (push ?x unread-command-events))))
      (ewm-skk-tests--type "Nihonn "))
    (should-not (ewm-skk-tests--of 'commit))
    (should (equal (ewm-skk-tests--preedit) ""))
    (should (equal unread-command-events '(?x)))
    (setq unread-command-events nil)
    (should (ewm-skk-tests--clean surface))))

(ert-deftest ewm-skk-tests/reset-puts-everything-back ()
  "`ewm-skk-reset' undoes a conversion that got stuck."
  (ewm-skk-tests--with-surface
    (ewm-skk-tests--emulating
      (with-current-buffer surface
        (ewm-skk--lift-emulations)
        (should-not ewm-surface-emulate-keys))
      (ewm-skk-loop--install t)
      (setq ewm-skk-loop--session (ewm-skk-loop--make :buffer surface))
      (let ((ewm-im--composing 10))
        (ewm-skk-reset)
        (should-not ewm-im--composing))
      (should (ewm-skk-tests--loop-gone-p))
      (with-current-buffer surface
        (should (assoc "C-h" ewm-surface-emulate-keys)))
      (should-not ewm-skk--lifted)
      (should (equal (mapcar #'car unread-command-events) '(no-record)))
      (should (memq (cdar unread-command-events) ewm-skk--abort))
      (setq unread-command-events nil))))

(ert-deftest ewm-skk-tests/filter-takes-either-abort ()
  "The abort event ends the session under either name EWM gives it."
  (dolist (name '(ewm-im-abort ewm-im--abort))
    (should (eq (ewm-skk--filter (cons 'no-record name)) 'abort))))

(provide 'ewm-skk-tests)
;;; ewm-skk-tests.el ends here
