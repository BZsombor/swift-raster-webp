#!/usr/bin/env bash
#
# Checks that CHANGELOG.md and README.md describe a version, before and after tagging it.
#
#   Scripts/check-release.sh <version> [file for the release notes]
#
# The release notes are the version's section in CHANGELOG.md.

set -euo pipefail

readonly version="${1:?usage: Scripts/check-release.sh <version> [file for the release notes]}"
readonly notes_file="${2:-}"
readonly repository="https://github.com/BZsombor/swift-raster-webp"

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly changelog="${root}/CHANGELOG.md"
readonly readme="${root}/README.md"

failures=0
fail() {
    echo "error: $1" >&2
    failures=$((failures + 1))
}

# Prints the text between a version's heading and the next heading or the link list.
section() {
    awk -v heading="## [$1]" '
        index($0, "## [") == 1 { inside = (index($0, heading) == 1); next }
        /^\[[^]]+\]: / { inside = 0 }
        inside { print }
    ' "${changelog}"
}

readonly number='(0|[1-9][0-9]*)'
if ! [[ "${version}" =~ ^${number}\.${number}\.${number}(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$ ]]; then
    echo "error: ${version} is not a version such as 1.0.0 or 1.0.0-rc.1" >&2
    exit 1
fi

# The dots of the version must not match other characters.
readonly pattern="${version//./\\.}"

if ! grep -Eq "^## \[${pattern}\] - [0-9]{4}-[0-9]{2}-[0-9]{2}$" "${changelog}"; then
    fail "CHANGELOG.md has no heading \"## [${version}] - <date>\""
elif ! section "${version}" | grep -q '[^[:space:]]'; then
    fail "the section of ${version} in CHANGELOG.md is empty"
fi
if section Unreleased | grep -q '[^[:space:]]'; then
    fail "CHANGELOG.md still has entries under [Unreleased]"
fi
if ! grep -Fxq "[${version}]: ${repository}/releases/tag/${version}" "${changelog}"; then
    fail "CHANGELOG.md does not link [${version}] to its release"
fi
if ! grep -Fxq "[Unreleased]: ${repository}/compare/${version}...HEAD" "${changelog}"; then
    fail "the [Unreleased] link in CHANGELOG.md does not start at ${version}"
fi

# Every version in the installation instructions must be this one.
requirements="$(grep -Eo '(from|exact): "[^"]+"' "${readme}" || true)"
if [[ -z "${requirements}" ]]; then
    fail "README.md has no version in its installation instructions"
fi
while read -r requirement; do
    if [[ -n "${requirement}" && "${requirement}" != *": \"${version}\"" ]]; then
        fail "README.md says ${requirement}"
    fi
done <<< "${requirements}"

if [[ "${failures}" -ne 0 ]]; then
    exit 1
fi

if [[ -n "${notes_file}" ]]; then
    # Without the blank lines at the start; the shell drops those at the end.
    notes="$(section "${version}" | sed '/./,$!d')"
    printf '%s\n' "${notes}" > "${notes_file}"
fi
echo "CHANGELOG.md and README.md match ${version}"
