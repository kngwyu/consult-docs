# consult-docs

[![CI](https://github.com/kngwyu/consult-docs/actions/workflows/ci.yml/badge.svg)](https://github.com/k
 ngwyu/consult-docs/actions/workflows/ci.yml)

Search files from the documents directory you specified.

Requires [consult](https://github.com/minad/consult) and [ripgrep](https://github.com/BurntSushi/ripgrep).

## Provided Functions

- consult-docs
  - Search document **filenames**.
- consult-ripgrep-docs
  - Search document **contents**
  - Similar to consult-ripgrep, but works for all documents (`.md` and `.org` files by default) in the listed directories.

## Install and configuration

With [use-package](https://jwiegley.github.io/use-package/) and [straight](https://github.com/radian-software/straight.el):

```
(use-package consult-docs
  :straight (:type git :host github :repo "kngwyu/consult-docs")
  :after consult
  :custom
  ;; Mandatory: Set white list
  (consult-docs-directories
   (list (expand-file-name "~/Documents")
         (expand-file-name "~/Notes")))
  :config
  ;; Add globs to the black list
  (setq consult-docs-excluded-directory-globs
        (append consult-docs-excluded-directory-globs '("**/archive")))
  :bind
  ;; Your favorite key bind
  (("M-s d d" . consult-docs)
   ("M-s d g" . consult-ripgrep-docs)))
```

The default black list includes some common build cache and build directories. Check the source for that.

## Similar Packages

- [consult-notes](https://codeberg.org/mclear-tools/consult-notes)
  - better org-mode integration
- [consult-org-roam](https://github.com/jgru/consult-org-roam)
  - for org-roam users

## LICENSE

GPL 3.0
