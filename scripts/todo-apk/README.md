# Local `todo-apk` Auto-Merge & APK Build Toolkit

This local toolkit combines the two Wear OS to-do feature branches into a
single local integration branch (`SGE/todo-apk`) without modifying `main`,
`SGE/todo-list-tile` (PR #7910), or `SGE/todo-lists-app` (PR #8082), and
without requiring any GitHub Actions workflows.

## Branches

- Source 1: `SGE/todo-list-tile`
- Source 2: `SGE/todo-lists-app`
- Combined target: `SGE/todo-apk`

## Setup on Any Machine

The toolkit lives both in `.git/todo-apk/` (branch-independent, outside git
tracking) and in `scripts/todo-apk/` on `SGE/todo-apk`. On another PC:

```bash
git fetch origin
git checkout SGE/todo-apk
./scripts/todo-apk/install-hooks.sh
```

Ensure both feature branches are available locally or fetched from `origin`:

```bash
git config --add remote.origin.fetch '+refs/heads/SGE/*:refs/remotes/origin/SGE/*'
git fetch origin
```

## How Auto-Merge Works

`install-hooks.sh` adds managed blocks to `.git/hooks/post-commit`,
`.git/hooks/post-merge`, and `.git/hooks/post-rewrite`.

Whenever you commit, pull/merge, amend, or rebase while on `SGE/todo-list-tile`
or `SGE/todo-lists-app`:

1. `merge-todo-apk.sh` skips work immediately if `SGE/todo-apk` already records
   the exact source commit SHAs (`Todo-Apk-Source-Tile` and
   `Todo-Apk-Source-App`).
2. Otherwise, it creates an isolated temporary detached worktree, merges both
   branches (`--no-ff`), commits `scripts/todo-apk/` on top, and updates
   `SGE/todo-apk` without touching your current branch or working tree.

### Conflict Handling

- **Known dual additions** (`ChangelogContent.kt`, `strings_changelog.xml`,
  `strings.xml`): resolved automatically via three-way `diff3` **only** when the
  common base section of the conflict hunk is empty, concatenating both entries.
- **Changelog reference PNGs** (`ChangelogScreenshotTest/*.png`): resolved with
  `--ours` (screenshot test reference images are not packaged into APKs).
- **Any other conflict** (or any non-empty-base conflict): fails loudly with a
  warning on `stderr` and leaves `SGE/todo-apk` untouched at its previous good
  commit. Your commit/rebase on the feature branch still succeeds.

## Building Debug APKs

Run from any branch (`main`, `SGE/todo-list-tile`, `SGE/todo-lists-app`, or
`SGE/todo-apk`):

```bash
.git/todo-apk/build-apk.sh             # Merge if needed + build Wear & Phone APKs
.git/todo-apk/build-apk.sh --wear      # Build only :wear:assembleDebug
.git/todo-apk/build-apk.sh --app       # Build only :app:assembleFullDebug
.git/todo-apk/build-apk.sh --fetch     # Fetch from origin before merging & building
.git/todo-apk/build-apk.sh --no-merge  # Build current SGE/todo-apk without merging
.git/todo-apk/build-apk.sh --dry-run   # Print build directory and Gradle command
```

Outputs are copied to `./apk-output/` (ignored via `.git/info/exclude`), along
with `build-info.txt` recording the exact source commit SHAs.

When you are not currently on a clean `SGE/todo-apk` checkout, `build-apk.sh`
builds in a persistent detached worktree at
`~/.cache/ha-android-todo-apk-worktree` (override via `--worktree` or
`TODO_APK_WORKTREE`) so Gradle build caches stay warm across rebuilds.

Building requires the project's configured JDK (JDK 25) and Android SDK
(`compileSdk` 37.2 / build-tools).

## Skipping or Uninstalling

Skip the auto-merge hook for a single git command:

```bash
TODO_APK_SKIP_HOOK=1 git commit -m "WIP"
```

Remove the managed hook blocks and `.git/todo-apk/`:

```bash
.git/todo-apk/install-hooks.sh --uninstall
```
