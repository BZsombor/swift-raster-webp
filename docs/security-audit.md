# Security audit before 1.0

This record describes what was checked. It is not a warranty: the package is provided as is, under sections 7 and 8 of the [license](../LICENSE).

Fuzzing searches for bugs. This audit checks the reasoning: all code that handles a file or the caller's pixels was read line by line, and the limits were measured with hostile files. It covers the code of December 2026, before the first release candidate.

## Findings

| # | Finding | Effect | Result |
|---|---|---|---|
| 1 | The lookup tables of the prefix codes grew by doubling, but only their entries counted toward `maximumMemoryByteCount`. | A 6 MB file reached 150 MiB with a limit of 60 MiB. | Fixed. Growth is reserved before it happens, including the old storage that is copied. |
| 2 | The row buffers of the lossy decoder were not counted completely. | At most 100 KB for the widest image. | Fixed. |
| 3 | `WebPAnimationDecoder` reported the error of a damaged still image once and then returned `nil`, as if the image had ended. | A caller that retries could take a damaged file for a complete one. | Fixed. The error stays until `reset()`, as documented. |
| 4 | `maximumAnimationPixelCount` counts the pixels of the frames, not of the canvas that every call returns. | A 3 MB file with 65,536 frames of one pixel on a canvas of 256 megapixels takes about 0.1 seconds per frame, or almost two hours in total. | Fixed. Every frame counts for at least 1/16 of the canvas, so the default limits reject this file. The first fix had no effect with the default limit on 32-bit platforms, which the WebAssembly tests in CI found. |

An earlier review found that the animation decoder did not count two of its buffers, which is fixed as well. No finding allows access to memory outside a buffer.

## What was checked

**Unsafe code.** Every use is in [unsafe-audit.md](unsafe-audit.md), and each invariant was checked again. The decoder has no unchecked memory access: spans and vector loads check their bounds. The encoder has two loops without checks, whose index ranges are proven before they start.

**Wrapping arithmetic.** Where a wrapped result is an index, the access is checked, or it is in one of the two loops above. Sizes are computed with overflow checks, or from dimensions that were validated first. Intermediate values of the transforms, the loop filter and the color conversion fit their types for every input. One estimate can wrap: on 32-bit platforms, the predicted size of an encoded image of more than 67 megapixels. It is only used to reserve capacity.

**Traps.** The decoder has one `precondition`, for a range that the frame header check already guarantees. There is no `fatalError`, `try!`, `as!` or forced unwrapping in the library.

**Time.** Decoding takes time proportional to the pixels and the file size. The slowest hostile still image, 256 megapixels in 46 bytes, takes 2.2 seconds on an Apple M5. A file with 65,536 unused prefix code groups takes 0.06 seconds.

**Memory.** Measured at the smallest limit that accepts a file, the peak exceeds the limit by at most 0.3 MiB, for small buffers of fixed size. The limit does not include the file, or the copies of its metadata that `WebPMetadata` returns.

**Encoder input.** Dimensions, row lengths and buffer sizes are validated with overflow checks before anything is allocated.

## Known vulnerabilities of other decoders

| Kind | Examples in libwebp | Test |
|---|---|---|
| Table overflow from an unbalanced prefix code | CVE-2023-4863 | `unbalancedCodesWriteNoTable`, `unbalancedDistanceCodeAfterFullTablesIsRejected`, `tablesStayWithinTheirBound` |
| Reading fields of a chunk that is too short | CVE-2018-25009, CVE-2018-25012, CVE-2020-36330, CVE-2020-36331 | `everyShorterChunkIsHandled` |
| Filtering an alpha plane that is too short | CVE-2018-25010, CVE-2018-25013 | `shortAlphaPlanesAreRejected` |
| Using values of a truncated prefix code | CVE-2018-25014 | `missingCodesAreTruncated` |
| Accepting an output buffer that is too small | CVE-2020-36328 | `outputOneByteTooSmallIsRejected` |
| Excessive allocation for a small file | CVE-2020-36332 | `tinyFilesThatDeclareHugeImagesMeetTheLimits`, `tableGrowthIsReservedBeforeItHappens` |

The public descriptions of these vulnerabilities are short, so the tests cover the kind of bug, not the original files. Use after free and double free (CVE-2016-9969, CVE-2020-36329, CVE-2023-1999) have no counterpart: the package does not manage memory by hand, except for the one allocation of `decodeCGImage`.

## Supply chain

The library has no dependencies. CI actions are pinned to commit hashes, and the benchmark package pins its dependencies in `Benchmarks/Package.resolved`.
