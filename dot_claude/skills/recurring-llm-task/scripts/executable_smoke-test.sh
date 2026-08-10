#!/usr/bin/env bash
# Prove a job actually fires on the clock.  Usage: smoke-test.sh <job-name> [minutes-out]
#
# Why not just run the script, or launchctl kickstart? Because a terminal run inherits your PATH
# and your terminal's file-access grants, and even kickstart can inherit the caller's TCC identity.
# The only airtight proof is a real StartCalendarInterval firing that you did not trigger. This
# arms a temporary slot, waits for it, reports, and restores the original schedule.

set -euo pipefail

JOB="${1:?usage: smoke-test.sh <job-name> [minutes-out]}"
MINS="${2:-2}"
UID_="$(id -u)"
USER_TAG="$(id -un | tr -cd '[:alnum:]')"
LABEL="com.${USER_TAG}.${JOB}"
PLIST="$HOME/Library/LaunchAgents/${LABEL}.plist"
LOG="$HOME/.claude/logs/${JOB}.log"
BACKUP="$(mktemp)"

[[ -f "$PLIST" ]] || { echo "no such LaunchAgent: $PLIST"; exit 1; }
cp "$PLIST" "$BACKUP"
restore() {
  cp "$BACKUP" "$PLIST"; rm -f "$BACKUP"
  launchctl bootout "gui/$UID_/$LABEL" 2>/dev/null || true
  launchctl bootstrap "gui/$UID_" "$PLIST"
  echo "restored original schedule"
}
trap restore EXIT

echo "=== 1. selftest through the app bundle (environment + file access) ==="
python3 "$(dirname "${BASH_SOURCE[0]}")/gen-plist.py" selftest --hours 0 --days all --no-load >/dev/null 2>&1 || true
SELF="com.${USER_TAG}.selftest"
if [[ -f "$HOME/Library/LaunchAgents/${SELF}.plist" ]]; then
  launchctl bootout "gui/$UID_/$SELF" 2>/dev/null || true
  launchctl bootstrap "gui/$UID_" "$HOME/Library/LaunchAgents/${SELF}.plist"
  : > "$HOME/.claude/logs/selftest.log"
  launchctl kickstart -w "gui/$UID_/$SELF"; sleep 8
  cat "$HOME/.claude/logs/selftest.log"
  launchctl bootout "gui/$UID_/$SELF" 2>/dev/null || true
  rm -f "$HOME/Library/LaunchAgents/${SELF}.plist"
fi

echo
echo "=== 2. arming a real wall-clock slot ${MINS}m out (not kickstart) ==="
python3 - "$PLIST" "$MINS" <<'PY'
import plistlib, sys, datetime
p, mins = sys.argv[1], int(sys.argv[2])
d = plistlib.load(open(p, 'rb'))
t = datetime.datetime.now() + datetime.timedelta(minutes=mins)
slots = d.get('StartCalendarInterval', [])
if isinstance(slots, dict): slots = [slots]
slots.append({'Hour': t.hour, 'Minute': t.minute})
d['StartCalendarInterval'] = slots
open(p, 'wb').write(plistlib.dumps(d))
print(f"  armed for {t:%H:%M} (now {datetime.datetime.now():%H:%M:%S})")
PY
launchctl bootout "gui/$UID_/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$UID_" "$PLIST"

before=$(launchctl print "gui/$UID_/$LABEL" | awk -F' = ' '/^\truns/{print $2}')
: > "$LOG"
echo "  waiting (runs=$before) ..."

i=0
while :; do
  sleep 15; i=$((i+1))
  now=$(launchctl print "gui/$UID_/$LABEL" | awk -F' = ' '/^\truns/{print $2}')
  state=$(launchctl print "gui/$UID_/$LABEL" | awk -F' = ' '/^\tstate/{print $2}')
  [[ "$now" != "$before" && "$state" == "not running" ]] && break
  [[ $i -gt 40 ]] && { echo "  TIMED OUT after 10m"; break; }
done

echo
echo "=== 3. result ==="
launchctl print "gui/$UID_/$LABEL" | grep -E "^\s+(runs|last exit code)"
echo "--- log ---"; grep -v '^\s*$' "$LOG" | tail -15
echo "--- failures ---"; tail -3 "$HOME/.claude/logs/digest-failures.log" 2>/dev/null || echo "  (none)"
echo
echo "Healthy = last exit code 0, expected output file present, no new failure line."
