"""Draws docs/scaling.png from the two REPORT.md files. Run: uv run --with matplotlib docs/make_chart.py"""
import re
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt

root = Path(__file__).resolve().parent.parent


def scaling_rows(report: Path):
    rows = []
    for line in report.read_text(encoding="utf-8").splitlines():
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) == 9 and cells[0].isdigit():
            num = lambda s: float(s.replace(",", "").rstrip("x"))
            rows.append((int(cells[0]), num(cells[1]), num(cells[6])))
    return rows


fig, axes = plt.subplots(1, 2, figsize=(11, 4.2), sharey=False)
for ax, (title, folder) in zip(axes, [("Windows 11, .NET 10.0.15", "windows-full"), ("Ubuntu 26.04 (WSL2), .NET 10.0.16", "linux-wsl-full")]):
    rows = scaling_rows(root / "results" / folder / "REPORT.md")
    x = [r[0] for r in rows]
    ax.plot(x, [r[1] for r in rows], "o-", color="#c0392b", label="default runtime")
    ax.plot(x, [r[2] for r in rows], "o-", color="#2e7d32", label="inline tracking off (control)")
    ax.axvline(16, color="grey", ls=":", lw=1)
    ax.text(16.5, ax.get_ylim()[1] * 0.02, "16 cores", color="grey", fontsize=8)
    ax.set_xscale("log", base=2)
    ax.set_xticks(x)
    ax.set_xticklabels([str(v) for v in x])
    ax.set_xlabel("threads compiling in parallel")
    ax.set_ylabel("expression trees compiled and run per second")
    ax.set_title(title, fontsize=10)
    ax.set_ylim(bottom=0)
    ax.grid(alpha=0.3)
    ax.legend(fontsize=8, loc="upper left")
fig.suptitle("Parallel expression-tree compilation: throughput vs. number of threads (higher is better)", fontsize=11)
fig.tight_layout()
fig.savefig(root / "docs" / "scaling.png", dpi=130)
print("wrote docs/scaling.png")
