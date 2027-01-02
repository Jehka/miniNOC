#!/usr/bin/env python3
"""timing_sweep.py -- compare miniNOC versions on Fmax across Vivado placement directives.

Each git ref is built in its own `git worktree` under build/sweep/, so your checked-out
branch and working files are never touched. In each worktree the MMCM is set to the
target clock (100 MHz by default, i.e. CLKOUT0_DIVIDE_F 7.0) before every run.

  source <vivado>/settings64.sh
  python3 scripts/timing_sweep.py                       # main vs v0.4, 4 directives, 100 MHz
  python3 scripts/timing_sweep.py --refs main v0.4 --directives Default Explore
  python3 scripts/timing_sweep.py --jobs 2              # parallel runs (about 3.5 GB RAM each)

Results: build/sweep/results.csv, build/sweep/summary.md, and one log/report folder per run.
Fmax = 1000 / (period_ns - WNS). One run takes roughly 5-10 minutes.
"""
import argparse
import csv
import re
import shutil
import statistics
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
FLOW = ROOT / "scripts" / "sweep_flow.tcl"
SWEEP = ROOT / "build" / "sweep"

# place_design directive -> route_design directive (as in Vivado's implementation strategies)
DIRECTIVES = {
    "Default": "Default",
    "Explore": "Explore",
    "ExtraNetDelay_high": "NoTimingRelaxation",
    "AltSpreadLogic_high": "Explore",
}
VCO_MHZ = 700.0   # zed_top: 100 MHz in, CLKFBOUT_MULT_F 7.0


def sh(cmd, cwd=None, check=True):
    return subprocess.run(cmd, cwd=cwd, check=check, capture_output=True, text=True)


def make_worktree(ref: str) -> Path:
    wt = SWEEP / f"wt_{ref.replace('/', '_')}"
    if wt.exists():
        sh(["git", "worktree", "remove", "--force", str(wt)], cwd=ROOT, check=False)
        shutil.rmtree(wt, ignore_errors=True)
    sh(["git", "worktree", "add", "--detach", str(wt), ref], cwd=ROOT)
    return wt


def set_clock(wt: Path, mhz: float) -> None:
    div = VCO_MHZ / mhz
    if abs(div * 8 - round(div * 8)) > 1e-9 or not (2.0 <= div <= 128.0):
        sys.exit(f"{mhz} MHz needs CLKOUT0_DIVIDE_F={div}: must be a multiple of 0.125 in [2,128]")
    f = wt / "fpga" / "zed_top.sv"
    s = f.read_text()
    s2, n1 = re.subn(r"CLKOUT0_DIVIDE_F\(\s*[\d.]+\s*\)", f"CLKOUT0_DIVIDE_F({div:.3f})", s)
    s2, n2 = re.subn(r"CLK_HZ\s*=\s*[\d_]+", f"CLK_HZ = {int(mhz * 1e6)}", s2)
    if n1 != 1 or n2 != 1:
        sys.exit(f"{f}: expected one CLKOUT0_DIVIDE_F and one CLK_HZ, found {n1} and {n2}")
    f.write_text(s2)


def parse_run(outdir: Path, log: str, period: float) -> dict:
    m = re.search(r"^SWEEP_WNS\s+(-?[\d.]+)", log, re.M)
    if not m:
        return {"status": "failed (no WNS in log)"}
    wns = float(m.group(1))
    r = {"status": "ok", "wns_ns": wns, "fmax_mhz": round(1000.0 / (period - wns), 1),
         "met": wns >= 0}
    t = (outdir / "timing.rpt").read_text()
    t = t[t.find("Max Delay Paths"):]
    blk = re.search(r"Source:\s+(\S+).*?Destination:\s+(\S+).*?Data Path Delay:\s+([\d.]+)ns\s+"
                    r"\(logic [\d.]+ns \(([\d.]+)%\)\s+route [\d.]+ns \(([\d.]+)%\)\).*?Logic Levels:\s+(\d+)",
                    t, re.S)
    if blk:
        r.update(src=blk.group(1), dst=blk.group(2), path_ns=float(blk.group(3)),
                 route_pct=float(blk.group(5)), levels=int(blk.group(6)))
    u = (outdir / "util.rpt").read_text()
    for key, label in (("lut", "Slice LUTs"), ("ff", "Slice Registers")):
        mm = re.search(rf"\|\s*{label}\s*\|\s*(\d+)", u)
        if mm:
            r[key] = int(mm.group(1))
    return r


def run_one(ref: str, wt: Path, place: str, period: float) -> dict:
    out = SWEEP / ref.replace("/", "_") / place
    out.mkdir(parents=True, exist_ok=True)
    print(f"[start] {ref:8s} {place}", flush=True)
    p = subprocess.run(["vivado", "-mode", "batch", "-nojournal", "-log", str(out / "vivado.log"),
                        "-source", str(FLOW), "-tclargs", str(out), place, DIRECTIVES[place]],
                       cwd=wt, capture_output=True, text=True)
    log = p.stdout + p.stderr
    src = re.search(r"^SWEEP_SOURCE\s+(\S+)", log, re.M)
    if src and Path(src.group(1)).resolve() != wt.resolve():
        return {"ref": ref, "place": place, "status": f"wrong tree: {src.group(1)}"}
    r = {"ref": ref, "place": place, **parse_run(out, log, period)}
    print(f"[done ] {ref:8s} {place:20s} WNS={r.get('wns_ns')} Fmax={r.get('fmax_mhz')} MHz "
          f"levels={r.get('levels')}", flush=True)
    return r


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--refs", nargs="+", default=["main", "v0.4"])
    ap.add_argument("--directives", nargs="+", default=list(DIRECTIVES), choices=list(DIRECTIVES))
    ap.add_argument("--mhz", type=float, default=100.0)
    ap.add_argument("--jobs", type=int, default=1)
    ap.add_argument("--keep-worktrees", action="store_true")
    ap.add_argument("--reparse", action="store_true",
                    help="no Vivado: rebuild results.csv / summary.md from the logs of an earlier sweep")
    a = ap.parse_args()
    period = 1000.0 / a.mhz

    if a.reparse:
        results = []
        for ref in a.refs:
            for d in a.directives:
                out = SWEEP / ref.replace("/", "_") / d
                logf = out / "vivado.log"
                if not logf.exists():
                    results.append({"ref": ref, "place": d, "status": "missing log"})
                    continue
                results.append({"ref": ref, "place": d, **parse_run(out, logf.read_text(errors="replace"), period)})
        write_results(results, a, period)
        return

    if shutil.which("vivado") is None:
        sys.exit("vivado not on PATH: source <vivado>/settings64.sh first")
    SWEEP.mkdir(parents=True, exist_ok=True)

    trees = {}
    for ref in a.refs:
        trees[ref] = make_worktree(ref)
        set_clock(trees[ref], a.mhz)
    jobs = [(ref, trees[ref], d) for ref in a.refs for d in a.directives]
    try:
        with ThreadPoolExecutor(max_workers=a.jobs) as ex:
            results = list(ex.map(lambda j: run_one(j[0], j[1], j[2], period), jobs))
    finally:
        if not a.keep_worktrees:
            for wt in trees.values():
                sh(["git", "worktree", "remove", "--force", str(wt)], cwd=ROOT, check=False)

    write_results(results, a, period)


def write_results(results, a, period):
    fields = ["ref", "place", "status", "wns_ns", "fmax_mhz", "met", "levels", "path_ns",
              "route_pct", "lut", "ff", "src", "dst"]
    with open(SWEEP / "results.csv", "w", newline="") as f:
        w = csv.DictWriter(f, fieldnames=fields, extrasaction="ignore")
        w.writeheader()
        w.writerows(results)

    lines = [f"# Timing sweep: target {a.mhz:g} MHz (period {period:.3f} ns), xc7z020-1",
             "", "| Version | Runs | Fmax min | Fmax median | Fmax max | Met target | Worst-path levels |",
             "|---|---|---|---|---|---|---|"]
    for ref in a.refs:
        ok = [r for r in results if r["ref"] == ref and r.get("status") == "ok"]
        if not ok:
            lines.append(f"| {ref} | 0 | - | - | - | - | - |")
            continue
        fm = [r["fmax_mhz"] for r in ok]
        lv = sorted({r.get("levels") for r in ok if r.get("levels") is not None})
        lines.append(f"| {ref} | {len(ok)} | {min(fm)} | {round(statistics.median(fm), 1)} | {max(fm)} | "
                     f"{sum(r['met'] for r in ok)}/{len(ok)} | {', '.join(map(str, lv))} |")
    lines += ["", "| Version | Directive | WNS (ns) | Fmax (MHz) | Levels | Routing % | LUTs | FFs | Worst path |",
              "|---|---|---|---|---|---|---|---|---|"]
    for r in results:
        lines.append(f"| {r['ref']} | {r['place']} | {r.get('wns_ns', r.get('status'))} | {r.get('fmax_mhz', '-')} | "
                     f"{r.get('levels', '-')} | {r.get('route_pct', '-')} | {r.get('lut', '-')} | {r.get('ff', '-')} | "
                     f"`{r.get('src', '')}` -> `{r.get('dst', '')}` |")
    (SWEEP / "summary.md").write_text("\n".join(lines) + "\n")
    print("\n".join(lines[:4 + len(a.refs)]))
    print(f"\nFull results: {SWEEP / 'summary.md'}, {SWEEP / 'results.csv'}")


if __name__ == "__main__":
    main()
