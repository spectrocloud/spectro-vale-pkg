#!/bin/bash
# Copyright (c) Spectro Cloud
# SPDX-License-Identifier: Apache-2.0
#
# Checks this package against librarium's docs before it is released. librarium pulls the
# package from `releases/latest`, so a rule or vocabulary change here reaches every librarium PR
# without a librarium review. This script lints the docs twice with the Vale version librarium
# pins: once with the released package, once with the package in this working tree. Any rule that
# reports more error-level findings with the working tree fails the check.
#
# Usage: librarium_compat.sh <librarium-checkout> <package-styles-dir>
#   <package-styles-dir> is packages/spectrocloud-docs-internal/styles.
#
# `vale` must be on PATH and must be the version librarium pins.

set -euo pipefail

librarium_dir=${1:-}
package_styles=${2:-}
if [ -z "$librarium_dir" ] || [ -z "$package_styles" ]; then
  echo "Usage: $0 <librarium-checkout> <package-styles-dir>" >&2
  exit 2
fi
if [ ! -f "$librarium_dir/.vale.ini" ]; then
  echo "No .vale.ini in $librarium_dir; is that a librarium checkout?" >&2
  exit 2
fi
if [ ! -d "$package_styles/spectrocloud-docs-internal" ]; then
  echo "No spectrocloud-docs-internal style in $package_styles" >&2
  exit 2
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

sweep() {
  # $1 is the output file. Runs the same invocation librarium's weekly Spellcheck job uses,
  # narrowed to the Markdown files that Writing Checks lints.
  ( cd "$librarium_dir" && find docs -type f -name '*.md' -print | sort | xargs vale --minAlertLevel=error --output=line ) > "$1" 2>/dev/null || true
}

counts() {
  sed -E 's|^[^:]+:[0-9]+:[0-9]+:||' "$1" | cut -d: -f1 | sort | uniq -c | awk '{print $2, $1}'
}

echo "Installing the released package in $librarium_dir"
( cd "$librarium_dir" && vale sync >/dev/null )
files=$( cd "$librarium_dir" && find docs -type f -name '*.md' -print | wc -l | tr -d ' ')
echo "Linting $files Markdown files with the released package"
sweep "$tmp/released.txt"

echo "Overlaying this working tree's package and vocabulary"
cp -R "$package_styles/spectrocloud-docs-internal/." "$librarium_dir/vale/styles/spectrocloud-docs-internal/"
cp -R "$package_styles/config/vocabularies/spectrocloud-vocab/." "$librarium_dir/vale/styles/config/vocabularies/spectrocloud-vocab/"
if ! cmp -s "$package_styles/config/vocabularies/spectrocloud-vocab/accept.txt" \
            "$librarium_dir/vale/styles/config/vocabularies/spectrocloud-vocab/accept.txt"; then
  echo "The vocabulary was not overlaid; the comparison would be meaningless." >&2
  exit 1
fi
echo "Linting $files Markdown files with this working tree's package"
sweep "$tmp/candidate.txt"

released_total=$(wc -l < "$tmp/released.txt" | tr -d ' ')
candidate_total=$(wc -l < "$tmp/candidate.txt" | tr -d ' ')

if [ "$released_total" = "0" ] || [ "$candidate_total" = "0" ]; then
  echo "One of the runs reported nothing, which means Vale did not lint. Check the configuration." >&2
  exit 1
fi

counts "$tmp/released.txt" > "$tmp/released.rules"
counts "$tmp/candidate.txt" > "$tmp/candidate.rules"
# join emits the rule, then the released count, then the working tree count.
join -a1 -a2 -e 0 -o 0,1.2,2.2 "$tmp/released.rules" "$tmp/candidate.rules" | awk '$3 > $2' > "$tmp/increased.rules"
join -a1 -a2 -e 0 -o 0,1.2,2.2 "$tmp/released.rules" "$tmp/candidate.rules" | awk '$3 < $2' > "$tmp/decreased.rules"

echo ""
echo "Error-level findings: released ${released_total}, working tree ${candidate_total}"
if [ -s "$tmp/decreased.rules" ]; then
  echo "Rules reporting fewer findings:"
  awk '{printf "  %-45s %5s -> %5s\n", $1, $2, $3}' "$tmp/decreased.rules"
fi

if [ -s "$tmp/increased.rules" ] || [ "$candidate_total" -gt "$released_total" ]; then
  echo ""
  echo "Rules reporting more findings:"
  awk '{printf "  %-45s %5s -> %5s\n", $1, $2, $3}' "$tmp/increased.rules"
  cat <<'EOF'

This package would add error-level findings to librarium. librarium pulls the package from
releases/latest, so merging it would flag those lines in every PR that touches them.

Fix the docs in librarium first, or reconsider the rule or vocabulary change. If the increase is
intended, land the librarium docs fix before releasing this.
EOF
  exit 1
fi

echo "No rule reports more findings. This package is safe to release."
