#!/usr/bin/env bash
# =============================================================================
# LibreDevOps PreToolUse hook (Bash)
# =============================================================================
# Before Claude runs a shell command that destroys infrastructure, ask the
# user first:
#   - terraform destroy, tofu destroy
#   - terraform apply -auto-approve, tofu apply -auto-approve
#   - kubectl delete
#   - helm uninstall
#
# The command line is cut at &, |, ;, <, >, newlines, parentheses and backticks.
# A part matches when its first word is one of the four tools and the
# destructive word is one of its later words, so flags may stand between them
# (terraform -chdir=infra destroy). Before the tool, these words are skipped:
# VAR=value, flags, and the shell words if, then, elif, else, while, until,
# do, { and !. After a wrapper (sudo, doas, env, time, command, exec, xargs,
# timeout, nohup, nice) the tool may be any later word of the part, so the
# wrapper's own options do not hide it (sudo -u deploy terraform destroy).
# Every other command passes through silently, also one that only mentions
# the words (echo terraform destroy, grep -r "kubectl delete" docs/).
#
# Input:  hook JSON on stdin (tool_name, tool_input.command)
# Output: a PreToolUse "ask" decision on stdout for a destructive command, else nothing
# Needs:  jq (exits silently without it)
# =============================================================================

set -euo pipefail
IFS=$'\n\t'

command -v jq >/dev/null 2>&1 || exit 0

INPUT="$(cat || true)"
TOOL="$(jq -r '.tool_name // empty' <<<"$INPUT" 2>/dev/null || true)"
CMD="$(jq -r '.tool_input.command // empty' <<<"$INPUT" 2>/dev/null || true)"

[[ "$TOOL" == "Bash" ]] || exit 0
[[ -n "$CMD" ]] || exit 0

NL=$'\n'
PARTS="${CMD//&/$NL}"
PARTS="${PARTS//;/$NL}"
PARTS="${PARTS//|/$NL}"
PARTS="${PARTS//</$NL}"
PARTS="${PARTS//>/$NL}"
PARTS="${PARTS//(/$NL}"
PARTS="${PARTS//)/$NL}"
PARTS="${PARTS//\`/$NL}"

REASON=""
while IFS= read -r PART; do
  IFS=$' \t' read -r -a WORDS <<<"$PART" || true
  COUNT=${#WORDS[@]}
  i=0
  WRAPPED=""
  while [[ $i -lt $COUNT ]]; do
    case "${WORDS[$i]}" in
      if|then|elif|else|while|until|do|'{'|'!'|-*|[A-Za-z_]*=*) i=$((i + 1)) ;;
      sudo|doas|env|time|command|exec|xargs|timeout|nohup|nice) WRAPPED=1; i=$((i + 1)) ;;
      *) break ;;
    esac
  done
  TOOL_BIN=""
  while [[ $i -lt $COUNT ]]; do
    case "${WORDS[$i]##*/}" in
      terraform|tofu|kubectl|helm) TOOL_BIN="${WORDS[$i]##*/}"; break ;;
    esac
    [[ -n "$WRAPPED" ]] || break
    i=$((i + 1))
  done
  [[ -n "$TOOL_BIN" ]] || continue

  SHOWN="$TOOL_BIN"
  HAS_DESTROY="" HAS_APPLY="" HAS_AUTO="" HAS_DELETE="" HAS_UNINSTALL=""
  i=$((i + 1))
  while [[ $i -lt $COUNT ]]; do
    WORD="${WORDS[$i]}"
    SHOWN="$SHOWN $WORD"
    case "$WORD" in
      destroy) HAS_DESTROY=1 ;;
      apply) HAS_APPLY=1 ;;
      -auto-approve|--auto-approve|-auto-approve=true|--auto-approve=true) HAS_AUTO=1 ;;
      delete) HAS_DELETE=1 ;;
      uninstall) HAS_UNINSTALL=1 ;;
    esac
    i=$((i + 1))
  done

  case "$TOOL_BIN" in
    terraform|tofu)
      if [[ -n "$HAS_DESTROY" ]]; then
        REASON="LibreDevOps: '$SHOWN' destroys the infrastructure this configuration manages. Check the workspace and read the output of $TOOL_BIN plan -destroy first."
      elif [[ -n "$HAS_APPLY" && -n "$HAS_AUTO" ]]; then
        REASON="LibreDevOps: '$SHOWN' applies changes without showing the plan for approval, and a plan can replace or destroy resources. Read the output of $TOOL_BIN plan first."
      fi
      ;;
    kubectl)
      if [[ -n "$HAS_DELETE" ]]; then
        REASON="LibreDevOps: '$SHOWN' deletes cluster resources, and deleting a namespace deletes everything in it. Check the context (kubectl config current-context) and the namespace first."
      fi
      ;;
    helm)
      if [[ -n "$HAS_UNINSTALL" ]]; then
        REASON="LibreDevOps: '$SHOWN' removes the release and the resources it manages. Check the release name, the namespace and the kube context first."
      fi
      ;;
  esac
  [[ -z "$REASON" ]] || break
done <<<"$PARTS"

[[ -n "$REASON" ]] || exit 0

jq -n --arg reason "$REASON" '{
  hookSpecificOutput: {
    hookEventName: "PreToolUse",
    permissionDecision: "ask",
    permissionDecisionReason: $reason
  }
}'
exit 0
