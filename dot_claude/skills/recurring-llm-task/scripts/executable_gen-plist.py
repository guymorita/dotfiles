#!/usr/bin/env python3
"""Generate and register a LaunchAgent for a recurring job.

Written in Python rather than shell on purpose: Claude Code's Bash tool runs zsh, which does not
word-split unquoted variables, so heredoc plist generators silently emit one bogus slot like
<integer>11 12 13</integer>. launchd bootstraps the malformed plist without complaint.

  gen-plist.py <job> --hours 11-17 --days all         # calendar slots
  gen-plist.py <job> --interval 3600                  # every N seconds
  gen-plist.py <job> --hours 11-17 --at-minute 5 --no-load
"""
import argparse, getpass, itertools, os, pathlib, plistlib, re, subprocess, sys

DAYS = {"sun": 0, "mon": 1, "tue": 2, "wed": 3, "thu": 4, "fri": 5, "sat": 6}
HOME = pathlib.Path.home()


def parse_hours(spec):
    out = set()
    for part in spec.split(","):
        if "-" in part:
            a, b = part.split("-")
            out |= set(range(int(a), int(b) + 1))
        else:
            out.add(int(part))
    return sorted(out)


def parse_days(spec):
    if spec in ("all", "daily"):
        return list(range(7))
    if spec in ("weekdays", "wd"):
        return [1, 2, 3, 4, 5]
    return sorted({DAYS[d.strip().lower()[:3]] for d in spec.split(",")})


def main():
    p = argparse.ArgumentParser()
    p.add_argument("job")
    p.add_argument("--hours", default="11-17")
    p.add_argument("--days", default="all")
    p.add_argument("--at-minute", type=int, default=0)
    p.add_argument("--interval", type=int, help="seconds; mutually exclusive with --hours/--days")
    p.add_argument("--label", help="defaults to com.<user>.<job>")
    p.add_argument("--no-load", action="store_true")
    a = p.parse_args()

    user = re.sub(r"[^a-zA-Z0-9]", "", getpass.getuser())
    label = a.label or f"com.{user}.{a.job}"
    app = HOME / "Applications/DigestRunner.app/Contents/MacOS/DigestRunner"
    if not app.exists():
        sys.exit(f"missing {app} — run install-runtime.sh first")
    log = HOME / f".claude/logs/{a.job}.log"

    d = {
        "Label": label,
        "ProgramArguments": [str(app), a.job],
        # Belt and braces: run.sh also exports PATH, but a bad PATH here is the single most
        # common cause of a scheduled job failing while manual runs succeed.
        "EnvironmentVariables": {
            "PATH": f"/opt/homebrew/bin:{HOME}/.local/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        },
        "StandardOutPath": str(log),
        "StandardErrorPath": str(log),
        "RunAtLoad": False,
    }
    if a.interval:
        d["StartInterval"] = a.interval
        desc = f"every {a.interval}s"
    else:
        hours, days = parse_hours(a.hours), parse_days(a.days)
        # Multiple slots are retries, not duplicates: each job dedups on its own output, so
        # later slots are no-ops. One slot loses the day whenever the laptop is asleep then.
        d["StartCalendarInterval"] = [
            {"Weekday": w, "Hour": h, "Minute": a.at_minute}
            for w, h in itertools.product(days, hours)
        ]
        desc = f"{len(days)} days x {len(hours)} hours = {len(days)*len(hours)} slots"

    path = HOME / f"Library/LaunchAgents/{label}.plist"
    path.write_bytes(plistlib.dumps(d))
    subprocess.run(["plutil", "-lint", str(path)], check=True)
    print(f"wrote {path} ({desc})")

    if not a.no_load:
        uid = os.getuid()
        subprocess.run(["launchctl", "bootout", f"gui/{uid}/{label}"],
                       capture_output=True)
        subprocess.run(["launchctl", "bootstrap", f"gui/{uid}",
                        str(path)], check=True)
        print(f"loaded {label}")


if __name__ == "__main__":
    main()
