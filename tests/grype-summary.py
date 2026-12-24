#!/usr/bin/env python3
"""Render a grype JSON report as a markdown summary (GitHub job summary).

Usage: grype-summary.py [grype-results.json] [image-label]

Prints markdown to stdout so it can be appended to $GITHUB_STEP_SUMMARY and
also tee'd into the step log. Never fails the build: a missing/unreadable
report renders a note instead.
"""
import json
import sys
from collections import Counter

SEV_ORDER = ["Critical", "High", "Medium", "Low", "Negligible", "Unknown"]


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else "grype-results.json"
    label = sys.argv[2] if len(sys.argv) > 2 else ""
    out = []
    try:
        with open(path) as f:
            data = json.load(f)
    except Exception as e:  # noqa: BLE001
        print("### Container scan (grype, advisory)\n")
        print("No grype report produced (%s) - see the scan step log." % e)
        return 0
    matches = data.get("matches") or []
    counts = Counter()
    rows = []
    for m in matches:
        vuln = m.get("vulnerability") or {}
        art = m.get("artifact") or {}
        sev = (vuln.get("severity") or "Unknown").capitalize()
        if sev not in SEV_ORDER:
            sev = "Unknown"
        counts[sev] += 1
        fixes = (vuln.get("fix") or {}).get("versions") or []
        rows.append({
            "sev": sev,
            "pkg": art.get("name") or "?",
            "ver": art.get("version") or "",
            "type": art.get("type") or "",
            "id": vuln.get("id") or "",
            "fix": ", ".join(fixes) if fixes else "-",
        })
    db = ((data.get("descriptor") or {}).get("db") or {}).get("built") or ""
    total = sum(counts.values())
    out.append("### Container scan (grype, advisory)")
    out.append("")
    if label:
        out.append("Scanned image: `%s` (advisory - findings never block the build)." % label)
    else:
        out.append("Scanned the image built from this PR; findings never block the build.")
    out.append("")
    if db:
        out.append("Database: `%s`. " % db)
    parts = ["**%s**: %d" % (s, counts[s]) for s in SEV_ORDER if counts.get(s)]
    out.append("Findings total **%d** - %s" % (total, ", ".join(parts) if parts else "none"))
    out.append("")
    hi = [r for r in rows if r["sev"] in ("Critical", "High")]
    hi.sort(key=lambda r: (SEV_ORDER.index(r["sev"]), r["pkg"], r["id"]))
    if hi:
        out.append("#### Critical / High findings (%d)" % len(hi))
        out.append("")
        out.append("| Severity | Package | Installed | Vulnerability | Fixed in |")
        out.append("|---|---|---|---|---|")
        for r in hi[:100]:
            out.append("| %s | `%s` | %s | %s | %s |" % (
                r["sev"], r["pkg"], r["ver"], r["id"], r["fix"]))
        if len(hi) > 100:
            out.append("")
            out.append("... and %d more High/Critical findings in the scan step log." % (len(hi) - 100))
    else:
        out.append("No Critical or High findings.")
    out.append("")
    print("\n".join(out))
    return 0


if __name__ == "__main__":
    sys.exit(main())
