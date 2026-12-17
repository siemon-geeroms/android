#!/usr/bin/env bash
set -euo pipefail

TARGET_BRANCH="${TODO_APK_TARGET_BRANCH:-SGE/todo-apk}"
MODE="both"
NO_STRICT_MODE=0
DO_FETCH=0
NO_MERGE=0
DRY_RUN=0
OUT_DIR=""
WORKTREE_DIR="${TODO_APK_WORKTREE:-${XDG_CACHE_HOME:-$HOME/.cache}/ha-android-todo-apk-worktree}"
WORKTREE_EXPLICIT=0
EXTRA_ARGS=()

usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS] [-- GRADLE_ARGS...]

Refreshes '${TARGET_BRANCH}' from both to-do feature branches and builds debug
APK(s) from '${TARGET_BRANCH}' without disturbing your active checkout.

Options:
  --both             Build Wear OS and Phone full debug APKs (default)
  --wear             Build only Wear OS debug APK (:wear:assembleDebug)
  --app              Build only Phone full debug APK (:app:assembleFullDebug)
  --app-minimal      Build only Phone minimal debug APK (:app:assembleMinimalDebug)
  --no-strict-mode   Pass -PnoStrictMode to Gradle
  --fetch            Fetch source branches from remote before merging
  --no-merge         Skip running merge-todo-apk.sh before building
  --out <dir>        Copy built APKs to <dir> (default: <repo>/apk-output)
  --worktree <dir>   Persistent detached worktree directory when not building in-place
  --dry-run          Prepare merge/worktree and print the Gradle command without running it
  -h, --help         Show this help message and exit
  --                 Pass remaining arguments directly to ./gradlew
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --both)
      MODE="both"
      shift
      ;;
    --wear)
      MODE="wear"
      shift
      ;;
    --app)
      MODE="app"
      shift
      ;;
    --app-minimal)
      MODE="app-minimal"
      shift
      ;;
    --no-strict-mode)
      NO_STRICT_MODE=1
      shift
      ;;
    --fetch)
      DO_FETCH=1
      shift
      ;;
    --no-merge)
      NO_MERGE=1
      shift
      ;;
    --out)
      if [[ $# -lt 2 ]]; then
        printf 'Error: --out requires a directory argument.\n' >&2
        exit 1
      fi
      OUT_DIR="$2"
      shift 2
      ;;
    --worktree)
      if [[ $# -lt 2 ]]; then
        printf 'Error: --worktree requires a directory argument.\n' >&2
        exit 1
      fi
      WORKTREE_DIR="$2"
      WORKTREE_EXPLICIT=1
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --)
      shift
      EXTRA_ARGS+=("$@")
      break
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'Error: Unknown option: %s\n' "$1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if ! git rev-parse --git-common-dir >/dev/null 2>&1; then
  case "$SCRIPT_DIR" in
    */.git/todo-apk|*/scripts/todo-apk)
      cd "$SCRIPT_DIR/../.."
      ;;
  esac
fi

GIT_COMMON_DIR="$(cd "$(git rev-parse --git-common-dir)" && pwd)"
if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  cd "$(dirname "$GIT_COMMON_DIR")"
fi

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX

REPO_ROOT="$(cd "$(git rev-parse --show-toplevel)" && pwd)"
MAIN_ROOT=""
if [[ "$(basename "$GIT_COMMON_DIR")" == ".git" ]]; then
  MAIN_ROOT="$(dirname "$GIT_COMMON_DIR")"
fi

if [[ "$NO_MERGE" -eq 0 ]]; then
  MERGE_SCRIPT="${SCRIPT_DIR}/merge-todo-apk.sh"
  if [[ ! -x "$MERGE_SCRIPT" && -x "${GIT_COMMON_DIR}/todo-apk/merge-todo-apk.sh" ]]; then
    MERGE_SCRIPT="${GIT_COMMON_DIR}/todo-apk/merge-todo-apk.sh"
  fi
  MERGE_ARGS=()
  if [[ "$DO_FETCH" -eq 1 ]]; then
    MERGE_ARGS+=(--fetch)
  fi
  "$MERGE_SCRIPT" ${MERGE_ARGS[@]+"${MERGE_ARGS[@]}"}
fi

if ! git show-ref --verify --quiet "refs/heads/${TARGET_BRANCH}"; then
  printf 'Error: Branch %s does not exist. Run merge-todo-apk.sh first.\n' "$TARGET_BRANCH" >&2
  exit 1
fi
TARGET_SHA="$(git rev-parse "refs/heads/${TARGET_BRANCH}^{commit}")"

CURRENT_BRANCH="$(git -C "$REPO_ROOT" symbolic-ref --short HEAD 2>/dev/null || true)"
if [[ "$WORKTREE_EXPLICIT" -eq 0 && "$CURRENT_BRANCH" == "$TARGET_BRANCH" && -z "$(git -C "$REPO_ROOT" status --porcelain)" ]]; then
  BUILD_DIR="$REPO_ROOT"
else
  BUILD_DIR="$WORKTREE_DIR"
  git worktree prune >/dev/null 2>&1 || true

  wt_common=""
  if [[ -e "${WORKTREE_DIR}/.git" ]]; then
    wt_common="$(git -C "$WORKTREE_DIR" rev-parse --git-common-dir 2>/dev/null || true)"
    if [[ -n "$wt_common" ]]; then
      wt_common="$(cd "$WORKTREE_DIR" && cd "$wt_common" && pwd)"
    fi
  fi

  if [[ -n "$wt_common" && "$wt_common" == "$GIT_COMMON_DIR" ]]; then
    git -C "$WORKTREE_DIR" checkout --detach --force --quiet "$TARGET_SHA"
    git -C "$WORKTREE_DIR" reset --hard --quiet "$TARGET_SHA"
  elif [[ -e "$WORKTREE_DIR" ]]; then
    printf 'Error: Worktree path %s already exists and is not a worktree of this repository.\n' "$WORKTREE_DIR" >&2
    exit 1
  else
    mkdir -p "$(dirname "$WORKTREE_DIR")"
    git worktree add --detach --quiet "$WORKTREE_DIR" "$TARGET_SHA"
  fi
fi

sync_if_changed() {
  local src="$1"
  local dst="$2"
  if [[ -f "$src" ]]; then
    if [[ ! -f "$dst" ]] || ! cmp -s "$src" "$dst"; then
      mkdir -p "$(dirname "$dst")"
      cp "$src" "$dst"
    fi
  fi
}

if [[ "$BUILD_DIR" != "$REPO_ROOT" ]]; then
  for rel in local.properties app/google-services.json wear/google-services.json automotive/google-services.json; do
    if [[ -f "${REPO_ROOT}/${rel}" ]]; then
      sync_if_changed "${REPO_ROOT}/${rel}" "${BUILD_DIR}/${rel}"
    elif [[ -n "$MAIN_ROOT" && -f "${MAIN_ROOT}/${rel}" ]]; then
      sync_if_changed "${MAIN_ROOT}/${rel}" "${BUILD_DIR}/${rel}"
    fi
  done
fi

for mod in app wear automotive; do
  if [[ ! -f "${BUILD_DIR}/${mod}/google-services.json" && -f "${BUILD_DIR}/.github/mock-google-services.json" ]]; then
    cp "${BUILD_DIR}/.github/mock-google-services.json" "${BUILD_DIR}/${mod}/google-services.json"
  fi
done

DEFAULT_OUT_DIR="${REPO_ROOT}/apk-output"
if [[ -z "$OUT_DIR" ]]; then
  OUT_DIR="$DEFAULT_OUT_DIR"
fi

if [[ "$OUT_DIR" == "$DEFAULT_OUT_DIR" ]]; then
  mkdir -p "${GIT_COMMON_DIR}/info"
  EXCLUDE_FILE="${GIT_COMMON_DIR}/info/exclude"
  if [[ ! -f "$EXCLUDE_FILE" ]] || ! grep -Fqx '/apk-output/' "$EXCLUDE_FILE"; then
    printf '/apk-output/\n' >> "$EXCLUDE_FILE"
  fi
fi

GRADLE_TASKS=()
APK_PAIRS=()
case "$MODE" in
  both)
    GRADLE_TASKS=(:wear:assembleDebug :app:assembleFullDebug)
    APK_PAIRS=(
      "wear/build/outputs/apk/debug/wear-debug.apk:wear-debug.apk"
      "app/build/outputs/apk/full/debug/app-full-debug.apk:app-full-debug.apk"
    )
    ;;
  wear)
    GRADLE_TASKS=(:wear:assembleDebug)
    APK_PAIRS=("wear/build/outputs/apk/debug/wear-debug.apk:wear-debug.apk")
    ;;
  app)
    GRADLE_TASKS=(:app:assembleFullDebug)
    APK_PAIRS=("app/build/outputs/apk/full/debug/app-full-debug.apk:app-full-debug.apk")
    ;;
  app-minimal)
    GRADLE_TASKS=(:app:assembleMinimalDebug)
    APK_PAIRS=("app/build/outputs/apk/minimal/debug/app-minimal-debug.apk:app-minimal-debug.apk")
    ;;
esac

if [[ "$NO_STRICT_MODE" -eq 1 ]]; then
  EXTRA_ARGS+=(-PnoStrictMode)
fi

if [[ "$DRY_RUN" -eq 1 ]]; then
  printf 'Dry run:\n'
  printf '  Target branch : %s (%s)\n' "$TARGET_BRANCH" "${TARGET_SHA:0:8}"
  printf '  Build dir     : %s\n' "$BUILD_DIR"
  printf '  Output dir    : %s\n' "$OUT_DIR"
  printf '  Command       : (cd %q && ./gradlew' "$BUILD_DIR"
  for arg in "${GRADLE_TASKS[@]}" ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"}; do
    printf ' %q' "$arg"
  done
  printf ')\n'
  printf '  Expected APKs :\n'
  for pair in "${APK_PAIRS[@]}"; do
    printf '    - %s/%s\n' "$OUT_DIR" "${pair#*:}"
  done
  exit 0
fi

mkdir -p "$OUT_DIR"

printf 'Building from %s (%s) in %s...\n' "$TARGET_BRANCH" "${TARGET_SHA:0:8}" "$BUILD_DIR"
(cd "$BUILD_DIR" && ./gradlew "${GRADLE_TASKS[@]}" ${EXTRA_ARGS[@]+"${EXTRA_ARGS[@]}"})

BUILT_SUMMARY=""
for pair in "${APK_PAIRS[@]}"; do
  src_rel="${pair%%:*}"
  dst_name="${pair#*:}"
  src_apk="${BUILD_DIR}/${src_rel}"
  dst_apk="${OUT_DIR}/${dst_name}"
  if [[ ! -f "$src_apk" ]]; then
    printf 'Error: Expected APK not found at %s\n' "$src_apk" >&2
    exit 1
  fi
  cp "$src_apk" "$dst_apk"
  size_bytes="$(wc -c < "$dst_apk" | tr -d ' ')"
  BUILT_SUMMARY="${BUILT_SUMMARY}  - ${dst_apk} (${size_bytes} bytes)"$'\n'
done

TRAILERS="$(git log -n 2 --format=%B "$TARGET_SHA" | tr -d '\r' | grep -E '^Todo-Apk-Source-(Tile|App): ' || true)"
{
  printf 'Built at      : %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf 'Target branch : %s\n' "$TARGET_BRANCH"
  printf 'Target commit : %s\n' "$TARGET_SHA"
  if [[ -n "$TRAILERS" ]]; then
    printf '%s\n' "$TRAILERS"
  fi
  printf 'APKs:\n%s' "$BUILT_SUMMARY"
} > "${OUT_DIR}/build-info.txt"

printf '\nBuild complete. Output files:\n%s  - %s/build-info.txt\n' "$BUILT_SUMMARY" "$OUT_DIR"
