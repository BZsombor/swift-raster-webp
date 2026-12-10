# ADR 0007: How the lossless encoder writes files

**Status:** Accepted

## Context

RFC 9649 defines the VP8L bitstream and the container exactly, but it leaves the encoder free to choose almost everything that decides the file size: the transforms, the predictor modes, the LZ77 copies, the color cache size and the prefix codes. The encoder of this package is written from the specification ([ADR 0003](0003-implementation-sources.md)), so these choices are its own. They follow from the goals of the package: files that every common decoder reads, the same output on every platform, little memory, and a small API.

## Decision

**Three effort levels.** `WebPEncodingEffort` offers `.fast`, `.balanced` (the default) and `.best`. It is a struct with static values, so levels can be added later without breaking source compatibility. The levels set how much the encoder searches; they never change what the file decodes to.

| | `fast` | `balanced` | `best` |
|---|---|---|---|
| Transforms | Chosen by an estimate from every other row | Chosen by an estimate | Every choice encoded with the `fast` settings, the smallest kept |
| Predictor | Modes 1, 2, 11 and 12, 16 × 16 blocks | All 14 modes, 4 × 4 blocks | All 14 modes, 4 × 4 blocks |
| Color transform | None | 16 × 16 blocks | 16 × 16 blocks |
| LZ77 | Greedy, chains of up to 8 links | Lazy, up to 16 links | Lazy, then a parse at the smallest estimated cost, twice |
| Color cache | 1 or 10 index bits, or none | 1 to 10 bits, or none | 1 to 10 bits, or none |
| Prefix code groups | One | Up to 64, 16 × 16 blocks | Up to 256, 8 × 8 blocks, refined |

**The same bytes on every platform.** Every decision compares estimated costs, and every cost is an integer: logarithms come from a table in 16-bit fixed point, and no floating-point arithmetic is used. The same input and options give the same file on macOS, Linux, Windows, Android and 32-bit WebAssembly. The tests compare the hashes of 55 encoded files on every platform in CI. The output may change between versions of the package, when its choices improve.

**Exact pixels by default.** A file decodes to exactly the encoded pixels, including the red, green and blue values of fully transparent pixels. With `preservesTransparentColor` set to `false`, the encoder sets those pixels to zero, which helps images whose transparent areas hold leftover colors. libwebp instead replaces them with values that its predictor reproduces, which makes its icons 0.1 to 0.6% smaller in our corpus. This encoder keeps the simpler rule.

**The container.** An image without metadata is written in the simple format: the RIFF header and one `VP8L` chunk. With an ICC profile, EXIF or XMP, the extended format adds a `VP8X` chunk with the matching flags, the `ICCP` chunk before the image and the `EXIF` and `XMP ` chunks after it. An empty payload is not written, because an empty ICC profile is not a valid profile. A file must declare its size in 32 bits, at most 2^32 − 10 bytes, the limit that the decoder also checks; larger metadata fails with `WebPError` of kind `invalidImage`, before any pixel is encoded when the metadata alone is too large.

**Free choices in the bitstream.** When several distance codes mean the same distance, the smallest one is written. The `alpha_is_used` hint is set when any pixel is not fully opaque. Images are limited to 16383 × 16383 pixels, like libwebp's encoder and decoder, although VP8L could describe 16384.

**Memory.** The encoder keeps one working copy of the image, four bytes per pixel, and changes it in place. The hash chains use a ring of 2^20 links, the reach of a distance code, so they stop growing at 4 MB. A copy takes four bytes and a pixel one bit in the parse. The output buffer is allocated once, at its exact size, after the prefix codes are known. On the 24-megapixel photo of the corpus, the heap grows by 5.4 to 5.5 bytes per pixel, the output included.

**Hash chains that adapt.** A moving average tracks how often a chain gives the copy that is taken. Below one search in 16, as in photos, where most links are hash collisions, the chains are followed only one link. Otherwise they are followed to the depth of the effort level. In the corpus this makes every level faster and its files smaller than any fixed depth. A pattern that repeats far away after a long stretch of noise is found later, because the chains are short when it starts.

**Unchecked memory access in two kernels.** The hash chain search and the predictor's cost, counting and subtraction loops access memory without bounds checks, which makes the `fast` level about 13% faster. Preconditions check the sizes before each loop, and [docs/unsafe-audit.md](../unsafe-audit.md) lists each kernel with the invariant that keeps its indices in range. All other encoder code uses bounds-checked spans.

**Compatibility.** The encoder writes only structures that the decoders we test accept. Its files are checked with this package's decoder in every test, and with libwebp's `dwebp` and `webpmux` and Apple's ImageIO in `webp-tools encoder-differential`, which the Differential workflow runs every night with the libwebp of Ubuntu 24.04. Before the first release, 300 random files from that tool decoded to the encoded pixels with libwebp 1.6.0 and 1.3.2, ImageIO and the Rust `image-webp` 0.2.4 crate.

## Consequences

- Callers choose between three levels and need not know VP8L's parameters.
- Encoded files can be compared byte for byte across platforms, which keeps the encoder testable, but a new version of the package may write different bytes for the same image.
- Lossless encoding gives back the encoded bytes by default, at the cost of slightly larger files for images with colored transparent areas.
- The two unchecked kernels must keep their invariants when they change; the audit lists them.
