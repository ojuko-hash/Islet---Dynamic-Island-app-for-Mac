#!/usr/bin/env python3
"""Which feed reports Premier League goals first: ESPN's, or the Premier League's own (Fantasy) one?

Asks each feed once every 15 s (the two are asked at the same moment) while games are on, and writes
when each score was first seen to a log. Only times are compared; nothing is sent but the request.

  time-scores.py --until 20:50 --log FILE     run until every game is over, or that local time
  time-scores.py --summary FILE               compare the two feeds from a log
  time-scores.py --check                      ask each feed once and show how the games match up
"""
import argparse, datetime as dt, gzip, json, re, statistics, subprocess, sys, threading, time, urllib.request

ESPN = "https://site.api.espn.com/apis/site/v2/sports/soccer/eng.1/scoreboard?dates="
FPL = "https://fantasy.premierleague.com/api/"
EVERY = 15
# Short names that differ between the two.
ALIASES = {"MNC": "MCI", "MAN": "MUN", "NFO": "NFO", "BHA": "BHA", "LEE": "LEE"}


def get(url):
    r = urllib.request.Request(url, headers={"Accept-Encoding": "gzip", "User-Agent": "Islet/1.2"})
    with urllib.request.urlopen(r, timeout=10) as x:
        b = x.read()
        return json.loads(gzip.decompress(b) if x.headers.get("Content-Encoding") == "gzip" else b)


def espn():
    out = {}
    for e in get(ESPN + dt.datetime.now(dt.timezone.utc).strftime("%Y%m%d") if not DAY else ESPN + DAY)["events"]:
        side = {t["homeAway"]: t for t in e["competitions"][0]["competitors"]}
        h, a = (ALIASES.get(side[s]["team"]["abbreviation"], side[s]["team"]["abbreviation"]) for s in ("home", "away"))
        state = e["status"]["type"]["state"]
        out[f"{h}-{a}"] = (state, int(side["home"]["score"] or 0), int(side["away"]["score"] or 0))
    return out


def fantasy(names, week):
    out = {}
    for f in get(f"{FPL}fixtures/?event={week}"):
        over = f["finished"] or f["finished_provisional"]
        state = "post" if over else "in" if f["started"] else "pre"
        out[f"{names[f['team_h']]}-{names[f['team_a']]}"] = (state, f["team_h_score"] or 0, f["team_a_score"] or 0)
    return out


def setup():
    d = get(FPL + "bootstrap-static/")
    names = {t["id"]: t["short_name"] for t in d["teams"]}
    now = time.time()
    # The round whose games are on, or next: the last one with a fixture not long finished.
    for e in d["events"]:
        if not e["finished"] and (e["is_current"] or e["is_next"]):
            games = get(f"{FPL}fixtures/?event={e['id']}")
            ends = [dt.datetime.fromisoformat(g["kickoff_time"].replace("Z", "+00:00")).timestamp() + 3 * 3600 for g in games if g["kickoff_time"]]
            if ends and max(ends) > now:
                return names, e["id"]
    raise SystemExit("no current or next round found")


def watch(log, until):
    names, week = setup()
    feeds = {"espn": espn, "fpl": lambda: fantasy(names, week)}
    seen, latest, wait = {}, {}, {k: 0 for k in feeds}

    def ask(name, stamp, record):
        try:
            for game, (state, h, a) in feeds[name]().items():
                key = (name, game, state, h, a)
                if key not in seen:
                    seen[key] = stamp
                    record.append({"t": round(time.time(), 1), "feed": name, "game": game, "state": state, "score": f"{h}-{a}"})
                latest[(name, game)] = state
            wait[name] = 0
        except Exception as e:
            # Back off rather than hammer a feed that is refusing.
            wait[name] = min(max(wait[name] * 2, 30), 600)
            record.append({"t": round(time.time(), 1), "feed": name, "error": repr(e)[:160]})

    asked = {k: 0.0 for k in feeds}
    while time.time() < until:
        now, record, threads = time.time(), [], []
        for name in feeds:
            if now - asked[name] >= max(EVERY, wait[name]) - 0.5:
                asked[name] = now
                threads.append(threading.Thread(target=ask, args=(name, now, record)))
        [t.start() for t in threads]
        [t.join() for t in threads]
        with open(log, "a") as f:
            for r in record:
                f.write(json.dumps(r) + "\n")
        states = [s for (feed, _), s in latest.items() if feed == "espn"]
        if states and all(s == "post" for s in states):
            time.sleep(60)   # give the other feed a chance to finish too
            break
        time.sleep(max(0, EVERY - (time.time() - now)))


def sleeps(since):
    """When the Mac was asleep, from the system's power log. Closing the lid sleeps it whatever we ask."""
    try:
        text = subprocess.run(["pmset", "-g", "log"], capture_output=True, text=True, errors="replace", timeout=60).stdout
    except (OSError, subprocess.SubprocessError):
        print("(couldn't read the power log, so goals during sleep aren't filtered out)")
        return []
    out, began = [], None
    for m in re.finditer(r"^(\S+ \S+ [+-]\d{4}) (Sleep|Wake|DarkWake)\s+\t(.*)$", text, re.M):
        t = dt.datetime.strptime(m[1], "%Y-%m-%d %H:%M:%S %z").timestamp()
        if m[2] == "Sleep" and "Entering Sleep" in m[3]:
            began = began or t
        elif m[2] != "Sleep" and began:
            if t >= since:
                out.append((began, t))
            began = None
    return out


def summary(log):
    first, errors = {}, {"espn": 0, "fpl": 0}
    for line in open(log):
        r = json.loads(line)
        if "error" in r:
            errors[r["feed"]] += 1
        elif r["state"] != "pre":
            first.setdefault((r["game"], r["score"]), {}).setdefault(r["feed"], r["t"])
    start = {}   # scores already there on the first look say nothing about speed
    for (game, score), t in first.items():
        for feed, when in t.items():
            start[(feed, game)] = min(start.get((feed, game), when), when)
    asleep = sleeps(min(start.values()) if start else 0)
    leads, skipped = [], 0
    for (game, score), t in sorted(first.items(), key=lambda x: min(x[1].values())):
        if score == "0-0" or any(start[(f, game)] == w for f, w in t.items()):
            continue
        clock = dt.datetime.fromtimestamp(min(t.values())).strftime("%H:%M:%S")
        # Asleep just before or between the two sightings: the times only say when the Mac woke.
        if any(a <= max(t.values()) and b >= min(t.values()) - 3 * EVERY for a, b in asleep):
            skipped += 1
            print(f"{clock}  {game} {score}: not counted, the Mac was asleep around then")
            continue
        if len(t) < 2:
            print(f"{clock}  {game} {score}: only {next(iter(t))} showed it")
            continue
        lead = t["espn"] - t["fpl"]
        leads.append(lead)
        who = "together" if abs(lead) < 3 else f"{'Premier League' if lead > 0 else 'ESPN'} first by {abs(lead):.0f} s"
        print(f"{clock}  {game} {score}: {who}")
    print(f"\n{len(leads)} goals timed, {skipped} not counted (asleep); errors: ESPN {errors['espn']}, Premier League {errors['fpl']}")
    if leads:
        m = statistics.median(leads)
        print("typical difference:", "none" if abs(m) < 3 else f"{'Premier League' if m > 0 else 'ESPN'} {abs(m):.0f} s faster")
        print("Both are looked at every 15 s, so differences under about 15 s on one goal can be chance.")


p = argparse.ArgumentParser()
p.add_argument("--until"); p.add_argument("--log"); p.add_argument("--summary"); p.add_argument("--check", action="store_true")
p.add_argument("--day", default="")
o = p.parse_args()
DAY = o.day
if o.summary:
    summary(o.summary)
elif o.check:
    names, week = setup()
    a, b = espn(), fantasy(names, week)
    print("round", week); print("ESPN:", a); print("Premier League:", b)
    print("matched:", sorted(set(a) & set(b)), "| ESPN only:", sorted(set(a) - set(b)))
else:
    h, m = map(int, o.until.split(":"))
    watch(o.log, dt.datetime.now().replace(hour=h, minute=m, second=0).timestamp())
