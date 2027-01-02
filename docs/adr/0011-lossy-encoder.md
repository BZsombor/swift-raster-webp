# ADR 0011: How the lossy encoder works

**Status:** Accepted

## Context

RFC 6386 describes how a VP8 frame is decoded, and leaves every choice of the encoder open: the prediction modes, the quantizers, the segments, the filter and the probabilities. [ADR 0008](0008-public-api-1.0.md) sketched the API, `encodeLossy` with a quality. This record covers the choices. The code is written from the specifications. libwebp served as a reference for behavior and results, whose code and constants are not used ([ADR 0003](0003-implementation-sources.md)). A prototype compared the possible parts on photos and screenshots before the Swift code was written, and the constants were tuned on one half of the images and checked on the other.

## Decision

**One pass over the pixels, and one before it that only measures.** The first pass finds out how busy each macroblock is. The second predicts, transforms and quantizes it row by row and keeps its modes and levels in one compact list. The probabilities are computed from the whole list, so the frame is written last. A second round with the costs of the first one made files 0.6% smaller for twice the time, so there is none.

**Modes by cost.** The mode of a whole macroblock is the one whose residual has the smallest Hadamard transform. For 4x4 blocks, the same measure picks one to four candidates, which are then encoded completely and compared by squared error and bits. The cheaper of the two ways is used. Without 4x4 modes, files were 10% to 20% larger; trying all ten completely instead of four gained almost nothing.

**Three effort levels.** `fast` encodes one candidate, `balanced` four, and `best` also chooses each level for the smallest cost. That choice weighs bits less than the choice of modes does, because it would remove fine texture otherwise.

**Four segments for the eye.** Errors are easier to see in smooth areas than in busy ones, so the busiest macroblocks get coarser steps. This costs a few percent in PSNR, a plain average of errors, and gains more in SSIM, which is closer to what people see. All three measures are published, also where one is worse.

**The color error is passed on.** Rounding gives neighboring blocks of a smooth area errors of the same sign, which tint a whole area of a sky or a face. Every chroma block therefore passes a quarter of the error of its average on to the block on its right, and a quarter to the one below. On most smooth test gradients this made the colors 1 to 3 dB more precise, in files that were about a tenth larger. Photos of the same RGB quality became slightly smaller, those of the same brightness quality slightly larger.

**A quality number like libwebp's.** The quantizer for each quality comes from a small table that was fitted to measured sizes, not to libwebp's formula. Existing habits, such as 75 for photos on the web, keep their meaning.

**Integers only.** Costs, errors and choices are integers of fixed widths, so the same input gives the same file on every platform.

**Transparency without loss.** The alpha channel is a VP8L image in an `ALPH` chunk. libwebp can also reduce its levels, which nobody has asked for here. The filters of the chunk made files larger with this encoder and are not used. An alpha channel has few different values that repeat all the time, so it has its own settings: larger blocks, a price for changing the predictor, and copies chosen by their cost, which also tries the nearby distances with the shortest codes.

**Hidden colors are free.** Nobody sees the color of a fully transparent pixel, so the encoder replaces it with the average of the visible ones around it. That saves bits and keeps the color from bleeding into the edges of the visible shape. There is no option to keep it: a lossy file changes colors anyway.

**No failure for large images.** The modes of all macroblocks must fit in 512 KB, which a very large image at a high quality can exceed. The encoder then makes 4x4 modes more expensive and tries again, and finally leaves them out, which fits for the largest possible image. This costs time and size, but only where the alternative is an error.

## Consequences

- [The measurements](../performance/m7-lossy-encoder.md) compare size at equal quality, speed and memory with libwebp's.
- The tests check that the encoder predicts from exactly the pixels that the decoder reconstructs. `webp-tools lossy-encoder-differential` compares the decoded files with `dwebp`, and a fuzzer covers random input.
- A better choice of modes or levels changes the bytes of the files, which is not a breaking change (ADR 0008).
- The constant tables of VP8 moved from the decoder to `RasterWebPCore`, so that both codecs share them.
- A target size, sharper chroma, lossy frames in animations and settings for the filter can be added without breaking the API.
