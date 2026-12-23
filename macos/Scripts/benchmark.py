#!/usr/bin/env python3
"""Measures what Stryv's work costs, in one checkout or in two side by side.

    Scripts/benchmark.py                      this checkout
    Scripts/benchmark.py --base ../main/macos compare another checkout with this one

It runs the app's own code (Benchmarks/main.swift) on a copy of your activity database, or
on one passed with --db. The copy lives in a temporary folder, so nothing is changed. A
nearly invisible window opens for the dashboard scenarios; it never takes the focus.
"""
import argparse, json, os, pathlib, shutil, sqlite3, statistics, subprocess, sys, tempfile

ROOT = pathlib.Path(__file__).resolve().parent.parent
SCENARIOS = {
    "launch": "Open the database", "day": "Load a day", "old-day": "Load an old day", "week": "Load a week",
    "review-dot": "Check for uncategorized activity", "review-list": "List uncategorized activity",
    "category-preview": "Preview a category change", "classify": "Categorize a day's visits",
    "save-visits": "Save 100 visits", "open-day": "Open the dashboard (day)", "open-week": "Open the dashboard (week)",
    "reopen-day": "Reopen the dashboard (day)", "reopen-week": "Reopen the dashboard (week)", "refresh-day": "Refresh an open day", "refresh-week": "Refresh an open week", "switch-days": "Switch to another day",
    "covered": "10 visits end while the dashboard is covered", "intent": "10 s with the dashboard open during an intent session",
}
METRICS = ["wall_ms", "cpu_ms", "main_ms", "minstr", "written_kb", "footprint_mb", "peak_mb"]


def build(tree, out):
    out.mkdir(parents=True)
    tree = tree.resolve()
    core = [str(p) for p in sorted((tree / "StryvCore").glob("*.swift"))]
    app = [str(p) for p in sorted((tree / "Stryv").rglob("*.swift")) if p.name != "StryvApp.swift"]
    flags = ["-O", "-whole-module-optimization", "-target", "arm64-apple-macos14.0", "-swift-version", "5", "-enable-bare-slash-regex", "-suppress-warnings"]
    subprocess.run(["swiftc", *flags, "-parse-as-library", "-emit-library", "-static", "-emit-module", "-module-name", "StryvCore",
                    "-emit-module-path", str(out / "StryvCore.swiftmodule"), "-o", str(out / "libStryvCore.a"), *core], check=True, cwd=out)
    if (tree / "Stryv/Tracking/ActivityChanges.swift").exists(): flags.append("-DHAS_ACTIVITY_CHANGES")
    subprocess.run(["swiftc", *flags, "-module-name", "StryvBench", "-I", str(out), "-L", str(out), "-lStryvCore", "-lsqlite3",
                    "-o", str(out / "bench"), str(ROOT / "Benchmarks/main.swift"), *app], check=True, cwd=out)
    return out / "bench"


def run(binary, scenario, source, day, work):
    home = work / "home"
    shutil.rmtree(home, ignore_errors=True)
    folder = home / "Library/Application Support/Stryv/Tracking"
    folder.mkdir(parents=True)
    shutil.copy(source, folder / "activity.sqlite3")
    env = {**os.environ, "CFFIXED_USER_HOME": str(home), "HOME": str(home),
           "STRYV_BENCH_DB": str(folder / "activity.sqlite3"), "STRYV_BENCH_DAY": str(day)}
    result = subprocess.run([str(binary), scenario], env=env, capture_output=True, text=True, timeout=180)
    if result.returncode:
        sys.exit(f"{scenario} failed: {result.stderr[-2000:]}")
    return json.loads(result.stdout.strip().splitlines()[-1])


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--base", type=pathlib.Path, help="another checkout's macos folder to compare with")
    parser.add_argument("--db", type=pathlib.Path, default=pathlib.Path.home() / "Library/Application Support/Stryv/Tracking/activity.sqlite3")
    parser.add_argument("--runs", type=int, default=5)
    parser.add_argument("--only", nargs="*", choices=SCENARIOS)
    parser.add_argument("--json", type=pathlib.Path)
    arguments = parser.parse_args()

    with tempfile.TemporaryDirectory(prefix="stryv-bench-") as folder:
        work = pathlib.Path(folder)
        snapshot = work / "source.sqlite3"
        source = sqlite3.connect(f"file:{arguments.db}?mode=ro", uri=True)
        copy = sqlite3.connect(snapshot)
        source.backup(copy)
        # The busiest finished day, so both checkouts do the same work.
        day, visits = copy.execute(
            "SELECT min(started_at), count(*) n FROM activity_sessions WHERE date(started_at + 978307200, 'unixepoch', 'localtime') < date('now', 'localtime')"
            " GROUP BY date(started_at + 978307200, 'unixepoch', 'localtime') ORDER BY n DESC LIMIT 1").fetchone()
        # The same start for every run: no intent session underway, whose countdown ticks.
        payload = json.loads(copy.execute("SELECT payload FROM tracking_preferences").fetchone()[0])
        payload.pop("intent", None)
        copy.execute("UPDATE tracking_preferences SET payload = ?", (json.dumps(payload).encode(),))
        copy.commit()
        total = copy.execute("SELECT count(*) FROM activity_sessions").fetchone()[0]
        copy.close(); source.close()
        print(f"{total} visits, {visits} on the measured day. Medians of {arguments.runs} runs.\n")

        trees = {"new": ROOT}
        if arguments.base: trees = {"base": arguments.base.resolve(), "new": ROOT}
        binaries = {name: build(tree, work / name) for name, tree in trees.items()}
        # Each version upgrades the database once, as it would on its first launch.
        sources = {}
        for name, binary in binaries.items():
            sources[name] = work / f"{name}.sqlite3"
            run(binary, "launch", snapshot, day, work)
            shutil.copy(work / "home/Library/Application Support/Stryv/Tracking/activity.sqlite3", sources[name])
        results = {}
        for scenario in arguments.only or SCENARIOS:
            runs = {name: [] for name in trees}
            for _ in range(arguments.runs):
                for name, binary in binaries.items():
                    runs[name].append(run(binary, scenario, sources[name], day, work))
            results[scenario] = {name: {m: statistics.median(r[m] for r in values) for m in METRICS if m in values[0]}
                                 for name, values in runs.items()}
            print(SCENARIOS[scenario])
            for metric in METRICS:
                if metric not in results[scenario]["new"]: continue
                new = results[scenario]["new"][metric]
                if "base" in trees:
                    base = results[scenario]["base"][metric]
                    change = f"{(new / base - 1) * 100:+6.0f}%" if base else "      -"
                    print(f"  {metric:13}{base:10.2f} -> {new:10.2f}  {change}")
                else:
                    print(f"  {metric:13}{new:10.2f}")
            sys.stdout.flush()
        if arguments.json: arguments.json.write_text(json.dumps(results, indent=2))


main()
