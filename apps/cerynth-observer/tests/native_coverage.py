"""Report unique Observer C++ source lines across both instrumented binaries."""

import gzip
import json
import subprocess
import sys
import tempfile
from pathlib import Path


def report(build):
    root = Path(__file__).resolve().parents[1]
    sources = {p.resolve() for pattern in ("*.cpp", "*.h") for p in root.glob(pattern)}
    hits = {}
    with tempfile.TemporaryDirectory() as work:
        for unit in build.rglob("*.gcno"):
            if unit.name.removesuffix(".gcno") not in {
                "main.cpp",
                "monitor.cpp",
                "approvals.cpp",
            }:
                continue
            subprocess.run(
                ["gcov", "--json-format", unit.resolve()],
                cwd=work,
                check=True,
                capture_output=True,
            )
            for result in Path(work).glob("*.gcov.json.gz"):
                with gzip.open(result, "rt") as reader:
                    data = json.load(reader)
                for f in data["files"]:
                    path = (
                        Path(data["current_working_directory"]) / f["file"]
                    ).resolve()
                    if path not in sources:
                        continue
                    for line in f["lines"]:
                        key = (path.name, line["line_number"])
                        hits[key] = hits.get(key, False) or line["count"] > 0
                result.unlink()
    if not hits:
        raise RuntimeError("No instrumented Observer source lines")
    for name in sorted({k[0] for k in hits}):
        values = [value for (file, _), value in hits.items() if file == name]
        print(name, sum(values), len(values))
    print(
        "Native lines",
        sum(hits.values()),
        len(hits),
        f"{100 * sum(hits.values()) / len(hits):.1f}%",
    )


if __name__ == "__main__":
    report(Path(sys.argv[1]))
