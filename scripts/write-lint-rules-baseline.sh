#!/bin/bash
# Regenerates lint-baselines/lint-rules-baseline.txt: the per-file count of every rule the
# package's .swiftlint-ratchet.yml owns. Run it only after sweeping sites, so a ceiling shrinks.
set -euo pipefail
cd "$(dirname "$0")/.."
swiftlint lint --no-cache --quiet --reporter csv --config .swiftlint-ratchet.yml \
  | python3 -I -c '
import csv, os, sys
root = os.getcwd() + os.sep
counts = {}
for row in csv.reader(sys.stdin):
    if len(row) < 7 or row[0] == "file":
        continue
    path = row[0][len(root):] if row[0].startswith(root) else row[0]
    counts.setdefault(path, {}).setdefault(row[6], 0)
    counts[path][row[6]] += 1
header = [
    "# lint-rules-baseline: a ceiling per rule and file, read by shi pre-pr LintRules. Shrink only.",
    "# <path under the package root> <TAB> <rule_id>=<count> ...",
    "# Regenerate with scripts/write-lint-rules-baseline.sh.",
]
body = [p + "\t" + " ".join("%s=%d" % (r, counts[p][r]) for r in sorted(counts[p])) for p in sorted(counts)]
sys.stdout.write("\n".join(header + body) + "\n")
' > lint-baselines/lint-rules-baseline.txt
