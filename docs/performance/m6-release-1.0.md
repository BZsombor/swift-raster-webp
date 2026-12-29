# M6: measurements before 1.0

Measured on 2026-12-27 on an Apple M5 with macOS 27.3.1 and Swift 6.4.4, on one thread, in release builds. The reference is libwebp 1.6.0 in the same run.

## Decoding speed

The goal for 1.0 is at least 70% of libwebp's speed in the same run, for the three kinds of images without alpha. `Benchmarks/Comparison/run-macos.sh` calls both libraries directly and reports the median of 20 runs, in two rounds. The image is the 24.1-megapixel photo of the [comparison](comparison.md).

| Image | swift-raster-webp | libwebp | Ratio | ImageIO |
|---|---:|---:|---:|---:|
| Lossy, `cwebp -q 75` | 104–105 Mpx/s | 147–148 Mpx/s | 71% | 70 Mpx/s |
| Lossy, `cwebp -q 90` | 77 Mpx/s | 97 Mpx/s | 79% | 47 Mpx/s |
| Lossless, `cwebp -lossless -z 6` | 66–67 Mpx/s | 76 Mpx/s | 88–89% | 34 Mpx/s |
| Lossy with alpha, `-q 75` (no goal) | 95–97 Mpx/s | 140–141 Mpx/s | 68–69% | 66–67 Mpx/s |

`webp-tools speed`, which compares the best of seven runs with the time that `dwebp` reports, gives ratios that are 1 to 4 points higher: 72%, 81%, 92% and 72%. The goal refers to the stricter method.

Before this milestone, `-q 75` was at 68–69% in the stricter method. The signs of coefficients are close to random, so the branch on each sign was mispredicted half of the time. Reading them without a branch makes lossy decoding about 3% faster and leaves every pixel unchanged.

| Animation, 30 frames of 512 × 512 | swift-raster-webp | `WebPAnimDecoder` | Ratio |
|---|---:|---:|---:|
| Lossy | 99 Mpx/s | 125 Mpx/s | 79% |
| Lossless | 62 Mpx/s | 66 Mpx/s | 93% |

## Memory

Peak memory of one decode beyond the file and the decoded pixels, for the same photo:

| Image | swift-raster-webp | libwebp | ImageIO |
|---|---:|---:|---:|
| Lossy, `-q 75` | 0.8 MB | 1.1 MB | 202 MB |
| Lossless | 3.8 MB | 99.5 MB | 324 MB |
| Lossy with alpha | 0.8 MB | 122 MB | 323 MB |

## Binary size

Added to a stripped program for arm64 that only prints a number. The Linux programs were built on 2026-12-29 with Swift 6.3 and link the Swift runtime statically:

| Program | macOS | Linux | Goal |
|---|---:|---:|---:|
| Decodes, with the `RasterWebPDecoder` product | 198 KB | 268 KB | at most 400 KB |
| Decodes and encodes, with the `RasterWebP` product | 350 KB | 460 KB | at most 800 KB |

On macOS, a program that uses the `RasterWebP` product contains the encoder even if it only decodes. Applications that only decode save 152 KB with the `RasterWebPDecoder` product.

## Test coverage

Lines covered by all tests, with the conformance corpus: 99.4% of `RasterWebPCore`, 99.8% of `RasterWebPDecoder`, 99.8% of `RasterWebPEncoder` and 97.3% of `RasterWebPCoreGraphics`. The goal is 90% of the decoder.
