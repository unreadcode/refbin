#!/usr/bin/env bash
# Prints the notes of one version from CHANGELOG.md (Keep a Changelog format), without its
# "## [x.y.z] - date" heading, for use as GitHub Release notes.
#
#   ./scripts/changelog_section.sh <version> [changelog]
#
# version    "1.0.0" or "v1.0.0".
# changelog  Defaults to CHANGELOG.md at the repository root.
#
# Exits 1 when the version has no section or the section is empty.
set -euo pipefail

[[ $# -ge 1 && -n "$1" ]] || { echo "usage: $0 <version> [changelog]" >&2; exit 2; }
version="${1#v}"
changelog="${2:-$(cd "$(dirname "$0")/.." && pwd)/CHANGELOG.md}"
[[ -f "$changelog" ]] || { echo "error: $changelog not found" >&2; exit 2; }

notes=$(awk -v version="$version" '
    # A version heading: "## [1.0.0]" optionally followed by " - 2026-12-14" or text.
    /^## \[/ {
        heading = $0
        sub(/^## \[/, "", heading)
        sub(/\].*$/, "", heading)
        if (inside) exit
        inside = (heading == version)
        next
    }
    # Link reference definitions ("[1.0.0]: https://…") end the last section.
    inside && /^\[[^]]+\]: / { exit }
    inside { print }
' "$changelog" | awk '
    # Trim leading and trailing blank lines.
    NF { started = 1 }
    started { lines[++n] = $0; if (NF) last = n }
    END { for (i = 1; i <= last; i++) print lines[i] }
')

if [[ -z "$notes" ]]; then
    echo "error: no notes for version $version in $changelog" >&2
    exit 1
fi
printf '%s\n' "$notes"
