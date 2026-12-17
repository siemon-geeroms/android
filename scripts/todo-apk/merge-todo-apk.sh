#!/usr/bin/env bash
set -euo pipefail

TILE_BRANCH="${TODO_APK_TILE_BRANCH:-SGE/todo-list-tile}"
APP_BRANCH="${TODO_APK_APP_BRANCH:-SGE/todo-lists-app}"
TARGET_BRANCH="${TODO_APK_TARGET_BRANCH:-SGE/todo-apk}"
REMOTE="${TODO_APK_REMOTE:-origin}"

DO_FETCH=0
DO_FORCE=0
QUIET=0
NO_SCRIPTS_COMMIT=0

usage() {
  cat <<EOF
Usage: $(basename "$0") [OPTIONS]

Merges '${TILE_BRANCH}' and '${APP_BRANCH}' into '${TARGET_BRANCH}' in an
isolated temporary worktree without modifying your active branch or working tree.

Options:
  --fetch               Fetch source branches from '${REMOTE}' before merging
  --force               Rebuild '${TARGET_BRANCH}' even if source SHAs already match
  --quiet               Suppress informational output (errors/warnings still print)
  --no-scripts-commit   Skip adding scripts/todo-apk/ on top of the merge commit
  -h, --help            Show this help message and exit

Environment overrides:
  TODO_APK_TILE_BRANCH   Default: SGE/todo-list-tile
  TODO_APK_APP_BRANCH    Default: SGE/todo-lists-app
  TODO_APK_TARGET_BRANCH Default: SGE/todo-apk
  TODO_APK_REMOTE        Default: origin
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --fetch)
      DO_FETCH=1
      shift
      ;;
    --force)
      DO_FORCE=1
      shift
      ;;
    --quiet)
      QUIET=1
      shift
      ;;
    --no-scripts-commit)
      NO_SCRIPTS_COMMIT=1
      shift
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

log_info() {
  if [[ "$QUIET" -eq 0 ]]; then
    printf '%s\n' "$*"
  fi
}

log_err() {
  printf 'Error: %s\n' "$*" >&2
}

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

# Clear hook-inherited git environment variables so worktree commands target the right repo/worktree.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX

if [[ "$DO_FETCH" -eq 1 ]]; then
  log_info "Fetching ${TILE_BRANCH} and ${APP_BRANCH} from ${REMOTE}..."
  git fetch "$REMOTE" \
    "refs/heads/${TILE_BRANCH}:refs/remotes/${REMOTE}/${TILE_BRANCH}" \
    "refs/heads/${APP_BRANCH}:refs/remotes/${REMOTE}/${APP_BRANCH}"
fi

resolve_branch_ref() {
  local branch="$1"
  local local_ref="refs/heads/${branch}"
  local remote_ref="refs/remotes/${REMOTE}/${branch}"
  local has_local=0
  local has_remote=0
  local local_sha=""
  local remote_sha=""

  if git show-ref --verify --quiet "$local_ref"; then
    has_local=1
    local_sha="$(git rev-parse "$local_ref")"
  fi
  if git show-ref --verify --quiet "$remote_ref"; then
    has_remote=1
    remote_sha="$(git rev-parse "$remote_ref")"
  fi

  if [[ "$has_local" -eq 1 && "$has_remote" -eq 1 ]]; then
    if [[ "$local_sha" != "$remote_sha" ]]; then
      if git merge-base --is-ancestor "$local_sha" "$remote_sha"; then
        if [[ "$QUIET" -eq 0 ]]; then
          printf 'Note: %s (%s) is ahead of %s (%s); using %s.\n' \
            "$remote_ref" "${remote_sha:0:8}" "$local_ref" "${local_sha:0:8}" "$remote_ref" >&2
        fi
        printf '%s\n' "$remote_ref"
        return 0
      fi
    fi
    printf '%s\n' "$local_ref"
    return 0
  elif [[ "$has_local" -eq 1 ]]; then
    printf '%s\n' "$local_ref"
    return 0
  elif [[ "$has_remote" -eq 1 ]]; then
    printf '%s\n' "$remote_ref"
    return 0
  else
    log_err "Branch '${branch}' not found at ${local_ref} or ${remote_ref}."
    return 1
  fi
}

TILE_REF="$(resolve_branch_ref "$TILE_BRANCH")"
APP_REF="$(resolve_branch_ref "$APP_BRANCH")"
TILE_SHA="$(git rev-parse "${TILE_REF}^{commit}")"
APP_SHA="$(git rev-parse "${APP_REF}^{commit}")"

if [[ "$DO_FORCE" -eq 0 ]] && git show-ref --verify --quiet "refs/heads/${TARGET_BRANCH}"; then
  recent_msgs="$(git log -n 2 --format=%B "refs/heads/${TARGET_BRANCH}" | tr -d '\r')"
  if printf '%s\n' "$recent_msgs" | grep -Fqx "Todo-Apk-Source-Tile: ${TILE_SHA}" && \
     printf '%s\n' "$recent_msgs" | grep -Fqx "Todo-Apk-Source-App: ${APP_SHA}"; then
    log_info "${TARGET_BRANCH} is already up to date (tile=${TILE_SHA:0:8}, app=${APP_SHA:0:8})."
    exit 0
  fi
fi

# Check if TARGET_BRANCH is checked out in any worktree and ensure it is clean before proceeding.
TARGET_WT=""
current_wt=""
while IFS= read -r line || [[ -n "$line" ]]; do
  line="${line%$'\r'}"
  case "$line" in
    worktree\ *)
      current_wt="${line#worktree }"
      ;;
    branch\ *)
      if [[ "${line#branch }" == "refs/heads/${TARGET_BRANCH}" ]]; then
        TARGET_WT="$current_wt"
      fi
      ;;
    "")
      current_wt=""
      ;;
  esac
done < <(git worktree list --porcelain)

if [[ -n "$TARGET_WT" ]]; then
  if [[ -n "$(git -C "$TARGET_WT" status --porcelain)" ]]; then
    log_err "Target branch '${TARGET_BRANCH}' is currently checked out in '${TARGET_WT}' with uncommitted changes."
    log_err "Commit, stash, or clean those changes (or switch branches) before updating '${TARGET_BRANCH}'."
    exit 1
  fi
fi

TMP_DIR="$(mktemp -d)"
TMP_WT="${TMP_DIR}/wt-$$"
NO_HOOKS="${TMP_DIR}/no-hooks"
mkdir -p "$NO_HOOKS"

cleanup() {
  git worktree remove --force "$TMP_WT" >/dev/null 2>&1 || true
  git worktree prune >/dev/null 2>&1 || true
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT INT TERM

export TODO_APK_HOOK_RUNNING=1

git -c core.hooksPath="$NO_HOOKS" worktree add --detach --quiet "$TMP_WT" "$TILE_SHA"

GIT_ID_ARGS=()
if [[ -z "$(git config user.name || true)" || -z "$(git config user.email || true)" ]]; then
  GIT_ID_ARGS=(-c user.name=todo-apk -c user.email=todo-apk@local)
fi

resolve_dual_addition() {
  local wt="$1"
  local path="$2"

  if ! git -C "$wt" cat-file -e ":1:${path}" 2>/dev/null || \
     ! git -C "$wt" cat-file -e ":2:${path}" 2>/dev/null || \
     ! git -C "$wt" cat-file -e ":3:${path}" 2>/dev/null; then
    return 1
  fi

  local base_f="${TMP_DIR}/merge_base"
  local ours_f="${TMP_DIR}/merge_ours"
  local theirs_f="${TMP_DIR}/merge_theirs"
  local diff3_f="${TMP_DIR}/merge_diff3"
  local resolved_f="${TMP_DIR}/merge_resolved"

  git -C "$wt" show ":1:${path}" > "$base_f"
  git -C "$wt" show ":2:${path}" > "$ours_f"
  git -C "$wt" show ":3:${path}" > "$theirs_f"

  git merge-file --diff3 -L ours -L base -L theirs -p "$ours_f" "$base_f" "$theirs_f" > "$diff3_f" || true

  if ! awk '
    BEGIN {
      state = "normal"
      ours_buf = ""
      theirs_buf = ""
      err = 0
    }
    {
      if ($0 == "<<<<<<< ours") {
        if (state != "normal") { err = 1; exit 2 }
        state = "ours"
        ours_buf = ""
        theirs_buf = ""
        next
      }
      if ($0 == "||||||| base") {
        if (state != "ours") { err = 1; exit 2 }
        state = "base"
        next
      }
      if ($0 == "=======") {
        if (state != "base") { err = 1; exit 2 }
        state = "theirs"
        next
      }
      if ($0 == ">>>>>>> theirs") {
        if (state != "theirs") { err = 1; exit 2 }
        printf "%s%s", ours_buf, theirs_buf
        state = "normal"
        ours_buf = ""
        theirs_buf = ""
        next
      }
      if (state == "normal") {
        print $0
      } else if (state == "ours") {
        ours_buf = ours_buf $0 "\n"
      } else if (state == "base") {
        err = 1
        exit 2
      } else if (state == "theirs") {
        theirs_buf = theirs_buf $0 "\n"
      }
    }
    END {
      if (err != 0 || state != "normal") {
        exit 2
      }
    }
  ' "$diff3_f" > "$resolved_f"; then
    return 1
  fi

  if grep -Eq '^(<<<<<<<|=======$|>>>>>>>)' "$resolved_f"; then
    return 1
  fi

  cp "$resolved_f" "${wt}/${path}"
  git -C "$wt" add -- "$path"
}

merge_log="${TMP_DIR}/merge.log"
merge_rc=0
git -C "$TMP_WT" -c core.hooksPath="$NO_HOOKS" merge --no-ff --no-commit "$APP_SHA" >"$merge_log" 2>&1 || merge_rc=$?

if [[ "$merge_rc" -ne 0 ]]; then
  UNRESOLVED=()
  unmerged_count=0
  unmerged_file="${TMP_DIR}/unmerged.z"
  git -C "$TMP_WT" diff -z --name-only --diff-filter=U > "$unmerged_file"

  while IFS= read -r -d '' path; do
    unmerged_count=$((unmerged_count + 1))
    case "$path" in
      app/src/screenshotTestDefaultFullDebug/reference/io/homeassistant/companion/android/changelog/ChangelogScreenshotTest/*.png)
        git -C "$TMP_WT" checkout --ours -- "$path"
        git -C "$TMP_WT" add -- "$path"
        ;;
      app/src/main/kotlin/io/homeassistant/companion/android/changelog/ChangelogContent.kt | \
      common/src/main/res/values/strings_changelog.xml | \
      common/src/main/res/values/strings.xml)
        if ! resolve_dual_addition "$TMP_WT" "$path"; then
          UNRESOLVED+=("$path")
        fi
        ;;
      *)
        UNRESOLVED+=("$path")
        ;;
    esac
  done < "$unmerged_file"

  if [[ "$unmerged_count" -eq 0 ]]; then
    log_err "Merge failed unexpectedly:"
    cat "$merge_log" >&2
    exit 1
  fi

  if [[ -n "${UNRESOLVED[*]:-}" ]]; then
    log_err "Automatic merge of ${TILE_BRANCH} (${TILE_SHA:0:8}) and ${APP_BRANCH} (${APP_SHA:0:8}) into ${TARGET_BRANCH} hit unresolved conflicts:"
    for u in "${UNRESOLVED[@]}"; do
      log_err "  - $u"
    done
    log_err "Left ${TARGET_BRANCH} unchanged."
    exit 1
  fi

  if [[ -n "$(git -C "$TMP_WT" diff --name-only --diff-filter=U)" ]]; then
    log_err "Unmerged files remain after automatic resolution; aborting."
    exit 1
  fi
fi

MERGE_MSG="Merge ${TILE_BRANCH} and ${APP_BRANCH} into ${TARGET_BRANCH}

Auto-generated local integration branch combining both Wear OS to-do features.

Todo-Apk-Source-Tile: ${TILE_SHA}
Todo-Apk-Source-App: ${APP_SHA}"

if git -C "$TMP_WT" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1; then
  git -C "$TMP_WT" -c core.hooksPath="$NO_HOOKS" ${GIT_ID_ARGS[@]+"${GIT_ID_ARGS[@]}"} \
    commit --no-verify --quiet -m "$MERGE_MSG"
else
  git -C "$TMP_WT" -c core.hooksPath="$NO_HOOKS" ${GIT_ID_ARGS[@]+"${GIT_ID_ARGS[@]}"} \
    commit --allow-empty --no-verify --quiet -m "$MERGE_MSG"
fi

if [[ "$NO_SCRIPTS_COMMIT" -eq 0 ]]; then
  if [[ -f "${GIT_COMMON_DIR}/todo-apk/merge-todo-apk.sh" ]]; then
    TOOLKIT_SRC="${GIT_COMMON_DIR}/todo-apk"
  else
    TOOLKIT_SRC="$SCRIPT_DIR"
  fi
  mkdir -p "${TMP_WT}/scripts/todo-apk"
  for f in merge-todo-apk.sh build-apk.sh install-hooks.sh README.md; do
    if [[ -f "${TOOLKIT_SRC}/${f}" ]]; then
      cp "${TOOLKIT_SRC}/${f}" "${TMP_WT}/scripts/todo-apk/${f}"
    fi
  done
  chmod +x "${TMP_WT}/scripts/todo-apk/"*.sh
  git -C "$TMP_WT" add scripts/todo-apk
  if ! git -C "$TMP_WT" diff --cached --quiet -- scripts/todo-apk; then
    git -C "$TMP_WT" -c core.hooksPath="$NO_HOOKS" ${GIT_ID_ARGS[@]+"${GIT_ID_ARGS[@]}"} \
      commit --no-verify --quiet -m "Add local todo-apk merge and build scripts"
  fi
fi

NEW_SHA="$(git -C "$TMP_WT" rev-parse HEAD)"

if [[ -n "$TARGET_WT" ]]; then
  git -C "$TARGET_WT" -c core.hooksPath="$NO_HOOKS" reset --hard --quiet "$NEW_SHA"
else
  git update-ref "refs/heads/${TARGET_BRANCH}" "$NEW_SHA"
fi

log_info "Updated ${TARGET_BRANCH} -> ${NEW_SHA:0:8} (tile=${TILE_SHA:0:8}, app=${APP_SHA:0:8})"
