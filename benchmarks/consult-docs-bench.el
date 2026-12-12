;;; consult-docs-bench.el --- Benchmarks for consult-docs -*- lexical-binding: t -*-

;; Copyright (C) 2026 Yuji Kanagawa
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is not part of GNU Emacs.

;;; Commentary:

;; Non-asserting benchmarks.  Timings are reported, never tested, so
;; they cannot make the ERT suite flaky.
;;
;; Usage:
;;
;;   Emacs -Q --batch -L . -L benchmarks \
;;         -l consult-docs-bench -f consult-docs-benchmark
;;
;; The fixture is created in a temporary directory and removed
;; afterwards.  Pass a directory to `consult-docs-benchmark' to measure
;; an existing tree instead.

;;; Code:

(require 'benchmark)
(require 'consult-docs)

(defun consult-docs-bench--fixture (&optional packages documents)
  "Create two temporary roots and return them as a list.

PACKAGES defaults to 40 directories, DOCUMENTS to 20 documents per
directory.  The second root is small and independent of the first, so
multi-root and per-root searches can be compared."
  (let* ((packages (or packages 40))
         (documents (or documents 20))
         (root (file-truename (make-temp-file "consult-docs-bench-" t)))
         (other (file-truename (make-temp-file "consult-docs-bench-other-" t))))
    (dotimes (package packages)
      (let ((directory (expand-file-name (format "pkg%02d" package) root)))
        (make-directory directory t)
        (dotimes (document documents)
          (with-temp-file (expand-file-name (format "doc%02d.md" document) directory)
            (insert "needle in package " (number-to-string package) "\n")))
        (with-temp-file (expand-file-name "skip.txt" directory)
          (insert "needle but not a document\n"))))
    (with-temp-file (expand-file-name "other.org" other)
      (insert "needle in the second root\n"))
    (list root other)))

(defun consult-docs-bench--time (function)
  "Call FUNCTION once and return its elapsed seconds as a float."
  (car (benchmark-run 1 (funcall function))))

(defun consult-docs-bench--run (argv)
  "Run ARGV synchronously and return its output length."
  (let ((result (consult-docs--call-rg argv)))
    (unless (memq (plist-get result :status) '(0 1))
      (user-error "Benchmark command failed: %s" (plist-get result :stderr)))
    (length (plist-get result :stdout))))

(defun consult-docs-bench--args (&optional extra)
  "Return document filters, with EXTRA appended to the extra arguments."
  (let ((consult-docs-extra-ripgrep-args extra))
    (consult-docs--document-args)))

(defun consult-docs-bench--content-command (roots args)
  "Return the ripgrep command line for ROOTS and ARGS.

The regexp lookahead probe runs a process, so it is stubbed out to
keep the measurement focused on the traversal."
  (cl-letf (((symbol-function 'consult--grep-lookahead-p)
             (lambda (&rest _) nil)))
    (car (funcall (consult-docs--content-builder roots args) "needle"))))

(defun consult-docs-bench--report (label seconds bytes)
  "Print one benchmark row for LABEL, SECONDS and BYTES of output."
  (message "%-34s %8.4fs %9d bytes" label seconds bytes))

;;;###autoload
(defun consult-docs-benchmark (&optional directory)
  "Benchmark filename listing and content search on DIRECTORY.

When DIRECTORY is nil a temporary fixture is created and removed
afterwards.  Results are printed with `message'; nothing is asserted."
  (interactive)
  (let* ((temporary (null directory))
         (directories (if directory
                          (list directory)
                        (consult-docs-bench--fixture)))
         (consult-docs-directories directories)
         (configuration (consult-docs--configuration))
         (roots (plist-get configuration :roots))
         (args (plist-get configuration :args))
         (normal (consult-docs-bench--content-command roots args))
         (hidden (consult-docs-bench--content-command
                  roots (consult-docs-bench--args '("--hidden"))))
         (per-root nil) (single nil) (hidden-time nil) (files nil))
    (unwind-protect
        (progn
          (message "consult-docs benchmark: %d root(s), %s"
                   (length roots) (mapconcat #'identity roots ", "))
          (consult-docs-bench--report
           "filename listing (one process)"
           (consult-docs-bench--time
            (lambda ()
              (setq files
                    (consult-docs--call-rg
                     (consult-docs--files-command roots args)))))
           (length (plist-get files :stdout)))
          (consult-docs-bench--report
           "content, one multi-root process"
           (consult-docs-bench--time (lambda () (setq single (consult-docs-bench--run normal))))
           single)
          (consult-docs-bench--report
           "content, one process per root"
           (consult-docs-bench--time
            (lambda ()
              (setq per-root
                    (apply #'+ (mapcar (lambda (root)
                                         (consult-docs-bench--run
                                          (consult-docs-bench--content-command
                                           (list root) args)))
                                       roots)))))
           per-root)
          (consult-docs-bench--report
           "content, --hidden"
           (consult-docs-bench--time
            (lambda () (setq hidden-time (consult-docs-bench--run hidden))))
           hidden-time))
      (when temporary
        (dolist (root directories)
          (ignore-errors (delete-directory root t)))))))

(provide 'consult-docs-bench)
;;; consult-docs-bench.el ends here
