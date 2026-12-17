#!/usr/bin/env bash
set -euo pipefail

START_MARKER="# >>> todo-apk auto-merge >>>"
END_MARKER="# <<< todo-apk auto-merge <<<"
MANAGED_HOOKS=(post-commit post-merge post-rewrite)
TOOLKIT_FILES=(merge-todo-apk.sh build-apk.sh install-hooks.sh README.md)

UNINSTALL=0

usage() {
  cat <<EOF
Usage: $(basename "$0") [--uninstall | -h | --help]

Installs local git hooks (post-commit, post-merge, post-rewrite) and copies the
todo-apk toolkit into .git/todo-apk/ so updates on SGE/todo-list-tile or
SGE/todo-lists-app are automatically merged into SGE/todo-apk.

Options:
  --uninstall   Remove managed hook blocks and .git/todo-apk/
  -h, --help    Show this help message and exit
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --uninstall)
      UNINSTALL=1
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

REPO_ROOT="$(cd "$(git rev-parse --show-toplevel)" && pwd)"
TOOLKIT_DIR="${GIT_COMMON_DIR}/todo-apk"

CUSTOM_HOOKS_PATH="$(git config --path core.hooksPath 2>/dev/null || true)"
if [[ -n "$CUSTOM_HOOKS_PATH" ]]; then
  case "$CUSTOM_HOOKS_PATH" in
    /*|[A-Za-z]:/*|[A-Za-z]:\\*)
      HOOKS_DIR="$CUSTOM_HOOKS_PATH"
      ;;
    *)
      HOOKS_DIR="${REPO_ROOT}/${CUSTOM_HOOKS_PATH}"
      ;;
  esac
  if [[ "$UNINSTALL" -eq 0 ]]; then
    printf 'Note: core.hooksPath is configured; installing hooks into %s\n' "$HOOKS_DIR"
  fi
else
  HOOKS_DIR="${GIT_COMMON_DIR}/hooks"
fi

remove_hook_block() {
  local hook_file="$1"
  local tmp_f
  tmp_f="$(mktemp)"

  awk -v start="$START_MARKER" -v end="$END_MARKER" '
    $0 == start { skip = 1; next }
    $0 == end   { skip = 0; next }
    !skip       { print }
  ' "$hook_file" > "$tmp_f"

  if awk '
    /^[[:space:]]*$/ { next }
    NR == 1 && /^#!/ { next }
    { found = 1; exit }
    END { exit !found }
  ' "$tmp_f"; then
    cat "$tmp_f" > "$hook_file"
    chmod +x "$hook_file"
    printf 'Removed todo-apk block from %s\n' "$hook_file"
  else
    rm -f "$hook_file"
    printf 'Removed %s (was only used by todo-apk)\n' "$hook_file"
  fi
  rm -f "$tmp_f"
}

if [[ "$UNINSTALL" -eq 1 ]]; then
  for hook in "${MANAGED_HOOKS[@]}"; do
    hook_file="${HOOKS_DIR}/${hook}"
    if [[ -f "$hook_file" ]]; then
      remove_hook_block "$hook_file"
    fi
  done
  if [[ -d "$TOOLKIT_DIR" ]]; then
    rm -rf "$TOOLKIT_DIR"
    printf 'Removed %s\n' "$TOOLKIT_DIR"
  fi
  printf 'Uninstall complete.\n'
  exit 0
fi

mkdir -p "$TOOLKIT_DIR"
if [[ "$SCRIPT_DIR" != "$TOOLKIT_DIR" ]]; then
  for f in "${TOOLKIT_FILES[@]}"; do
    if [[ -f "${SCRIPT_DIR}/${f}" ]]; then
      cp "${SCRIPT_DIR}/${f}" "${TOOLKIT_DIR}/${f}"
    fi
  done
fi
chmod +x "${TOOLKIT_DIR}/"*.sh

mkdir -p "${GIT_COMMON_DIR}/info"
EXCLUDE_FILE="${GIT_COMMON_DIR}/info/exclude"
if [[ ! -f "$EXCLUDE_FILE" ]] || ! grep -Fqx '/apk-output/' "$EXCLUDE_FILE"; then
  printf '/apk-output/\n' >> "$EXCLUDE_FILE"
fi

mkdir -p "$HOOKS_DIR"

TMP_BLOCK="$(mktemp)"
trap 'rm -f "$TMP_BLOCK"' EXIT

cat > "$TMP_BLOCK" <<EOF
${START_MARKER}
if [ "\${TODO_APK_HOOK_RUNNING:-0}" != "1" ] && [ "\${TODO_APK_SKIP_HOOK:-0}" != "1" ]; then
  _todo_apk_branch="\$(git symbolic-ref --short HEAD 2>/dev/null || true)"
  case "\$_todo_apk_branch" in
    SGE/todo-list-tile|SGE/todo-lists-app)
      _todo_apk_common_dir="\$(git rev-parse --git-common-dir 2>/dev/null || true)"
      if [ -n "\$_todo_apk_common_dir" ] && [ -x "\$_todo_apk_common_dir/todo-apk/merge-todo-apk.sh" ]; then
        if ! TODO_APK_HOOK_RUNNING=1 "\$_todo_apk_common_dir/todo-apk/merge-todo-apk.sh"; then
          printf 'todo-apk: auto-merge failed; inspect or resolve manually with:\n  "%s/todo-apk/merge-todo-apk.sh"\n' "\$_todo_apk_common_dir" >&2
        fi
      fi
      ;;
  esac
  unset _todo_apk_branch _todo_apk_common_dir
fi
${END_MARKER}
EOF

upsert_hook_block() {
  local hook_file="$1"
  local tmp_out
  tmp_out="$(mktemp)"

  if [[ ! -f "$hook_file" ]]; then
    {
      printf '#!/usr/bin/env bash\n\n'
      cat "$TMP_BLOCK"
    } > "$hook_file"
  elif grep -Fqx "$START_MARKER" "$hook_file" && grep -Fqx "$END_MARKER" "$hook_file"; then
    awk -v start="$START_MARKER" -v end="$END_MARKER" -v block_file="$TMP_BLOCK" '
      $0 == start {
        while ((getline line < block_file) > 0) print line
        close(block_file)
        skip = 1
        next
      }
      $0 == end {
        skip = 0
        next
      }
      !skip { print }
    ' "$hook_file" > "$tmp_out"
    cat "$tmp_out" > "$hook_file"
  else
    cat "$hook_file" > "$tmp_out"
    if [[ -s "$tmp_out" ]] && [[ -n "$(tail -n 1 "$tmp_out")" ]]; then
      printf '\n' >> "$tmp_out"
    fi
    cat "$TMP_BLOCK" >> "$tmp_out"
    cat "$tmp_out" > "$hook_file"
  fi

  rm -f "$tmp_out"
  chmod +x "$hook_file"
}

for hook in "${MANAGED_HOOKS[@]}"; do
  hook_file="${HOOKS_DIR}/${hook}"
  upsert_hook_block "$hook_file"
  printf 'Installed hook: %s\n' "$hook_file"
done

cat <<EOF

todo-apk local workflow installed in: ${TOOLKIT_DIR}

Quick commands:
  Merge manually : "${TOOLKIT_DIR}/merge-todo-apk.sh"
  Build APKs     : "${TOOLKIT_DIR}/build-apk.sh"        (--wear, --app, --both, --fetch)
  Skip hook once : TODO_APK_SKIP_HOOK=1 git commit ...
  Uninstall      : "${TOOLKIT_DIR}/install-hooks.sh" --uninstall
EOF
