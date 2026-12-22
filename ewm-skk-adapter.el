;;; ewm-skk-adapter.el --- What ewm-skk reads of DDSKK's state -*- lexical-binding: t -*-

;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is part of ewm-skk.

;;; Commentary:

;; Where ewm-skk touches DDSKK: the conversion (▽/▼) and the romaji
;; pending in a buffer, what of the buffer is confirmed, and dropping a
;; conversion.  This file does not use EWM, so that it can be tested, and
;; later shared, with DDSKK alone (docs/rewrite-plan.org).  The same part
;; of ddskk-bridge is lisp/ddskk-engine-adapter.el (400c767).

;;; Code:

(defvar skk-henkan-mode)
(defvar skk-henkan-start-point)
(defvar skk-prefix-overlay)
(declare-function skk-henkan-inactivate "skk")
(declare-function skk-henkan-off-by-quit "skk")
(declare-function skk-erase-prefix "skk-macs")

(defconst ewm-skk--marks '(?▽ ?▼)
  "Characters DDSKK puts before the text it is converting.")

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
  "Position before which the current buffer's text is confirmed.
That is the position of the conversion's mark (▽/▼), or the end."
  (let ((start (and (bound-and-true-p skk-henkan-mode)
                    (markerp skk-henkan-start-point)
                    (marker-position skk-henkan-start-point))))
    (cond ((null start) (point-max))
          ((memq (char-before start) ewm-skk--marks) (1- start))
          (t start))))

(defun ewm-skk--inside-p (&optional pos)
  "Non-nil when POS, or point, is inside the conversion or at its end.
Point before the mark (▽/▼) is outside, as in an Emacs buffer."
  (let ((pos (or pos (point))))
    (if (bound-and-true-p skk-henkan-mode)
        (and (markerp skk-henkan-start-point)
             (>= pos (marker-position skk-henkan-start-point)))
      (= pos (point-max)))))

(defun ewm-skk--preedit-text ()
  "The current buffer's unconfirmed text with the pending romaji in place."
  (let ((text (buffer-substring-no-properties (point-min) (point-max))))
    (if-let* ((prefix (ewm-skk--prefix))
              (at (- (overlay-start skk-prefix-overlay) (point-min)))
              ((<= 0 at (length text))))
        (concat (substring text 0 at) (substring-no-properties prefix)
                (substring text at))
      text)))

(defun ewm-skk--preedit-cursor ()
  "Where point is in `ewm-skk--preedit-text', as a character offset.
The pending romaji shows before point, as in an Emacs buffer."
  (let ((at (- (point) (point-min))))
    (if-let* ((prefix (ewm-skk--prefix))
              ((<= (overlay-start skk-prefix-overlay) (point))))
        (+ at (length prefix))
      at)))

(defun ewm-skk--text-p (key)
  "Non-nil for a KEY DDSKK reads as text."
  (and (characterp key) (>= key ?\s) (/= key 127)))

(defun ewm-skk--drop-conversion ()
  "Drop the current buffer's unfinished conversion without learning it."
  (condition-case err
      (progn
        (when (eq skk-henkan-mode 'active) (skk-henkan-inactivate))
        (when (eq skk-henkan-mode 'on) (skk-henkan-off-by-quit))
        (skk-erase-prefix 'clean))
    (error (message "ewm-skk: %s" (error-message-string err))))
  (let ((inhibit-modification-hooks t))
    (erase-buffer)))

(provide 'ewm-skk-adapter)
;;; ewm-skk-adapter.el ends here
