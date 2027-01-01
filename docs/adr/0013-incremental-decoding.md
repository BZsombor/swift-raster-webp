# ADR 0013: Decoding a file while it arrives

**Status:** Accepted

Numbers 0010 to 0012 belong to the animation and lossy encoders, which were written earlier on other branches.

## Context

A browser or an image loader can show the upper part of an image before its download ends. `WebPDecoder` needs the complete file, and decoding the whole file again for every part that arrives would take time that grows with the square of the number of parts.

## Decision

**One type that takes the whole file so far.** `WebPIncrementalDecoder.update` receives everything that has arrived, like `WebPIUpdate` of libwebp. The application usually collects the file anyway, so the decoder does not keep a second copy. There is no variant that appends parts.

**The same decoders.** Decoding at once and in parts run the same code for the bitstreams. The entropy decoders stop when they would use bits that are not there, and continue from a saved state. A value counts only if it used no missing bits, so a part never ends in the middle of a wrong value.

**Lossy images continue at the macroblock that was incomplete.** The modes of all macroblocks are in the first partition, which must have arrived completely. Only the coefficients can be missing. Before each macroblock that could run out of data, the decoder saves its state, which is a few dozen bytes.

**Lossless images continue at the row that was incomplete.** The state before a row is the bit reader, the position and the color cache. Pixels can refer to any earlier pixel as it was before the inverse transforms, so the decoder keeps both forms of the image, which takes four more bytes per pixel. The alternative was to run the transforms on the whole image whenever it is shown. They take 45 to 77% of the decoding time.

**Prefix codes are read again from their start** if they were incomplete, but only after the data has grown by a quarter. This limits the repeated work without a saved state for every table.

**`image()` returns the full size and does not throw.** Missing rows are transparent, so the image keeps its place while it grows. The memory of one returned image is part of the limit from the beginning. It therefore cannot fail later, and the function needs no error.

**A file is incomplete until it has the size that its header declares.** Missing data is never an error, because the decoder cannot know that no more will come. The application compares `decodedRowCount` with the height when the download ends. All other errors are final, and the rows before them stay available.

**Animations show their first frame** once it is complete. The purpose is a quick preview. Playing an animation that is still arriving would need a second interface for waiting between frames.

## Consequences

Decoding at once is as fast as before. Programs that only decode complete files become larger as well, because Swift keeps public types in the binary. [The measurements](../performance/m7-incremental-decoder.md) have the numbers.

The fuzz target `incremental` and the targets for the two bitstreams compare decoding in parts with decoding at once.
