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

(provide 'ewm-skk-xim-tests)
;;; ewm-skk-xim-tests.el ends here
