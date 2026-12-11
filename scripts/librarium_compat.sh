#!/bin/bash
# Copyright (c) Spectro Cloud
# SPDX-License-Identifier: Apache-2.0
#
# Checks this package against librarium's docs before it is released. librarium pulls the
# package from `releases/latest`, so a rule or vocabulary change here reaches every librarium PR
# without a librarium review. This script lints the docs twice with the Vale version librarium
# pins: once with the released package, once with the package in this working tree. Any finding the
# working tree adds to librarium fails the check, and so does a rule that cannot compile.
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
  # $1 is the output file; Vale's own messages go to $1.err. Mirrors librarium's Writing Checks: its
  # .vale.ini, Markdown only, error level. --no-global stops a global styles folder (on macOS,
  # ~/Library/Application Support/vale/styles) from shadowing the package under test. --no-exit makes
  # findings exit 0, so any non-zero exit is a real failure.
  if ! ( cd "$librarium_dir" && find docs -type f -name '*.md' -print0 | sort -z \
      | xargs -0 vale --no-global --no-exit --minAlertLevel=error --output=line ) > "$1" 2> "$1.err"; then
    echo "Vale failed:" >&2
    cat "$1.err" >&2
    exit 1
  fi
}

key() {
  # file:line:rule for each finding, sorted, so that two runs can be compared finding by finding.
  cut -d: -f1,2,4 "$1" | sort
}

echo "Installing the released package in $librarium_dir"
( cd "$librarium_dir" && vale sync >/dev/null )
files=$( cd "$librarium_dir" && find docs -type f -name '*.md' -print | wc -l | tr -d ' ')
echo "Linting $files Markdown files with the released package"
sweep "$tmp/released.txt"

echo "Replacing the released package and vocabulary with this working tree's"
styles="$librarium_dir/vale/styles"
rm -rf "$styles/spectrocloud-docs-internal" "$styles/config/vocabularies/spectrocloud-vocab"
cp -R "$package_styles/spectrocloud-docs-internal" "$styles/spectrocloud-docs-internal"
cp -R "$package_styles/config/vocabularies/spectrocloud-vocab" "$styles/config/vocabularies/spectrocloud-vocab"
echo "Linting $files Markdown files with this working tree's package"
sweep "$tmp/candidate.txt"

released_total=$(wc -l < "$tmp/released.txt" | tr -d ' ')
candidate_total=$(wc -l < "$tmp/candidate.txt" | tr -d ' ')

if [ "$released_total" = "0" ] || [ "$candidate_total" = "0" ]; then
  echo "One of the runs reported nothing, which means Vale did not lint. Check the configuration." >&2
  exit 1
fi

# Vale skips a rule that it cannot compile (W101) and carries on, and so would librarium.
grep '^W101' "$tmp/released.txt.err" > "$tmp/released.w101" || true
grep '^W101' "$tmp/candidate.txt.err" | grep -vxFf "$tmp/released.w101" > "$tmp/new.w101" || true

# A finding is new when its file, line, and rule are not in the released run. Comparing findings
# rather than per-rule totals catches a change that removes one finding and adds another.
comm -13 <(key "$tmp/released.txt") <(key "$tmp/candidate.txt") > "$tmp/new.txt"
comm -23 <(key "$tmp/released.txt") <(key "$tmp/candidate.txt") > "$tmp/gone.txt"

echo ""
echo "Error-level findings: released ${released_total}, working tree ${candidate_total}"
echo "Findings removed: $(wc -l < "$tmp/gone.txt" | tr -d ' '), added: $(wc -l < "$tmp/new.txt" | tr -d ' ')"

if [ -s "$tmp/new.w101" ]; then
  echo ""
  echo "Vale cannot compile these rules, so librarium would skip them:"
  cat "$tmp/new.w101"
  exit 1
fi

if [ -s "$tmp/new.txt" ]; then
  echo ""
  echo "New findings by rule:"
  cut -d: -f3 "$tmp/new.txt" | sort | uniq -c | awk '{printf "  %-45s %5s\n", $2, $1}'
  echo ""
  echo "First 50 new findings (file:line:rule):"
  head -50 "$tmp/new.txt" | sed 's/^/  /'
  cat <<'EOF'

This package would add error-level findings to librarium. librarium pulls the package from
releases/latest, so merging it would flag those lines in every PR that touches them.

Fix the docs in librarium first, or reconsider the rule or vocabulary change. If the increase is
intended, land the librarium docs fix before releasing this.
EOF
  exit 1
fi

echo "No new findings. This package is safe to release."
