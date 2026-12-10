#!/usr/bin/env bash
#
# Prepares the encoder corpus in .corpus/encoder/: the images listed in encoder-corpus.txt from
# the QOI benchmark suite, plus the large photo of the libwebp corpus. The corpus is not
# redistributed with this repository.
#
# Every image is stored as a lossless WebP file with exactly the PNG's pixels, which the tools
# can read without a PNG decoder. Each category keeps its license file. The 1.1 GB archive is
# downloaded once, verified, and deleted when the corpus is ready.
#
# Needs curl, tar, and cwebp and dwebp from libwebp. Run Scripts/fetch-corpus.sh first.

set -euo pipefail

readonly archive_url="https://qoiformat.org/benchmark/qoi_benchmark_suite.tar"
readonly archive_sha256="00166f555ca760e23647025e46d9b046e03cd2e22869d4ecb496edc527cd0d7d"

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly list="${root}/Scripts/encoder-corpus.txt"
readonly destination="${root}/.corpus/encoder"
readonly download="${root}/.corpus/download"
readonly archive="${download}/qoi_benchmark_suite.tar"
readonly large_photo="${root}/.corpus/libwebp-test-data/bryce.webp"

if [[ ! -f "${large_photo}" ]]; then
    echo "Run Scripts/fetch-corpus.sh first: ${large_photo} is missing" >&2
    exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
grep -v '^#' "${list}" > "${work}/images.txt"

# The corpus is ready when every image is there.
missing=0
while read -r image; do
    category="$(basename "$(dirname "${image}")")"
    [[ -f "${destination}/${category}/$(basename "${image}" .png).webp" ]] || missing=$((missing + 1))
done < "${work}/images.txt"
[[ -f "${destination}/photo_large/bryce.webp" ]] || missing=$((missing + 1))
count=$(($(wc -l < "${work}/images.txt") + 1))
if [[ "${missing}" -eq 0 ]]; then
    echo "Encoder corpus ready at ${destination} (${count} images)"
    exit 0
fi

if [[ ! -f "${archive}" ]]; then
    mkdir -p "${download}"
    curl --fail --location --silent --show-error --output "${archive}.part" "${archive_url}"
    mv "${archive}.part" "${archive}"
fi
if [[ "$(shasum -a 256 "${archive}" | cut -d ' ' -f 1)" != "${archive_sha256}" ]]; then
    echo "The archive's SHA-256 does not match; delete ${archive} and run again" >&2
    exit 1
fi

# The images and the license files of their categories, in any of the spellings the archive uses.
sed 's|/[^/]*$||' "${work}/images.txt" | sort -u > "${work}/categories.txt"
tar -tf "${archive}" | grep -i -E '/(license|readme)[^/]*$' | grep -F -f "${work}/categories.txt" \
    > "${work}/licenses.txt"
cat "${work}/images.txt" "${work}/licenses.txt" > "${work}/members.txt"
mkdir -p "${work}/extracted"
tar -xf "${archive}" -C "${work}/extracted" -T "${work}/members.txt"

while read -r image; do
    category="$(basename "$(dirname "${image}")")"
    mkdir -p "${destination}/${category}"
    cwebp -quiet -lossless -exact -z 0 -metadata none "${work}/extracted/${image}" \
        -o "${destination}/${category}/$(basename "${image}" .png).webp"
done < "${work}/images.txt"
while read -r license; do
    cp "${work}/extracted/${license}" "${destination}/$(basename "$(dirname "${license}")")/"
done < "${work}/licenses.txt"

# The large photo shows how memory grows with the image: 11158 × 2156 pixels.
mkdir -p "${destination}/photo_large"
dwebp -quiet "${large_photo}" -o "${work}/bryce.png"
cwebp -quiet -lossless -exact -z 0 -metadata none "${work}/bryce.png" -o "${destination}/photo_large/bryce.webp"
echo "bryce.webp from the libwebp test corpus, decoded from its lossy original." \
    > "${destination}/photo_large/README.txt"

rm -rf "${download}"
echo "Encoder corpus ready at ${destination} (${count} images)"
