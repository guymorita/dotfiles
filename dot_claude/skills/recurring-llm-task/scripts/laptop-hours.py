#!/usr/bin/env python3
"""When is this machine actually on? Hour-of-day histogram, for picking schedule slots.

Uses shell history timestamps and Claude session transcripts as activity evidence. Activity is a
strict subset of "awake", so the percentages are lower bounds on uptime — good enough to choose
slots, and far better than guessing. The denominator is days with *any* activity, so the number
reads as "given that I used this machine at all that day, was I on at hour H?".

  laptop-hours.py [--days 90]
"""
import argparse, collections, datetime, glob, os, re

LOCAL = datetime.datetime.now().astimezone().tzinfo


def collect():
    seen = collections.defaultdict(set)  # date -> set of hours

    hist = os.path.expanduser("~/.zsh_history")
    if os.path.exists(hist):
        # zsh EXTENDED_HISTORY lines look like ": 1784567019:0;git status"
        pat = re.compile(rb"^:\s(\d{9,11}):")
        with open(hist, "rb") as f:
            for line in f:
                m = pat.match(line)
                if m:
                    dt = datetime.datetime.fromtimestamp(int(m.group(1)), LOCAL)
                    seen[dt.date()].add(dt.hour)

    for p in glob.glob(os.path.expanduser("~/.claude/projects/**/*.jsonl"), recursive=True):
        try:
            with open(p, "rb") as f:
                for line in f:
                    i = line.find(b'"timestamp":"')
                    if i == -1:
                        continue
                    ts = line[i + 13:i + 37].split(b'"')[0].decode()
                    try:
                        dt = datetime.datetime.fromisoformat(ts.replace("Z", "+00:00"))
                    except ValueError:
                        continue
                    dt = dt.astimezone(LOCAL)
                    seen[dt.date()].add(dt.hour)
        except OSError:
            pass
    return seen


def report(label, subset, seen):
    n = len(subset)
    if not n:
        print(f"\n--- {label}: no data ---")
        return
    print(f"\n--- {label} (n={n} days with activity) ---")
    scores = []
    for h in range(24):
        c = sum(1 for d in subset if h in seen[d])
        pct = 100 * c / n
        scores.append((pct, h))
        if 6 <= h <= 23:
            print(f"{h:02d}:00 {c:>4}/{n:<4} {pct:5.1f}% {'#' * int(pct / 3)}")
    top = sorted(scores, reverse=True)[:6]
    print("  best hours:", ", ".join(f"{h:02d}:00({p:.0f}%)" for p, h in top))
    window = max(range(6, 19),
                 key=lambda s: sum(p for p, h in scores if s <= h < s + 7))
    print(f"  suggested 7h window: --hours {window}-{window + 6}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--days", type=int, default=90)
    a = ap.parse_args()

    seen = collect()
    today = datetime.date.today()
    days = sorted(d for d in seen if (today - d).days <= a.days and d <= today)
    if not days:
        print("No activity data found (needs zsh EXTENDED_HISTORY or Claude sessions).")
        return
    print(f"observed {len(days)} active days, {days[0]} .. {days[-1]}")
    report("ALL DAYS", days, seen)
    report("WEEKDAYS", [d for d in days if d.weekday() < 5], seen)
    report("WEEKENDS", [d for d in days if d.weekday() >= 5], seen)
    print("\nActivity is a lower bound on uptime. Prefer several hourly slots over one 'best' hour:"
          "\nretries are free when the job dedups on its own output.")


if __name__ == "__main__":
    main()
