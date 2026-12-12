;;; consult-docs.el --- Search Markdown and Org documents with Consult -*- lexical-binding: t -*-

;; Copyright (C) 2026 Yuji Kanagawa
;; SPDX-License-Identifier: GPL-3.0-or-later

;; Author: Yuji Kanagawa
;; Maintainer: Yuji Kanagawa
;; Version: 0.1.0
;; Package-Requires: ((emacs "29.1") (consult "1.0"))
;; Keywords: matching, files, convenience

;; This file is not part of GNU Emacs.

;; This program is free software; you can redistribute it and/or modify
;; it under the terms of the GNU General Public License as published by
;; the Free Software Foundation, either version 3 of the License, or
;; (at your option) any later version.

;; This program is distributed in the hope that it will be useful,
;; but WITHOUT ANY WARRANTY; without even the implied warranty of
;; MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
;; GNU General Public License for more details.

;; You should have received a copy of the GNU General Public License
;; along with this program.  If not, see <https://www.gnu.org/licenses/>.

;;; Commentary:

;; `consult-docs' finds Markdown and Org documents below a whitelist
;; of directories and opens the selected file.  `consult-ripgrep-docs'
;; searches the contents of the same documents with ripgrep and jumps
;; to the selected match.
;;
;; Both commands share `consult-docs-directories',
;; `consult-docs-file-extensions',
;; `consult-docs-excluded-directory-globs' and
;; `consult-docs-extra-ripgrep-args'.  The whitelist is mandatory:
;; there is deliberately no fallback to the home directory, to "/" or
;; to `default-directory', such that a misconfiguration cannot start
;; a whole-machine search.
;;
;; The document extensions are enforced with positive ripgrep globs.
;; Ripgrep lets such globs override ignore files, so documents which
;; would be excluded by a `.gitignore' are still searched, and hidden
;; files directly inside a traversed directory are included.  Hidden
;; *directories* remain pruned, and the negated exclusion globs in
;; `consult-docs-excluded-directory-globs' are passed last so that the
;; blacklist always wins.
;;
;; `consult-docs' runs exactly one synchronous `rg --files' traversal
;; per invocation and filters the resulting path list locally in the
;; minibuffer style.  `consult-ripgrep-docs' delegates to Consult's
;; asynchronous ripgrep machinery and therefore runs one multi-root
;; ripgrep process per debounced query.

;;; Code:

(require 'consult)

(defgroup consult-docs nil
  "Search Markdown and Org documents with Consult."
  :group 'consult
  :prefix "consult-docs-")

(defcustom consult-docs-directories nil
  "Directories searched by `consult-docs' and `consult-ripgrep-docs'.

This whitelist is mandatory and must be a list of existing,
readable directories.  Relative entries are expanded against
`default-directory'.  There is no fallback to the home directory,
to \"/\" or to `default-directory' when the value is empty.

Directories nested inside another listed directory are ignored,
since the enclosing directory already covers them."
  :type '(repeat directory)
  :group 'consult-docs)

(defcustom consult-docs-file-extensions '("md" "org")
  "File extensions treated as documents.

Entries are literal extensions such as \"md\" or \"markdown\".
A leading dot is accepted and removed.  Extensions may not be
empty and may not contain path separators or glob metacharacters.
Matching is case-insensitive and entries are deduplicated
case-insensitively."
  :type '(repeat string)
  :group 'consult-docs)

(defcustom consult-docs-excluded-directory-globs
  '("**/.git" "**/.hg" "**/.svn" "**/.bzr"
    ;; Dependency trees
    "**/node_modules" "**/vendor"
    ;; Python caches and virtual environments
    "**/__pycache__" "**/.mypy_cache" "**/.pytest_cache" "**/.ruff_cache"
    "**/.tox" "**/.venv" "**/venv"
    ;; Rust build output
    "**/target"
    ;; Common build and coverage output
    "**/build" "**/dist" "**/out" "**/_build" "**/coverage" "**/.next"
    ;; Emacs native compilation
    "**/eln-cache")
  "Globs excluded below every searched directory.

Each entry is passed to ripgrep as a negated glob after all
inclusion filters, such that the blacklist takes precedence.
Patterns which match a directory, as the defaults do, prune the
whole subtree instead of visiting every file in it.  A leading
\"!\" is accepted but not required.

The defaults cover version control metadata, dependency trees,
Python caches and virtual environments, Rust build output and
common JavaScript/build artifact directories.  Since the extension
filters are positive globs which override ignore files, this list
-- not `.gitignore' -- is what keeps generated trees out of the
search."
  :type '(repeat string)
  :group 'consult-docs)

(defcustom consult-docs-extra-ripgrep-args nil
  "Additional ripgrep arguments shared by both commands.

The arguments are inserted before the document inclusion filters
and must be compatible with both `rg --files' and content
searches, for example (\"--hidden\" \"--no-ignore\") to also
search hidden and ignored files.

Note that `consult-docs-excluded-directory-globs' still applies
when hidden and ignored files are searched."
  :type '(repeat string)
  :group 'consult-docs)

(defconst consult-docs--program "rg"
  "Ripgrep executable used by both commands.")

(defconst consult-docs--unsafe-extension-regexp "[][*?{}!/\\ \t\n\r]"
  "Regexp matching characters which are not allowed in extensions.")

(defun consult-docs--extra-args ()
  "Return validated `consult-docs-extra-ripgrep-args'."
  (let ((args (ensure-list consult-docs-extra-ripgrep-args)))
    (dolist (arg args)
      (unless (stringp arg)
        (user-error "consult-docs: Extra ripgrep argument %S is not a string"
                    arg)))
    args))

(defun consult-docs--excluded-globs ()
  "Return validated and negated directory exclusion globs."
  (let ((globs (ensure-list
                consult-docs-excluded-directory-globs)))
    (mapcar
     (lambda (glob)
       (unless (and (stringp glob) (not (string-empty-p glob)))
         (user-error "consult-docs: Invalid directory exclusion glob %S" glob))
       (concat "--iglob=" (if (string-prefix-p "!" glob) glob (concat "!" glob))))
     globs)))

(defun consult-docs--extensions ()
  "Return validated and deduplicated document extensions.

A leading dot is stripped.  Empty entries, entries containing
path separators, whitespace or glob metacharacters signal a
`user-error'."
  (let ((extensions (ensure-list
                     consult-docs-file-extensions))
        (seen nil)
        result)
    (unless extensions
      (user-error "consult-docs: `consult-docs-file-extensions' must not be empty"))
    (dolist (extension extensions)
      (unless (stringp extension)
        (user-error "consult-docs: Extension %S is not a string" extension))
      (let ((clean (if (string-prefix-p "." extension)
                       (substring extension 1)
                     extension)))
        (when (or (string-empty-p clean)
                  (string-match-p consult-docs--unsafe-extension-regexp clean))
          (user-error "consult-docs: Invalid extension %S" extension))
        (let ((key (downcase clean)))
          (unless (member key seen)
            (push key seen)
            (push clean result)))))
    (nreverse result)))

(defun consult-docs--include-globs ()
  "Return ripgrep inclusion globs for the configured extensions."
  (mapcar (lambda (extension) (concat "--iglob=*." extension))
          (consult-docs--extensions)))

(defun consult-docs--document-args ()
  "Return shared ripgrep document filters.

The result contains the extra traversal arguments first, then one
case-insensitive inclusion glob per extension, and finally the
negated directory exclusion globs, so that the blacklist always
takes precedence."
  (append (consult-docs--extra-args)
          (consult-docs--include-globs)
          (consult-docs--excluded-globs)))

(defun consult-docs--reduce-roots (roots)
  "Remove duplicates and nested entries from ROOTS.

ROOTS must contain canonical directory names.  A directory which
is already covered by a retained ancestor is dropped."
  (let (result)
    (dolist (root roots)
      (unless (seq-some (lambda (kept)
                          (or (equal root kept)
                              (file-in-directory-p root kept)))
                        result)
        (setq result
              (seq-remove (lambda (kept) (file-in-directory-p kept root))
                          result))
        (push root result)))
    (nreverse result)))

(defun consult-docs--directories ()
  "Return the validated, canonical whitelist directories.

Every entry of `consult-docs-directories' is expanded and
canonicalized.  Invalid entries are reported together in a single
`user-error'.  Exact duplicates and directories covered by a
retained ancestor are removed."
  (let ((directories (ensure-list consult-docs-directories))
        roots invalid)
    (unless directories
      (user-error "consult-docs: `consult-docs-directories' must list at least one searchable directory"))
    (dolist (directory directories)
      (if (not (stringp directory))
          (push (format "%S" directory) invalid)
        (let ((canonical (file-truename (expand-file-name directory))))
          (if (and (file-directory-p canonical)
                   (file-readable-p canonical))
              (push (file-name-as-directory canonical) roots)
            (push directory invalid)))))
    (when invalid
      (user-error "consult-docs: Not readable directories: %s"
                  (string-join (nreverse invalid) ", ")))
    (consult-docs--reduce-roots (nreverse roots))))

(defun consult-docs--configuration ()
  "Return the validated configuration as a plist.

The plist contains the canonical search roots under :roots and
the shared ripgrep filters under :args.  A `user-error' is
signalled, without starting any process, when the configuration
is invalid or when the ripgrep executable is missing."
  (unless (executable-find consult-docs--program)
    (user-error "consult-docs: Ripgrep executable `%s' not found in `exec-path'"
                consult-docs--program))
  (list :roots (consult-docs--directories)
        :args (consult-docs--document-args)))

(defun consult-docs--files-command (roots args)
  "Return the ripgrep argument list listing documents.

ROOTS are the absolute search roots and ARGS are the shared
document filters.  The command only lists files and never asks
ripgrep to search file contents."
  (append (list consult-docs--program "--files" "--null") args roots))

(defun consult-docs--call-rg (args)
  "Run ripgrep with the complete argument list ARGS.

The first element of ARGS is the executable.  Standard output and
standard error are captured separately.  The returned plist
contains :status, :stdout and :stderr."
  (let* ((stdout (generate-new-buffer " *consult-docs-stdout*"))
         (stderr (make-temp-file "consult-docs-stderr-"))
         (status nil)
         result)
    (unwind-protect
        (progn
          (setq status (apply #'call-process (car args) nil
                              (list stdout stderr) nil (cdr args)))
          (setq result
                (list :status status
                      :stdout (with-current-buffer stdout (buffer-string))
                      :stderr (with-temp-buffer
                                (insert-file-contents stderr)
                                (string-trim (buffer-string))))))
      (kill-buffer stdout)
      (delete-file stderr))
    result))

(defun consult-docs--list-files ()
  "Return absolute document file names below the configured roots.

Exactly one synchronous `rg --files --null' process is started.
The NUL separated output is parsed such that file names containing
newlines survive."
  (let ((configuration (consult-docs--configuration)))
    (let* ((roots (plist-get configuration :roots))
           (args (plist-get configuration :args))
           (result (consult-docs--call-rg
                    (consult-docs--files-command roots args)))
           (status (plist-get result :status)))
      (unless (and (integerp status) (memq status '(0 1)))
        (user-error "consult-docs: Ripgrep failed (%s): %s"
                    status (plist-get result :stderr)))
      (let ((files (delete-dups
                    (seq-filter
                     (lambda (file) (not (string-empty-p file)))
                     (mapcar #'expand-file-name
                             (split-string (plist-get result :stdout) "\0" t))))))
        (unless files
          (user-error "consult-docs: No documents with extensions %s below %s"
                      (string-join (consult-docs--extensions) ", ")
                      (string-join roots ", ")))
        files))))

;;;###autoload
(defun consult-docs (&optional initial)
  "Open a Markdown or Org document below `consult-docs-directories'.

Exactly one `rg --files' process is started when the command
starts.  The resulting paths are filtered locally by the active
completion style, so typing in the minibuffer starts no further
process and never searches file contents.

The optional INITIAL string is used as initial minibuffer input."
  (interactive)
  (consult--read
   (consult-docs--list-files)
   :prompt "Document file: "
   :initial initial
   :category 'file
   :require-match t
   :history 'file-name-history
   :state (consult--file-state)))

(defun consult-docs--content-builder (roots args)
  "Return a Consult ripgrep command builder over ROOTS.

ARGS are the shared document filters.  They are handed to
Consult as one quoted list expression, since
`consult--build-args' would otherwise split an argument that
contains whitespace into several arguments.
`consult-ripgrep-args' is extended dynamically and never modified
globally, so Consult's asynchronous matching, smart-case
handling, preview, history and process cancellation stay
unchanged."
  (let ((consult-ripgrep-args
         (list (cons 'list
                     (append (consult--build-args consult-ripgrep-args)
                             args)))))
    (consult--ripgrep-make-builder roots)))

;;;###autoload
(defun consult-ripgrep-docs (&optional initial)
  "Search the contents of Markdown and Org documents with ripgrep.

The documents are read from the same whitelist
`consult-docs-directories', filtered by the same extensions and
directory exclusions as `consult-docs'.

Consult's asynchronous ripgrep search is used with all roots in a
single multi-root process per debounced query.  The normal
Consult input syntax, preview and jump-to-line behavior apply.
The optional INITIAL string is used as initial minibuffer input."
  (interactive)
  (let* ((configuration (consult-docs--configuration))
         (roots (plist-get configuration :roots))
         (args (plist-get configuration :args)))
    (consult--grep "Document"
                   (lambda (_paths)
                     (consult-docs--content-builder roots args))
                   roots
                   initial)))

(provide 'consult-docs)
;;; consult-docs.el ends here
