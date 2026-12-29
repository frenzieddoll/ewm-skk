;;; ewm-skk-xim-tests.el --- DDSKK over XIM -*- lexical-binding: t; no-byte-compile: t -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:

;; Types into a real xterm over ewm-xim with DDSKK.  Load after
;; ewm-skk-tests.el and ewm-xim's tests/ewm-xim-tests.el, whose xterm
;; fixture it uses.

;;; Code:

(ert-deftest ewm-skk-xim-tests/xterm-types-skk ()
  "DDSKK commits kana and confirmed kanji over XIM; Return goes back as a key."
  (skip-unless (and ewm-skk-tests--have-skk ewm-xim-tests--have-xterm))
  (ewm-xim-tests--with-xterm
    (unwind-protect
        (progn
          (ewm-skk-mode 1)
          (with-current-buffer surface (activate-input-method "japanese-skk"))
          ;; The command loop runs commands in the selected window.
          (set-window-buffer (selected-window) surface)
          ;; Batch DDSKK reads its later keys from the queue, so they are
          ;; all in before it starts.
          (cl-letf (((symbol-function 'ewm-xim-tests--pump)
                     (lambda (seconds)
                       (let ((end (+ (float-time) seconds)))
                         (while (< (float-time) end)
                           (accept-process-output nil 0.02))))))
            (ewm-xim-tests--press "ka" "Nihonn" ?\s 'return))
          (while (eq (car-safe (car unread-command-events)) 'ewm-im--key)
            (let ((last-input-event (pop unread-command-events)))
              (ewm-im--compose)))
          (should (equal (ewm-xim-tests--wait-typed "か日本\n") "か日本\n"))
          (should (equal ewm-xim--preedit "")))
      (set-window-buffer (selected-window) (get-scratch-buffer-create))
      (ewm-skk-mode -1))))

(ert-deftest ewm-skk-xim-tests/client-draws-the-caret-at-point ()
  "An on-the-spot client draws its caret where point is in the conversion:
Left moves it, and typing goes on there, as in an Emacs buffer."
  (skip-unless (and ewm-skk-tests--have-skk ewm-xim-tests--client-binary))
  (ewm-xim-tests--with-xim-client "callbacks"
    (unwind-protect
        (progn
          (ewm-skk-mode 1)
          (with-current-buffer surface (activate-input-method "japanese-skk"))
          (set-window-buffer (selected-window) surface)
          (cl-letf (((symbol-function 'ewm-xim-tests--pump)
                     (lambda (seconds)
                       (let ((end (+ (float-time) seconds)))
                         (while (< (float-time) end)
                           (accept-process-output nil 0.02))))))
            (ewm-xim-tests--press "Nihonn" 'left "ka" 'return))
          (while (eq (car-safe (car unread-command-events)) 'ewm-im--key)
            (let ((last-input-event (pop unread-command-events)))
              (ewm-im--compose)))
          ;; Return with point inside confirms and breaks the line there, as
          ;; in an Emacs buffer: the newline goes in the commit.
          (should (ewm-xim-tests--wait-line "ん"))
          (should (member "commit にほか" (ewm-xim-tests--client-lines)))
          (let ((draws (seq-filter (lambda (line) (string-prefix-p "draw " line))
                                   (ewm-xim-tests--client-lines))))
            (should (member "draw 3 0 4 ▽にほん" draws))
            (should (member "draw 4 0 5 ▽にほかん" draws))))
      (set-window-buffer (selected-window) (get-scratch-buffer-create))
      (ewm-skk-mode -1))))

(provide 'ewm-skk-xim-tests)
;;; ewm-skk-xim-tests.el ends here
