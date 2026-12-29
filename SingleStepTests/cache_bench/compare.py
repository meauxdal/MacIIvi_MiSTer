"""Compare complete CacheTest JSONL runs in Mac ticks."""
import json
import sys
from pathlib import Path


def read_run(path):
    rows = [json.loads(line) for line in Path(path).read_text().splitlines() if line]
    times = {}
    for row in rows:
        if row.get("pass") == 0:
            raise ValueError(f"{path} failed: {row}")
        if row.get("test") in ("data", "code"):
            key = (row["test"], row["mode"], row["bytes"])
            if key in times or row["observed"] != row["mode"] or row["actual"] != row["expected"]:
                raise ValueError(f"{path}: invalid measurement {row}")
            times[key] = row["ticks"]
    if not rows or rows[-1].get("result") != "PASS" or set(times) != set(keys()):
        raise ValueError(f"{path}: incomplete run")
    return rows[0]["machine"], times


def keys():
    for test, sizes in (("data", [2**i for i in range(6, 21)]), ("code", [68, 260, 1028])):
        for mode in range(4):
            for size in sizes:
                yield test, mode, size


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit("Usage: python3 compare.py Cache001.jsonl [Cache002.jsonl ...]")
    runs = []
    for path in sys.argv[1:]:
        machine, times = read_run(path)
        runs.append(times)
        print(f"Run {len(runs)}  Gestalt {machine}  {path}")
    print("Test L1     Bytes", *(f"Run{i+1:2}" for i in range(len(runs))))
    for key in keys():
        test, mode, size = key
        label = ("off", "I", "D", "I+D")[mode]
        print(f"{test} {label:4} {size:7}", *(f"{run[key]:5}" for run in runs))
