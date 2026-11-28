#!/usr/bin/env bash
# Stop: when the code differs from every content that passed before, run the
# affected lane (`just check-affected`: formatting of the changed files, the
# docs check, and typecheck, lint and unit tests of the workspace packages
# the change reaches — tools/dev/check-affected.sh, through
# tools/dev/check-cache.sh, which records what passed and lets one run at a
# time) after each turn. pre-push still runs the whole `just check`.
# Runs in the background (`asyncRewake` in settings.json, harness 17): the
# reply is handed back at once. A green run says nothing; a red one exits 2
# and Claude Code wakes Claude with the log tail. Runs queue on
# check-cache.sh's lock, so nothing is stopped here; what this script adds
# is that a red state is reported once (a woken turn that changes nothing
# ends quietly), a run whose tree changed while it ran leaves the report to
# the newer run, and after MAX_WAKES red states in a row it tells Claude to
# hand it to the person and stays silent until a green run.
# Without `just` on this machine it does nothing.
#
# Skipped while background agents of this session are still working
# (`background_tasks` in the hook input: a subagent, teammate or workflow):
# their half-finished edits would fail the check and spend minutes of CPU on
# every turn. The turn in which the last of them reports back ends with an
# empty list, and the check runs then.
set -uo pipefail

MAX_WAKES=3

read -r busy < <(python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
except ValueError:
    data = {}
tasks = data.get("background_tasks") or []
busy = sum(1 for t in tasks if isinstance(t, dict) and t.get("type") in ("subagent", "teammate", "workflow"))
print(busy)
')
cd "${CLAUDE_PROJECT_DIR:?}" || exit 1

[[ "${busy:-0}" -gt 0 ]] && exit 0

if ! command -v just >/dev/null 2>&1; then
  exit 0 # nobody would see a warning from a background hook (private/HANDOVER.md → developer harness)
fi

state="$(git rev-parse --absolute-git-dir)/claude-check-wake"
fp="$(tools/dev/check-cache.sh fingerprint)" || fp=""
reported="$(cat "$state" 2>/dev/null)"
[[ -n "$fp" && "${reported%% *}" == "$fp" ]] && exit 0

log="$(mktemp "${TMPDIR:-/tmp}/check.XXXXXX")"
if tools/dev/check-cache.sh run-affected "$log"; then
  rm -f "$log" "$state"
  exit 0
fi

# The tree moved on while this ran: the newer turn's run reports.
now="$(tools/dev/check-cache.sh fingerprint)" || now=""
[[ -n "$fp" && "$now" != "$fp" ]] && { rm -f "$log"; exit 0; }

wakes=0
[[ -n "$reported" ]] && wakes=$((${reported#* } + 0))
((wakes >= MAX_WAKES)) && exit 0
wakes=$((wakes + 1))
echo "$fp $wakes" >"$state"
{
  echo "The affected lane of \`just check\` (run in the background after your last reply) fails on the current changes (full log: $log)."
  if ((wakes >= MAX_WAKES)); then
    echo "This is the ${wakes}th red check in a row and the last automatic report: unless the fix is obvious, stop and tell the user what fails and why."
  else
    echo "Fix it, then finish."
  fi
  tail -n 60 "$log"
} >&2
exit 2
