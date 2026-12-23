#!/usr/bin/env python3
"""Both drivers for the V100, by turns: does either one fail, or drift?

    python3 scripts/soak.py OUT [--rounds 1] [--cancels 0] [--only film600,glass150]

Every order moves the carriage and lights the lamp: this is wear. One round (16 orders, about 11 minutes) is enough after a
change in a driver. Ask for more only with a question that one round cannot answer. It says how many orders are coming, and
waits for a yes when there is somebody to give it.

A strip of 35 mm film in the holder. Each round makes the same eight orders with each driver (previews and scans of film and
glass, at several resolutions and depths), and the driver that goes first changes every round. After the rounds, each driver
is cancelled in the middle of a scan and asked for a whole one, --cancels times.

Every order leaves a line in OUT/soak.jsonl: driver, order, exit code, seconds, size and mean of the image. An order that
fails is written down and the test goes on, up to three in a row. It ends with a table and exit code 0 only if nothing failed.
Every order has a time limit that cancels it (SIGTERM), never kills it: a scan cut short leaves the scanner scanning for
nobody, and it refuses every program until it is switched off and on.
"""
import argparse
import json
import os
import pathlib
import signal
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
FRAME = "0.516,12.26,2.54,3.988"  # the fourth frame of a strip in the holder, in centimetres
PATCH = "1.0,13.4,1.2,1.2"
ORDERS = {
    "preview": ["preview", "--source", "raw-film"],
    "film300": ["scan", "--source", "raw-film", "--resolution", "300", "--type", "color48", "--area", FRAME],
    "film600": ["scan", "--source", "raw-film", "--resolution", "600", "--type", "color48", "--area", FRAME],
    "film1200_grey": ["scan", "--source", "raw-film", "--resolution", "1200", "--type", "gray16", "--area", FRAME],
    "film2400": ["scan", "--source", "raw-film", "--resolution", "2400", "--type", "color48", "--area", FRAME],
    "film3200_patch": ["scan", "--source", "raw-film", "--resolution", "3200", "--type", "color48", "--area", PATCH],
    "glass150": ["scan", "--source", "flatbed", "--resolution", "150", "--type", "color24", "--area", "0,0,21,29"],
    "glass300_grey": ["scan", "--source", "flatbed", "--resolution", "300", "--type", "gray8", "--area", "2,2,12,12"],
}
LIMIT = 300  # seconds; the slowest order takes about a minute


def programs():
    subprocess.run(["swift", "build", "-c", "release"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
    out = subprocess.run(["swift", "build", "-c", "release", "--show-bin-path"], cwd=ROOT, check=True, capture_output=True, text=True)
    cli = pathlib.Path(out.stdout.strip()) / "cedarscan-cli"
    own = os.environ.get("CEDAR_V100") or str(ROOT / ".build/driver/cedar-v100")
    if not os.access(own, os.X_OK):
        sys.exit(f"no {own}: bash scripts/driver.sh makes it, or CEDAR_V100 names one")
    return cli, dict(os.environ, CEDAR_V100=own)


class Soak:
    def __init__(self, out, cli, env):
        self.out, self.cli, self.env, self.lines, self.in_a_row = out, cli, env, [], 0

    def run(self, args, cancel_after=None):
        """Exit code, seconds and what it said. `cancel_after`: SIGTERM after those seconds, as a person who cancels."""
        t = time.monotonic()
        p = subprocess.Popen([self.cli, *args], env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            _, err = p.communicate(timeout=cancel_after or LIMIT)
        except subprocess.TimeoutExpired:
            p.send_signal(signal.SIGTERM)
            _, err = p.communicate(timeout=120)  # past this, stop here: killing it would only make things worse
            err = f"(cancelled) {err}"
        return p.returncode, time.monotonic() - t, err.strip().splitlines()[-1:] or [""]

    def order(self, n, driver, name, cancel_after=None):
        folder = self.out / driver
        folder.mkdir(exist_ok=True)
        args, before = [*ORDERS[name], "--driver", driver], set(folder.iterdir())
        file = folder / f"{name}_{n:02d}.png"
        args += ["--out", str(file)] if name == "preview" else ["--out", str(folder), "--prefix", f"{name}_{n:02d}_"]
        code, seconds, said = self.run(args, cancel_after)
        new = sorted(set(folder.iterdir()) - before)
        line = dict(at=time.strftime("%H:%M:%S"), round=n, driver=driver, order=name, code=code, seconds=round(seconds, 1))
        if cancel_after:
            line.update(cancelled=True, ok=code != 0 and not new, left=[f.name for f in new])
        else:
            line["ok"] = code == 0 and len(new) == 1
            if line["ok"]:
                s = subprocess.run([self.cli, "stats", str(new[0])], capture_output=True, text=True)
                line.update(json.loads(s.stdout) if s.returncode == 0 else {"ok": False}, file=new[0].name)
        if not line["ok"]:
            line["said"] = said[0][:300]
        self.lines.append(line)
        with open(self.out / "soak.jsonl", "a") as f:
            f.write(json.dumps(line) + "\n")
        print(line["at"], f"{n:2d}", f"{driver:5s}", f"{name:15s}", "ok" if line["ok"] else f"FAILS {line}", f"{seconds:.0f} s", flush=True)
        self.in_a_row = 0 if line["ok"] else self.in_a_row + 1
        if self.in_a_row == 3:
            sys.exit(self.table() or "three failures in a row: stopped")

    def table(self):
        """One row for each order and driver: how many went well, how long, and how far the mean of any channel went from the
        first image with the same order and driver."""
        print(f"{'order':16s}{'driver':8s}{'ok':>8s}{'median s':>10s}{'drift %':>9s}")
        for name in ORDERS:
            for driver in ("epson", "own"):
                mine = [x for x in self.lines if (x["order"], x["driver"]) == (name, driver) and "cancelled" not in x]
                good = [x for x in mine if x["ok"]]
                if not mine:
                    continue
                if not good:
                    print(f"{name:16s}{driver:8s}{0:4d}/{len(mine)}")
                    continue
                first = good[0]
                assert all(x["size_px"] == first["size_px"] for x in good), f"{name} {driver}: sizes differ"
                drift = max(abs(a / b - 1) for x in good for a, b in zip(x["mean"], first["mean"]))
                secs = sorted(x["seconds"] for x in good)[len(good) // 2]
                print(f"{name:16s}{driver:8s}{len(good):4d}/{len(mine):<3d}{secs:10.1f}{100 * drift:9.2f}")
        cancelled = [x for x in self.lines if "cancelled" in x]
        if cancelled:
            print(f"cancelled: {sum(x['ok'] for x in cancelled)}/{len(cancelled)} stopped with no file left")
        return 0


def main():
    a = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    a.add_argument("out", type=pathlib.Path)
    a.add_argument("--rounds", type=int, default=1)
    a.add_argument("--cancels", type=int, default=0)
    a.add_argument("--only", type=lambda s: s.split(","), default=list(ORDERS), help="these orders and no others")
    a = a.parse_args()
    if unknown := set(a.only) - set(ORDERS):
        sys.exit(f"no such order: {', '.join(sorted(unknown))}")
    orders = 2 * (a.rounds * len(a.only) + 2 * a.cancels)
    print(f"{orders} orders to the scanner")
    if sys.stdin.isatty() and input("Go on? [y/N] ").strip().lower() != "y":
        sys.exit("nothing sent")
    a.out.mkdir(parents=True)  # a new folder: an old one would mix two tests
    s = Soak(a.out, *programs())
    for n in range(1, a.rounds + 1):
        for name in a.only:
            for driver in ("epson", "own") if n % 2 else ("own", "epson"):
                s.order(n, driver, name)
    for n in range(1, a.cancels + 1):
        for driver in ("own", "epson"):
            s.order(100 + n, driver, "film2400", cancel_after=15)
            s.order(100 + n, driver, "film300")
    s.table()
    sys.exit(0 if all(x["ok"] for x in s.lines) else 1)


if __name__ == "__main__":
    main()
