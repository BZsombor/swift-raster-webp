#!/usr/bin/env bash
#
# Compares the public API of every library product with a baseline.
#
#   Scripts/check-api.sh <commit, branch or tag>
#
# Breaking changes are warnings until the first 1.0 tag, release candidates included. From then on
# they fail the check. An intended one can be listed in .api-breakage-allowlist, one message per
# line, exactly as the check prints it from "API breakage:" on.
#
# Run it on macOS to cover RasterWebPCoreGraphics too, which is empty on other platforms.

set -euo pipefail

readonly baseline="${1:?usage: Scripts/check-api.sh <commit, branch or tag>}"

cd "$(dirname "${BASH_SOURCE[0]}")/.."

arguments=("${baseline}")
if [[ -f .api-breakage-allowlist ]]; then
    arguments+=(--breakage-allowlist-path .api-breakage-allowlist)
fi

if output="$(swift package diagnose-api-breaking-changes "${arguments[@]}" 2>&1)"; then
    echo "${output}"
    exit 0
fi
echo "${output}"

# Anything else, such as a build error, always fails.
breakages="$(grep "💔 API breakage:" <<< "${output}" | grep -o "API breakage: .*" | sort -u || true)"
if [[ -z "${breakages}" ]]; then
    echo "The API check could not run." >&2
    exit 1
fi

# The check also reports package declarations, which no user of the library can see. The reasons
# for errors are one, and new features add to them.
breakages="$(grep -v " WebPError\.Detail\." <<< "${breakages}" || true)"
if [[ -z "${breakages}" ]]; then
    echo "Only package declarations changed."
    exit 0
fi

level=warning
if [[ -n "$(git tag --list '[1-9]*')" ]]; then
    level=error
fi

while read -r line; do
    if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
        echo "::${level} title=API compatibility::${line}"
    else
        echo "${level}: ${line}"
    fi
done <<< "${breakages}"

[[ "${level}" == warning ]]
