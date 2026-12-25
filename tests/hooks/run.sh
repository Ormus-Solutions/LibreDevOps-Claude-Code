#!/usr/bin/env bash
# Fixture tests for the three hook scripts of plugins/libre-devops-hooks.
# Each folder under tests/hooks/cases/ is one case:
#   stdin.json  the hook JSON that Claude Code sends on stdin. hook_event_name picks the
#               script (SessionStart, PreToolUse, PostToolUse). __PROJECT__ stands for the
#               scratch project folder of the case.
#   input       optional. Copied to the tool_input.file_path that stdin.json names.
#   project/    optional. A file tree copied into the scratch project folder.
#   expected    what the script must print, byte for byte, with __PROJECT__ for the
#               scratch project folder. An empty file means the script prints nothing.
# A case passes when the script exits 0 and its output (stdout and stderr) equals expected.
# Needs bash, jq and diff. Writes only under a mktemp folder that is removed on exit.
# So the result is the same on every machine, the scripts run with a terraform stub that
# always reports formatted files, and git does not look above the scratch folder.
set -euo pipefail
cd "$(dirname "$0")"
CASES="$PWD/cases"
HOOKS="$PWD/../../plugins/libre-devops-hooks/hooks"
for c in jq diff; do
  command -v "$c" >/dev/null || { echo "run.sh: $c is not on PATH" >&2; exit 2; }
done
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/home"
printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/terraform"
chmod +x "$WORK/bin/terraform"
export PATH="$WORK/bin:$PATH" HOME="$WORK/home" GIT_CEILING_DIRECTORIES="$WORK" LC_ALL=C

total=0
passed=0
for dir in "$CASES"/*/; do
  dir="${dir%/}"
  name="$(basename "$dir")"
  total=$((total + 1))
  proj="$WORK/$name/project"
  mkdir -p "$proj"
  if [[ -d "$dir/project" ]]; then cp -R "$dir/project/." "$proj/"; fi
  stdin="$(<"$dir/stdin.json")"
  stdin="${stdin//__PROJECT__/"$proj"}"
  case "$(jq -r '.hook_event_name // empty' <<<"$stdin")" in
    SessionStart) script=session-start.sh ;;
    PreToolUse)   script=pre-tool-use.sh ;;
    PostToolUse)  script=post-tool-use.sh ;;
    *) echo "FAIL $name (stdin.json has no known hook_event_name)"; continue ;;
  esac
  if [[ -f "$dir/input" ]]; then
    target="$(jq -r '.tool_input.file_path' <<<"$stdin")"
    mkdir -p "$(dirname "$target")"
    cp "$dir/input" "$target"
  fi
  rc=0
  (cd "$proj" && bash "$HOOKS/$script" <<<"$stdin") > "$WORK/$name/raw" 2>&1 || rc=$?
  # The x keeps the trailing newlines that $( ) would drop.
  raw="$(cat "$WORK/$name/raw"; printf x)"
  raw="${raw%x}"
  printf '%s' "${raw//"$proj"/__PROJECT__}" > "$WORK/$name/actual"
  if [[ "$rc" -eq 0 ]] && diff -u "$dir/expected" "$WORK/$name/actual" > "$WORK/$name/diff" 2>&1; then
    passed=$((passed + 1))
    echo "ok   $name"
  else
    echo "FAIL $name ($script exit $rc)"
    sed 's/^/     /' "$WORK/$name/diff" 2>/dev/null || true
  fi
done

echo "$passed of $total cases passed"
[[ "$total" -gt 0 && "$passed" -eq "$total" ]]
