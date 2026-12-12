# Changelog

## 0.1.0

Initial release.

### Added

- `consult-docs`: select and open a Markdown or Org document by file
  name. One `rg --files --null` listing runs per invocation, and the
  resulting paths are filtered locally in the minibuffer.
- `consult-ripgrep-docs`: full-text search over the same documents
  using Consult's asynchronous ripgrep machinery, with one multi-root
  process per debounced query.
- `consult-docs-directories`: mandatory whitelist of searchable
  directories. An empty whitelist signals an error instead of falling
  back to `/`, the home directory or `default-directory`.
- `consult-docs-file-extensions`: configurable document extensions,
  defaulting to `("md" "org")`. Extensions are matched
  case-insensitively.
- `consult-docs-excluded-directory-globs`: blacklist applied after all
  inclusion filters. The defaults prune VCS metadata (`.git`, `.hg`,
  `.svn`, `.bzr`), dependency trees (`node_modules`, `vendor`), Python
  caches and environments (`__pycache__`, `.mypy_cache`,
  `.pytest_cache`, `.ruff_cache`, `.tox`, `.venv`, `venv`), Rust build
  output (`target`) and common build artifacts (`build`, `dist`, `out`,
  `_build`, `coverage`, `.next`, `eln-cache`).
- `consult-docs-extra-ripgrep-args`: shared traversal flags, for example
  `("--hidden")`.

### License

- Released under the GNU General Public License, version 3 or any
  later version (`GPL-3.0-or-later`). The full text is in `LICENSE`.

### Notes

- Extension filters are positive ripgrep globs, which take precedence
  over ignore files. Matching hidden files and git-ignored documents
  are therefore searched, while hidden directories remain pruned.
- Roots are canonicalized, and nested or duplicate roots are collapsed
  so that no document is reported twice.
- Directory symlinks are not followed.
- ERT tests cover validation, argument construction, filename listing
  and content search; real-process tests are skipped when `rg` is not
  installed.
