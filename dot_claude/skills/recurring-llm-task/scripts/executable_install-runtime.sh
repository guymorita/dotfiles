#!/usr/bin/env bash
# Install the shared recurring-job runtime. Idempotent: safe to re-run, never touches jobs/.
#
# Creates:
#   ~/.claude/hooks/digest/config.sh   machine-specific paths + secrets (600, not committed)
#   ~/.claude/hooks/digest/run.sh      shared runtime
#   ~/.claude/hooks/digest/jobs/       per-job prompt generators
#   ~/.claude/logs/              launchd needs the dir to exist or the redirect fails silently
#   ~/Applications/DigestRunner.app   stable TCC identity (see references/failure-modes.md)

set -euo pipefail

DIGEST="$HOME/.claude/hooks/digest"
APP="$HOME/Applications/DigestRunner.app"
mkdir -p "$DIGEST/jobs" "$HOME/.claude/logs"

# ---------- config (generated once, then hand-edited) ----------
if [[ -f "$DIGEST/config.sh" ]]; then
  echo "keep  $DIGEST/config.sh (already exists)"
else
  claude_bin="$(command -v claude || echo "$HOME/.local/bin/claude")"
  vault="$HOME/Obsidian/Datadog"; [[ -d "$vault" ]] || vault="$HOME/Documents/Obsidian/Datadog"
  # Work machines often force an apiKeyHelper that shells out to a token-minting CLI which
  # isn't on launchd's PATH. Set AUTH_PREFLIGHT below to that command so the job fails fast
  # with a clear reason instead of a downstream 401. Left empty on machines that don't need it.
  auth=""
  cat > "$DIGEST/config.sh" <<EOF
# Machine-specific settings for recurring jobs. Contains secrets: keep mode 600, never commit.
CLAUDE_BIN="$claude_bin"
VAULT="$vault"
# Command that must succeed before invoking claude (auth token mint). Empty to skip.
AUTH_PREFLIGHT="$auth"
DISCORD_WEBHOOK=""
EOF
  chmod 600 "$DIGEST/config.sh"
  echo "write $DIGEST/config.sh"
fi

# ---------- runtime ----------
cat > "$DIGEST/run.sh" <<'RUNSH'
#!/usr/bin/env bash
# Shared runtime for scheduled jobs.  Usage: run.sh <jobname> | run.sh selftest
#   jobs/<name>.sh prints a prompt to stdout; empty stdout = intentional skip (dedup hit).
set -euo pipefail

# launchd hands us PATH=/usr/bin:/bin:/usr/sbin:/sbin and never sources the login shell, so
# homebrew and ~/.local/bin are missing, so claude/codex/gh and any corp CLI all vanish.
export PATH="/opt/homebrew/bin:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$DIR/config.sh"
JOB="${1:?usage: run.sh <jobname>}"
JOBSCRIPT="$DIR/jobs/${JOB}.sh"
FAILLOG="$HOME/.claude/logs/digest-failures.log"

# Loud on purpose: a scheduled job nobody watches is a job that rots. Best-effort on every
# channel so a broken notifier can never mask the real reason.
notify() {
  { echo "[$(date '+%F %T')] $1: $2" >>"$FAILLOG"; } 2>/dev/null || true
  osascript -e "display notification \"${2//\"/}\" with title \"job failed: $1\"" >/dev/null 2>&1 || true
}
fail() { echo "[$(date '+%F %T')] $JOB FAILED: $*" >&2; notify "$JOB" "$*"; exit 1; }

# Verifies the scheduled environment without spending a claude run. Must be invoked through
# DigestRunner.app to exercise the real TCC identity — a terminal run inherits your terminal's
# grants and proves nothing.
if [[ "$JOB" == "selftest" ]]; then
  echo "=== selftest $(date '+%F %T') ==="
  echo "PATH=$PATH"
  [[ -x "$CLAUDE_BIN" ]] && echo "PASS claude: $CLAUDE_BIN" || echo "FAIL claude missing: $CLAUDE_BIN"
  if [[ -n "$AUTH_PREFLIGHT" ]]; then
    $AUTH_PREFLIGHT >/dev/null 2>&1 && echo "PASS auth preflight" || echo "FAIL auth preflight: $AUTH_PREFLIGHT"
  else echo "SKIP auth preflight (not configured)"; fi
  ls "$VAULT" >/dev/null 2>&1 && echo "PASS read $VAULT" || echo "FAIL read $VAULT (TCC: grant Full Disk Access to DigestRunner.app)"
  probe="$VAULT/.selftest.tmp"
  if echo x >>"$probe" 2>/dev/null && [[ "$(cat "$probe" 2>/dev/null)" == "x" ]]; then
    echo "PASS append+read in vault"; rm -f "$probe"
  else echo "FAIL append+read in vault"; rm -f "$probe" 2>/dev/null; fi
  for j in "$DIR"/jobs/*.sh; do [[ -x "$j" ]] && echo "PASS job: $(basename "$j" .sh)"; done
  echo "=== selftest end ==="
  exit 0
fi

[[ -x "$JOBSCRIPT" ]] || fail "no such job script: $JOBSCRIPT"
[[ -x "$CLAUDE_BIN" ]] || fail "claude not executable: $CLAUDE_BIN"
[[ -n "$AUTH_PREFLIGHT" ]] && { $AUTH_PREFLIGHT >/dev/null 2>&1 || fail "auth preflight failed: $AUTH_PREFLIGHT"; }

# A crashed generator and an intentional skip both produce empty stdout. Conflating them is how a
# broken `date -v` silently ate a day's output, so separate them by exit code.
set +e
prompt="$("$JOBSCRIPT" 2>/tmp/digest-$JOB.err)"; rc=$?
set -e
[[ $rc -ne 0 ]] && fail "job script exited $rc: $(tr '\n' ' ' </tmp/digest-$JOB.err | tail -c 300)"
[[ -z "$prompt" ]] && exit 0

"$CLAUDE_BIN" --dangerously-skip-permissions -p "$prompt" || fail "claude exited $?"
RUNSH
chmod +x "$DIGEST/run.sh"
echo "write $DIGEST/run.sh"

# ---------- TCC-stable app bundle ----------
# The inner executable must be a real Mach-O: TCC attributes a shell script to /bin/bash instead
# of to the bundle, which defeats the whole point.
if [[ -x "$APP/Contents/MacOS/DigestRunner" ]]; then
  echo "keep  $APP"
else
  mkdir -p "$APP/Contents/MacOS"
  cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>DigestRunner</string>
  <key>CFBundleIdentifier</key><string>com.$(id -un | tr -cd '[:alnum:]').DigestRunner</string>
  <key>CFBundleExecutable</key><string>DigestRunner</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSBackgroundOnly</key><true/>
</dict></plist>
EOF
  cat > /tmp/digestrunner.c <<EOF
/* Passes argv through to run.sh. Exists only to give TCC a stable bundle identity. */
#include <unistd.h>
#include <stdio.h>
int main(int argc, char **argv) {
    char *av[16]; int n = 0;
    av[n++] = "/bin/bash";
    av[n++] = "$DIGEST/run.sh";
    for (int i = 1; i < argc && n < 14; i++) av[n++] = argv[i];
    av[n] = NULL;
    execv("/bin/bash", av);
    perror("execv");
    return 127;
}
EOF
  clang -O2 -o "$APP/Contents/MacOS/DigestRunner" /tmp/digestrunner.c
  codesign --force --sign - "$APP"
  rm -f /tmp/digestrunner.c
  echo "build $APP"
fi

echo
echo "Runtime ready. Next:"
echo "  1. review $DIGEST/config.sh (vault path, Discord webhook)"
echo "  2. create a job:  $(dirname "${BASH_SOURCE[0]}")/new-job.sh <name> --mode daily-file --outdir '<dir>'"
echo
echo "If the selftest later reports 'FAIL read <vault>', the vault is inside a TCC-protected"
echo "folder. Either grant Full Disk Access to $APP in System Settings > Privacy & Security,"
echo "or move the vault outside ~/Documents and symlink it back."
