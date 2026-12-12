# Architecture

`consult-docs` provides two Consult-based commands over the same
whitelist of directories:

| Command | Question it answers | Ripgrep work |
| --- | --- | --- |
| `consult-docs` | Which document files exist? | one `rg --files` listing per invocation |
| `consult-ripgrep-docs` | Which documents contain this text? | one multi-root content search per debounced query |

## Responsibilities

`consult-docs.el` owns:

- validation and normalization of the configuration;
- construction of the ripgrep argument lists;
- the synchronous filename listing used by `consult-docs`;
- delegation of content search to Consult's asynchronous machinery.

Consult owns candidate display, completion filtering, highlighting,
preview, history and jump-to-line behavior. The package never builds a
shell command string; every command is an argument list, so paths with
spaces or shell metacharacters stay intact.

## Configuration

| Variable | Default | Role |
| --- | --- | --- |
| `consult-docs-directories` | `nil` | Mandatory whitelist of searchable directories |
| `consult-docs-file-extensions` | `("md" "org")` | Literal extensions, matched case-insensitively |
| `consult-docs-excluded-directory-globs` | VCS, dependency, cache and build trees (see below) | Negated globs applied last |

Default blacklist:

```elisp
("**/.git" "**/.hg" "**/.svn" "**/.bzr"
 "**/node_modules" "**/vendor"
 "**/__pycache__" "**/.mypy_cache" "**/.pytest_cache"
 "**/.ruff_cache" "**/.tox" "**/.venv" "**/venv"
 "**/target" "**/build" "**/dist" "**/out" "**/_build"
 "**/coverage" "**/.next" "**/eln-cache")
```
| `consult-docs-extra-ripgrep-args` | `nil` | Extra traversal flags shared by both commands |

An empty whitelist is a `user-error`. There is deliberately no fallback
to `/`, to the home directory or to `default-directory`, so a
misconfiguration cannot start a machine-wide search.

Validation happens before any process starts:

1. `rg` must be found in `exec-path`.
2. Roots are expanded, truename-canonicalized and required to be
   readable directories; all invalid entries are reported together.
3. Duplicate roots are removed, and a root already covered by a
   retained ancestor is dropped.
4. Extensions have an optional leading dot stripped, are checked for
   emptiness, path separators, whitespace and glob metacharacters, and
   are deduplicated case-insensitively.

## Argument construction

`consult-docs--document-args` always produces, in order:

```
extra args, then --iglob=*.EXT for every extension, then negated exclusions
```

The exclusions come last so a blacklist entry can never be re-included
by an inclusion glob or by `consult-docs-extra-ripgrep-args`.

### Filename listing

```
rg --files --null [extra args] [--iglob=*.EXT ...] [--iglob=!GLOB ...] ROOTS...
```

`--null` keeps file names containing newlines parseable, and no
content-output options (`--line-number`, `--max-columns`, `-e`, …) are
inherited from `consult-ripgrep-args`.

`consult-docs` runs this command once, synchronously, and hands the
resulting absolute paths to `consult--read`. Typing in the minibuffer
only filters that list locally; no further process runs and no file
content is read. The listing is intentionally not cached in 0.1.0.

### Content search

```
consult-ripgrep-args + [extra args] + [include globs] + [exclude globs]
```

`consult-docs--content-builder` binds `consult-ripgrep-args` dynamically
and calls Consult's own ripgrep builder, so regexp translation,
smart-case handling, output parsing, preview and process cancellation
are unchanged and the global value is never mutated.

The filters are injected as one quoted list expression, because
`consult--build-args` splits string arguments on whitespace and would
otherwise corrupt an argument such as `--glob=*.weird name`.

`consult-ripgrep-docs` passes every root in a single invocation of
`consult--grep`. Consult therefore starts one ripgrep process per
debounced query over all roots, not one process per root, and cancels
obsolete processes when the input changes.

## Ignore semantics

Extension filtering uses positive `--iglob` patterns. Ripgrep gives
those globs precedence over ignore files, which means:

- documents that a `.gitignore` would exclude are still searched;
- hidden files directly inside a traversed directory are included;
- hidden *directories* are still pruned on their own;
- the negated exclusion globs are applied last and always win.

Because the ignore files are effectively bypassed for matching
documents, the exclusion list is the main performance guard. Its
defaults name directories (for example `**/node_modules`), which lets
ripgrep prune the whole subtree instead of visiting each file.

Users who need hidden directories as well can add:

```elisp
(setq consult-docs-extra-ripgrep-args '("--hidden"))
```

Ripgrep does not follow directory symlinks unless `--follow` is passed,
so a search cannot escape the whitelisted roots.

## Data flow

```
consult-docs
  configuration
    -> validation (roots, extensions, rg)
    -> one rg --files --null process
    -> absolute path list
    -> local completion filtering
    -> preview / open file

consult-ripgrep-docs
  configuration
    -> validation (roots, extensions, rg)
    -> consult--grep with all roots
    -> one rg process per debounced query
    -> match candidates
    -> preview / jump to line
```
