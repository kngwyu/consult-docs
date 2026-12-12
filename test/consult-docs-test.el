;;; consult-docs-test.el --- Tests for consult-docs -*- lexical-binding: t; -*-

;; Copyright (C) 2026 Yuji Kanagawa
;; SPDX-License-Identifier: GPL-3.0-or-later

;; This file is not part of GNU Emacs.

;;; Commentary:

;; ERT tests for consult-docs.el.  Tests which need a real ripgrep
;; executable are skipped when `rg' is unavailable; the pure
;; configuration and argument construction tests always run.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'seq)
(require 'consult-docs)

;;;; Helpers

(defun consult-docs-test--tree (files)
  "Create a temporary directory tree containing FILES and return it.

FILES is an alist of relative names to contents.  A name ending in
a slash creates a directory, a nil content creates an empty file."
  (let ((root (file-truename (make-temp-file "consult-docs-test-" t))))
    (dolist (file files)
      (let ((path (expand-file-name (car file) root)))
        (if (string-suffix-p "/" (car file))
            (make-directory path t)
          (make-directory (file-name-directory path) t)
          (with-temp-file path
            (when (cdr file)
              (insert (cdr file)))))))
    root))

(defmacro consult-docs-test--with-roots (bindings &rest body)
  "Create temporary roots for BINDINGS, evaluate BODY, then clean up.

BINDINGS is a list of (VARIABLE FILES) pairs as accepted by
`consult-docs-test--tree'."
  (declare (indent 1))
  `(let ,(mapcar (lambda (binding)
                   `(,(car binding) (consult-docs-test--tree ',(cadr binding))))
                 bindings)
     (unwind-protect
         (progn ,@body)
       ,@(mapcar (lambda (binding) `(delete-directory ,(car binding) t))
                 bindings))))

(defun consult-docs-test--has-rg ()
  "Return non-nil when a ripgrep executable is available."
  (executable-find consult-docs--program))

(defmacro consult-docs-test--skip-unless-rg (&rest body)
  "Evaluate BODY unless ripgrep is unavailable."
  (declare (indent 0))
  `(progn
     (skip-unless (consult-docs-test--has-rg))
     ,@body))

(defun consult-docs-test--content-command (roots args query)
  "Return ripgrep argv for QUERY over ROOTS using shared ARGS.

Consult's lookahead detection is stubbed out to avoid an extra
process during argument construction tests."
  (cl-letf (((symbol-function 'consult--grep-lookahead-p)
             (lambda (&rest _) nil)))
    (car (funcall (consult-docs--content-builder roots args) query))))

(defun consult-docs-test--run-command (argv)
  "Run ARGV synchronously and return its standard output."
  (let ((buffer (generate-new-buffer " *consult-docs-test-output*")))
    (unwind-protect
        (progn
          (apply #'call-process (car argv) nil buffer nil (cdr argv))
          (with-current-buffer buffer
            (buffer-string)))
      (kill-buffer buffer))))

(defun consult-docs-test--content-results (output)
  "Parse ripgrep content OUTPUT into a list of (FILE LINE) pairs."
  (let ((parts (split-string output "\0" t))
        (file nil)
        results)
    (setq file (pop parts))
    (while parts
      (let* ((part (pop parts))
             (lines (split-string part "\n")))
        (push (list file (string-to-number (car (split-string (car lines) ":"))))
              results)
        (setq file (car (last lines)))))
    (nreverse results)))

(defun consult-docs-test--read-mock (return capture)
  "Return a `consult--read' replacement returning RETURN.

CAPTURE is a cons cell.  Its car receives (CANDIDATES . OPTIONS)."
  (lambda (candidates &rest options)
    (when capture
      (setcar capture (cons candidates options)))
    return))

;;;; Configuration validation

(ert-deftest consult-docs-test-empty-whitelist-signals ()
  "An empty whitelist is an error, and no process is started."
  (consult-docs-test--with-roots ((root (("a.md" . "x"))))
    (let ((consult-docs-directories nil))
      (cl-letf (((symbol-function 'consult-docs--call-rg)
                 (lambda (&rest _) (ert-fail "no ripgrep process may run"))))
        (should-error (consult-docs) :type 'user-error)
        (should-error (consult-docs--list-files) :type 'user-error)))))

(ert-deftest consult-docs-test-no-default-directory-fallback ()
  "An empty whitelist never falls back to `default-directory'."
  (consult-docs-test--with-roots ((root (("a.md" . "x"))))
    (let ((consult-docs-directories nil)
          (default-directory root))
      (should-error (consult-docs--directories) :type 'user-error))))

(ert-deftest consult-docs-test-empty-extension-list-signals ()
  "An empty extension list is rejected before any process starts."
  (consult-docs-test--with-roots ((root (("a.md" . "x"))))
    (let ((consult-docs-directories (list root))
          (consult-docs-file-extensions nil))
      (cl-letf (((symbol-function 'consult-docs--call-rg)
                 (lambda (&rest _) (ert-fail "no ripgrep process may run"))))
        (should-error (consult-docs) :type 'user-error)))))

(ert-deftest consult-docs-test-invalid-directories-aggregated ()
  "All invalid directories are reported together."
  (let* ((missing-a (expand-file-name "consult-docs-missing-a" temporary-file-directory))
         (missing-b (expand-file-name "consult-docs-missing-b" temporary-file-directory))
         (consult-docs-directories (list missing-a missing-b))
         (error (should-error (consult-docs--directories) :type 'user-error)))
    (should (string-match-p (regexp-quote missing-a) (error-message-string error)))
    (should (string-match-p (regexp-quote missing-b) (error-message-string error)))))

(ert-deftest consult-docs-test-roots-canonicalized-and-deduplicated ()
  "Roots are canonicalized and duplicate spellings collapse."
  (consult-docs-test--with-roots ((root (("a.md" . "x"))))
    (let ((consult-docs-directories
           (list root (concat root "/") (file-name-as-directory root))))
      (should (equal (consult-docs--directories)
                     (list (file-name-as-directory root)))))))

(ert-deftest consult-docs-test-nested-roots-collapse ()
  "Nested roots collapse into the enclosing root in either order."
  (consult-docs-test--with-roots ((root (("sub/b.md" . "x"))))
    (let ((sub (file-name-as-directory (expand-file-name "sub" root))))
      (let ((consult-docs-directories (list sub root)))
        (should (equal (consult-docs--directories)
                       (list (file-name-as-directory root)))))
      (let ((consult-docs-directories (list root sub)))
        (should (equal (consult-docs--directories)
                       (list (file-name-as-directory root))))))))

(ert-deftest consult-docs-test-roots-with-spaces ()
  "Directories containing spaces are accepted and canonical."
  (consult-docs-test--with-roots ((root (("dir with space/a.md" . "x"))))
    (let* ((spaced (file-truename (expand-file-name "dir with space" root)))
           (consult-docs-directories (list spaced)))
      (should (equal (consult-docs--directories)
                     (list (file-name-as-directory spaced)))))))

(ert-deftest consult-docs-test-extension-normalization ()
  "Leading dots are stripped and duplicates are removed case-insensitively."
  (let ((consult-docs-file-extensions '("md" ".MD" ".md" "org")))
    (should (equal (consult-docs--extensions) '("md" "org"))))
  (let ((consult-docs-file-extensions '("markdown" "mdx")))
    (should (equal (consult-docs--extensions) '("markdown" "mdx")))))

(ert-deftest consult-docs-test-invalid-extensions-rejected ()
  "Empty, separator and glob-like extensions are rejected."
  (dolist (extension '("" "." "a/b" "a\\b" "a*" "*.md" "m d" "a[b]" "a!b"))
    (let ((consult-docs-file-extensions (list extension)))
      (should-error (consult-docs--extensions) :type 'user-error))))

(ert-deftest consult-docs-test-include-globs ()
  "Default extensions become exactly the expected case-insensitive globs."
  (let ((consult-docs-file-extensions '("md" "org")))
    (should (equal (consult-docs--include-globs)
                   '("--iglob=*.md" "--iglob=*.org")))))

(ert-deftest consult-docs-test-default-blacklist ()
  "The default blacklist prunes caches, virtualenvs and build output."
  (dolist (glob '("**/.git"
                  "**/node_modules"
                  "**/vendor"
                  "**/__pycache__"
                  "**/.mypy_cache"
                  "**/.pytest_cache"
                  "**/.ruff_cache"
                  "**/.venv"
                  "**/venv"
                  "**/target"
                  "**/build"
                  "**/dist"
                  "**/out"
                  "**/_build"
                  "**/coverage"
                  "**/eln-cache"))
    (should (member glob consult-docs-excluded-directory-globs))))

(ert-deftest consult-docs-test-document-args-order ()
  "Extra arguments come first, then includes, then exclusions."
  (let ((consult-docs-file-extensions '("md" "org"))
        (consult-docs-excluded-directory-globs '("**/.git/**"))
        (consult-docs-extra-ripgrep-args '("--hidden" "--no-ignore")))
    (should (equal (consult-docs--document-args)
                   '("--hidden" "--no-ignore"
                     "--iglob=*.md" "--iglob=*.org"
                     "--iglob=!**/.git/**")))))

(ert-deftest consult-docs-test-exclusion-globs-negated ()
  "Exclusion globs are negated, and an explicit negation is preserved."
  (let ((consult-docs-excluded-directory-globs
         '("**/.git/**" "!**/node_modules/**")))
    (should (equal (consult-docs--excluded-globs)
                   '("--iglob=!**/.git/**" "--iglob=!**/node_modules/**")))))

(ert-deftest consult-docs-test-invalid-extra-args-rejected ()
  "Non-string extra ripgrep arguments are rejected."
  (let ((consult-docs-extra-ripgrep-args '("--hidden" 42)))
    (should-error (consult-docs--extra-args) :type 'user-error)))

(ert-deftest consult-docs-test-missing-rg-signals ()
  "A missing ripgrep executable is reported before any process starts."
  (let ((consult-docs-directories (list temporary-file-directory))
        (consult-docs--program "consult-docs-missing-ripgrep"))
    (cl-letf (((symbol-function 'consult-docs--call-rg)
               (lambda (&rest _) (ert-fail "no process may run"))))
      (should-error (consult-docs--configuration) :type 'user-error))))

;;;; Filename search

(ert-deftest consult-docs-test-files-command-shape ()
  "The filename command lists files without content output options."
  (let* ((roots '("/tmp/a/" "/tmp/b/"))
         (args '("--iglob=*.md" "--iglob=!**/.git/**"))
         (command (consult-docs--files-command roots args)))
    (should (equal (seq-take command 3) '("rg" "--files" "--null")))
    (should (equal (seq-drop command 3)
                   '("--iglob=*.md" "--iglob=!**/.git/**" "/tmp/a/" "/tmp/b/")))
    (dolist (option '("--line-number" "--max-columns" "--with-filename" "-e"))
      (should-not (member option command)))))

(ert-deftest consult-docs-test-files-one-invocation ()
  "One `rg --files' process runs per command, containing all roots."
  (consult-docs-test--with-roots ((root-a (("a.md" . "a")))
                                  (root-b (("b.org" . "b"))))
    (let* ((consult-docs-directories (list root-a root-b))
           (capture (list nil))
           (invocations nil))
      (cl-letf (((symbol-function 'consult--read)
                 (consult-docs-test--read-mock nil capture))
                ((symbol-function 'consult-docs--call-rg)
                 (lambda (args)
                   (push args invocations)
                   (list :status 0
                         :stderr ""
                         :stdout (concat (file-name-as-directory root-a) "a.md\0"
                                         (file-name-as-directory root-b) "b.org\0")))))
        (consult-docs "test"))
      (should (= (length invocations) 1))
      (let* ((arguments (car invocations))
             (options (cdr (car capture)))
             (candidates (car (car capture))))
        (should (equal (car arguments) "rg"))
        (should (member "--files" arguments))
        (should (member "--null" arguments))
        (should (member (file-name-as-directory root-a) arguments))
        (should (member (file-name-as-directory root-b) arguments))
        (should (listp candidates))
        (should (= (length candidates) 2))
        (should (equal (plist-get options :prompt) "Document file: "))
        (should (equal (plist-get options :initial) "test"))
        (should (eq (plist-get options :category) 'file))
        (should (eq (plist-get options :require-match) t))
        (should (functionp (plist-get options :state)))))))

(ert-deftest consult-docs-test-files-command-includes-all-roots ()
  "The single listing command receives every root."
  (consult-docs-test--with-roots ((root-a (("a.md" . "a")))
                                  (root-b (("b.org" . "b"))))
    (let ((consult-docs-directories (list root-a root-b))
          (capture (list nil))
          commands)
      (cl-letf (((symbol-function 'consult--read)
                 (consult-docs-test--read-mock nil capture))
                ((symbol-function 'consult-docs--call-rg)
                 (lambda (args)
                   (push args commands)
                   (list :status 0
                         :stderr ""
                         :stdout (concat (file-name-as-directory root-a)
                                         "a.md\0")))))
        (consult-docs))
      (should (= (length commands) 1))
      (let ((arguments (car commands)))
        (should (equal (car arguments) "rg"))
        (should (member "--files" arguments))
        (should (member "--null" arguments))
        (should (member (file-name-as-directory root-a) arguments))
        (should (member (file-name-as-directory root-b) arguments))))))

(ert-deftest consult-docs-test-files-filtering-starts-no-process ()
  "Static candidates are filtered locally without starting a process."
  (consult-docs-test--with-roots ((root (("alpha.md" . "a")
                                         ("beta.md" . "b"))))
    (let* ((consult-docs-directories (list root))
           (capture (list nil)))
      (cl-letf (((symbol-function 'consult--read)
                 (consult-docs-test--read-mock nil capture)))
        (consult-docs))
      (let ((candidates (car (car capture))))
        (should (consp (completion-all-completions
                        "alpha" candidates nil 0)))))))

(ert-deftest consult-docs-test-files-respects-extensions-and-blacklist ()
  "Only configured extensions outside blacklisted directories are listed."
  (consult-docs-test--skip-unless-rg
    (consult-docs-test--with-roots
        ((root (("a.md" . "alpha")
                ("empty.md" . nil)
                ("upper.MD" . "upper")
                ("b.org" . "beta")
                ("skip.txt" . "skip")
                (".git/hidden.md" . "hidden")
                ("node_modules/dependency.md" . "dependency")
                ("__pycache__/cached.md" . "cache")
                ("target/generated.md" . "rust")
                ("build/output.md" . "build")
                (".venv/environment.md" . "venv"))))
      (let* ((consult-docs-directories (list root))
             (files (append (consult-docs--list-files) nil))
             (names (mapcar #'file-name-nondirectory files)))
        (should (member "a.md" names))
        (should (member "empty.md" names))
        (should (member "upper.MD" names))
        (should (member "b.org" names))
        (should-not (member "skip.txt" names))
        (should-not (member "hidden.md" names))
        (should-not (member "dependency.md" names))
        (should-not (member "cached.md" names))
        (should-not (member "generated.md" names))
        (should-not (member "output.md" names))
        (should-not (member "environment.md" names))))))

(ert-deftest consult-docs-test-files-empty-document-listed ()
  "An empty document is listed, proving listing ignores file contents."
  (consult-docs-test--skip-unless-rg
    (consult-docs-test--with-roots ((root (("empty.md" . nil))))
      (let ((consult-docs-directories (list root)))
        (should (equal (append (consult-docs--list-files) nil)
                       (list (expand-file-name "empty.md" root))))))))

(ert-deftest consult-docs-test-files-multiple-roots-exclude-outside ()
  "Documents from all roots are listed, documents outside are not."
  (consult-docs-test--skip-unless-rg
    (consult-docs-test--with-roots ((root-a (("a.md" . "a")))
                                    (root-b (("b.org" . "b")))
                                    (outside (("c.md" . "c"))))
      (let* ((consult-docs-directories (list root-a root-b))
             (files (append (consult-docs--list-files) nil)))
        (should (member (expand-file-name "a.md" root-a) files))
        (should (member (expand-file-name "b.org" root-b) files))
        (should-not (member (expand-file-name "c.md" outside) files))
        (should (= (length files) 2))))))

(ert-deftest consult-docs-test-files-spaces-and-newlines ()
  "Paths with spaces and newlines survive NUL separated parsing."
  (consult-docs-test--skip-unless-rg
    (consult-docs-test--with-roots
        ((root (("with space.md" . "a")
                ("line\nbreak.md" . "b"))))
      (let* ((consult-docs-directories (list root))
             (files (append (consult-docs--list-files) nil)))
        (should (member (expand-file-name "with space.md" root) files))
        (should (member (expand-file-name "line\nbreak.md" root) files))))))

(ert-deftest consult-docs-test-files-no-result ()
  "A search without documents signals a helpful error."
  (consult-docs-test--skip-unless-rg
    (consult-docs-test--with-roots ((root (("only.txt" . "x"))))
      (let ((consult-docs-directories (list root)))
        (should-error (consult-docs--list-files) :type 'user-error)))))

(ert-deftest consult-docs-test-files-process-error ()
  "A failing ripgrep process reports its exit status and standard error."
  (consult-docs-test--with-roots ((root (("a.md" . "x"))))
    (let ((consult-docs-directories (list root)))
      (cl-letf (((symbol-function 'consult-docs--call-rg)
                 (lambda (_args)
                   (list :status 2 :stdout "" :stderr "ripgrep exploded"))))
        (let ((error (should-error (consult-docs--list-files) :type 'user-error)))
          (should (string-match-p "ripgrep exploded"
                                  (error-message-string error))))))))

(ert-deftest consult-docs-test-reader-initial-input ()
  "The optional initial string and history are passed to the reader."
  (consult-docs-test--with-roots ((root (("a.md" . "x"))))
    (let ((consult-docs-directories (list root))
          (capture (list nil)))
      (cl-letf (((symbol-function 'consult--read)
                 (consult-docs-test--read-mock nil capture)))
        (consult-docs "notes"))
      (let ((options (cdr (car capture))))
        (should (equal (plist-get options :initial) "notes"))
        (should (eq (plist-get options :history) 'file-name-history))))))

(ert-deftest consult-docs-test-reader-returns-selection ()
  "The selected candidate is returned unchanged."
  (consult-docs-test--with-roots ((root (("a.md" . "x"))))
    (let* ((consult-docs-directories (list root))
           (selection (expand-file-name "a.md" root)))
      (cl-letf (((symbol-function 'consult--read)
                 (consult-docs-test--read-mock selection nil)))
        (should (equal (consult-docs) selection))))))

;;;; Content search

(ert-deftest consult-docs-test-content-command-single-multi-root ()
  "One ripgrep command covers all roots instead of one command per root."
  (let* ((roots '("/tmp/a/" "/tmp/b/"))
         (command (consult-docs-test--content-command roots nil "needle")))
    (should (equal (car command) "rg"))
    (should (= (seq-count (lambda (argument) (equal argument "rg")) command) 1))
    (should (= (seq-count (lambda (argument) (equal argument "/tmp/a/")) command) 1))
    (should (= (seq-count (lambda (argument) (equal argument "/tmp/b/")) command) 1))
    (should (equal (last command 2) roots))))

(ert-deftest consult-docs-test-content-filters-and-order ()
  "Content commands contain document filters after the Consult arguments."
  (let* ((consult-docs-file-extensions '("md" "org"))
         (consult-docs-excluded-directory-globs '("**/.git/**"))
         (consult-docs-extra-ripgrep-args '("--hidden"))
         (roots '("/tmp/a/"))
         (command (consult-docs-test--content-command roots
                                                      (consult-docs--document-args)
                                                      "needle"))
         (hidden (seq-position command "--hidden"))
         (include (seq-position command "--iglob=*.md"))
         (exclude (seq-position command "--iglob=!**/.git/**")))
    (should (< hidden include))
    (should (< include exclude))
    (should (equal (car (last command)) "/tmp/a/"))))

(ert-deftest consult-docs-test-content-keeps-consult-args ()
  "`consult-ripgrep-args' is not modified globally."
  (let ((consult-ripgrep-args '("rg --null --line-number")))
    (consult-docs-test--content-command '("/tmp/a/") nil "needle")
    (should (equal consult-ripgrep-args '("rg --null --line-number")))))

(ert-deftest consult-docs-test-extra-args-both-commands ()
  "Extra traversal arguments reach both command types as single strings."
  (let ((consult-docs-extra-ripgrep-args '("--hidden" "--glob=*.weird name")))
    (let* ((roots '("/tmp/a with space/"))
           (args (consult-docs--document-args))
           (files (consult-docs--files-command roots args))
           (content (consult-docs-test--content-command roots args "needle")))
      (should (member "--glob=*.weird name" files))
      (should (member "--glob=*.weird name" content))
      (should (member "--hidden" files))
      (should (member "--hidden" content))
      (should (member "/tmp/a with space/" files))
      (should (member "/tmp/a with space/" content)))))

(ert-deftest consult-docs-test-content-delegates-to-consult ()
  "The command delegates to Consult with the roots, initial input and prompt."
  (consult-docs-test--with-roots ((root-a (("a.md" . "hello")))
                                  (root-b (("b.org" . "hello"))))
    (let ((consult-docs-directories (list root-a root-b))
          captured)
      (cl-letf (((symbol-function 'consult--grep)
                 (lambda (prompt make-builder dir initial)
                   (setq captured (list prompt dir initial
                                        (funcall make-builder dir)))))
                ((symbol-function 'consult--grep-lookahead-p)
                  (lambda (&rest _) nil)))
        (consult-ripgrep-docs "hello"))
      (should (equal (nth 0 captured) "Document"))
      (should (equal (nth 1 captured)
                     (list (file-name-as-directory root-a)
                           (file-name-as-directory root-b))))
      (should (equal (nth 2 captured) "hello"))
      (let ((builder (nth 3 captured)))
        (should (functionp builder))
        (let* ((command (car (funcall builder "hello")))
               (roots (list (file-name-as-directory root-a)
                            (file-name-as-directory root-b))))
          (should (equal (seq-filter (lambda (argument)
                                       (member argument roots))
                                     command)
                         roots)))))))

(ert-deftest consult-docs-test-content-validation-before-consult ()
  "Invalid configuration prevents delegation to Consult."
  (let ((consult-docs-directories nil))
    (cl-letf (((symbol-function 'consult--grep)
               (lambda (&rest _) (ert-fail "consult--grep must not run"))))
      (should-error (consult-ripgrep-docs) :type 'user-error))))

(ert-deftest consult-docs-test-content-matches-across-roots ()
  "Content matches are found in documents from every root."
  (consult-docs-test--skip-unless-rg
    (consult-docs-test--with-roots
        ((root-a (("a.md" . "first\nhello alpha\n")))
         (root-b (("b.org" . "hello beta\n")))
         (outside (("c.md" . "hello outside\n"))))
      (let* ((consult-docs-directories (list root-a root-b))
             (configuration (consult-docs--configuration))
             (output (consult-docs-test--run-command
                      (consult-docs-test--content-command
                       (plist-get configuration :roots)
                       (plist-get configuration :args)
                       "hello")))
             (results (consult-docs-test--content-results output))
             (sorted (sort results (lambda (a b) (string< (car a) (car b))))))
        (should (equal sorted
                       (sort (list (list (expand-file-name "a.md" root-a) 2)
                                   (list (expand-file-name "b.org" root-b) 1))
                             (lambda (a b) (string< (car a) (car b))))))
        (should-not (string-match-p (regexp-quote outside) output))))))

(ert-deftest consult-docs-test-content-respects-extensions-and-blacklist ()
  "Content search ignores other extensions and blacklisted directories."
  (consult-docs-test--skip-unless-rg
    (consult-docs-test--with-roots
        ((root (("a.md" . "hello markdown\n")
                ("b.org" . "hello org\n")
                ("c.txt" . "hello text\n")
                (".git/d.md" . "hello git\n")
                ("node_modules/e.md" . "hello modules\n")
                ("__pycache__/f.md" . "hello pycache\n")
                ("target/g.md" . "hello rust\n")
                ("build/h.md" . "hello build\n")
                (".venv/i.md" . "hello venv\n"))))
      (let* ((consult-docs-directories (list root))
             (configuration (consult-docs--configuration))
             (output (consult-docs-test--run-command
                      (consult-docs-test--content-command
                       (plist-get configuration :roots)
                       (plist-get configuration :args)
                       "hello"))))
        (should (string-match-p "hello markdown" output))
        (should (string-match-p "hello org" output))
        (should-not (string-match-p "hello text" output))
        (should-not (string-match-p "hello git" output))
        (should-not (string-match-p "hello modules" output))
        (should-not (string-match-p "hello pycache" output))
        (should-not (string-match-p "hello rust" output))
        (should-not (string-match-p "hello build" output))
        (should-not (string-match-p "hello venv" output))))))

(ert-deftest consult-docs-test-content-hidden-and-ignored ()
  "Extension globs override ignore files; hidden directories stay pruned."
  (consult-docs-test--skip-unless-rg
    (consult-docs-test--with-roots
        ((root (("a.md" . "hello visible\n")
                (".hidden.md" . "hello hidden\n")
                ("ignored.md" . "hello ignored\n")
                (".gitignore" . "ignored.md\n")
                (".hiddendir/b.md" . "hello hiddendir\n")
                (".git/c.md" . "hello git\n"))))
      (let ((consult-docs-directories (list root)))
        ;; Positive extension globs whitelist matches, so files which
        ;; `.gitignore' would exclude and hidden files in a traversed
        ;; directory are searched.  Hidden directories remain pruned
        ;; and the blacklist still wins.
        (let* ((configuration (consult-docs--configuration))
               (output (consult-docs-test--run-command
                        (consult-docs-test--content-command
                         (plist-get configuration :roots)
                         (plist-get configuration :args)
                         "hello"))))
          (should (string-match-p "hello visible" output))
          (should (string-match-p "hello hidden" output))
          (should (string-match-p "hello ignored" output))
          (should-not (string-match-p "hello hiddendir" output))
          (should-not (string-match-p "hello git" output)))
        ;; With `--hidden' the hidden directory is traversed as well.
        (let* ((consult-docs-extra-ripgrep-args '("--hidden"))
               (configuration (consult-docs--configuration))
               (output (consult-docs-test--run-command
                        (consult-docs-test--content-command
                         (plist-get configuration :roots)
                         (plist-get configuration :args)
                         "hello"))))
          (should (string-match-p "hello visible" output))
          (should (string-match-p "hello hiddendir" output))
          (should-not (string-match-p "hello git" output)))))))

(ert-deftest consult-docs-test-content-custom-extensions-live ()
  "Custom extensions take effect without restarting Emacs."
  (consult-docs-test--skip-unless-rg
    (consult-docs-test--with-roots
        ((root (("a.md" . "hello markdown\n")
                ("b.markdown" . "hello markdown-long\n"))))
      (let ((consult-docs-directories (list root)))
        (let* ((configuration (consult-docs--configuration))
               (output (consult-docs-test--run-command
                        (consult-docs-test--content-command
                         (plist-get configuration :roots)
                         (plist-get configuration :args)
                         "hello"))))
          (should (string-match-p "hello markdown\n" output))
          (should-not (string-match-p "hello markdown-long" output)))
        (let* ((consult-docs-file-extensions '("markdown"))
               (configuration (consult-docs--configuration))
               (output (consult-docs-test--run-command
                        (consult-docs-test--content-command
                         (plist-get configuration :roots)
                         (plist-get configuration :args)
                         "hello"))))
          (should (string-match-p "hello markdown-long" output))
          (should-not (string-match-p "hello markdown\n" output)))))))

(ert-deftest consult-docs-test-content-no-symlink-following ()
  "Directory symlinks are not followed during content or filename search."
  (consult-docs-test--skip-unless-rg
    (consult-docs-test--with-roots ((root (("a.md" . "hello local\n")))
                                    (outside (("secret.md" . "hello secret\n"))))
      (make-symbolic-link outside (expand-file-name "linked" root))
      (let* ((consult-docs-directories (list root))
             (configuration (consult-docs--configuration))
             (args (plist-get configuration :args))
             (output (consult-docs-test--run-command
                      (consult-docs-test--content-command
                       (plist-get configuration :roots) args "hello")))
             (files (append (consult-docs--list-files) nil)))
        (should (string-match-p "hello local" output))
        (should-not (string-match-p "hello secret" output))
        (should-not (member (expand-file-name "secret.md" outside) files))))))

(ert-deftest consult-docs-test-filename-uppercase-extension ()
  "Case-insensitive inclusion globs match uppercase extensions."
  (consult-docs-test--skip-unless-rg
    (consult-docs-test--with-roots ((root (("NOTES.MD" . "x"))))
      (let ((consult-docs-directories (list root)))
        (should (member (expand-file-name "NOTES.MD" root)
                        (append (consult-docs--list-files) nil)))))))

(provide 'consult-docs-test)
;;; consult-docs-test.el ends here
