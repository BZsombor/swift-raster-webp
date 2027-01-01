# ADR 0010: How the animation encoder stores frames

**Status:** Accepted

## Context

RFC 9649, section 2.7, lets a frame cover any area of the canvas at even coordinates, replace the canvas or be blended over it, and clear its area before the next frame. It does not say how an encoder should use this. [ADR 0008](0008-public-api-1.0.md) sketched the API: frames of the whole canvas go in, and the encoder decides the rest. This record covers those decisions, for frames without loss. The code is written from the specification, and libwebp's `WebPAnimEncoder` served as a reference for behavior and results ([ADR 0003](0003-implementation-sources.md)).

## Decision

**Exact frames.** Decoding gives back every appended frame, pixel by pixel. The encoder keeps the canvas that a decoder shows after the last frame and compares the next one with it. Only the smallest area that covers every changed pixel is stored.

**Blending only opaque and transparent pixels.** A blended frame may leave its unchanged pixels transparent, which often makes it much smaller. It is used only when every changed pixel is opaque. Decoders round differently when they blend translucent pixels, or work with premultiplied colors, but all of them agree on opaque and transparent ones. A frame with a changed translucent pixel replaces its area instead.

**The smaller way, by the existing estimate.** Transparent pixels in place of unchanged ones can also make a frame larger, by about 8% for a scrolling page or a panning camera. So the encoder ranks both ways with the same estimate that chooses the transforms of a still image, or with the quick trials of the `best` effort, and encodes the frame once.

**Clearing the last area when that makes the change smaller.** For a shape that moves over a transparent canvas, clearing its old place leaves only the new one to store. The encoder compares both canvases and takes the smaller area. Encoding both instead saved 16 bytes over twelve test animations, so it does not. A frame has its disposal flag in its own chunk, but whether to set it is known only with the next frame. The encoder then changes that one bit, and no frame waits in a buffer.

**One frame in the file for every appended one.** libwebp drops a frame that changes nothing and extends the one before it. This encoder stores one transparent or unchanged pixel, which takes 40 bytes. The *n*-th decoded frame is then always the *n*-th appended one, and no duration grows past its 24 bits.

**Rounded start times.** A file stores whole milliseconds. Rounding each duration would make an animation of 60 frames per second 2% slower, because 16.67 becomes 17 every time. The encoder rounds the time at which each frame starts instead, and stores the differences, so the error is never more than half a millisecond. Whole milliseconds are stored unchanged.

**No key frames.** A key frame can be shown without the frames before it, which makes seeking faster and files larger. Players go through the frames in order, so the encoder does not insert any. An option can add them later.

**The container.** A single frame also makes an animation, because a still image would lose its duration and the loop count. The background color is transparent. The alpha flag is set when any stored frame has transparent pixels, which can be true although every frame is opaque.

**`finish()` is mutating.** It returns the file and starts over. A consuming function would describe the end of the encoder better, but callers keep a copy of a copyable value alive, so the frames could not be released while they are joined into the file.

## Consequences

- Files do not depend on how a decoder rounds blended pixels. The tests decode them with this package's decoder and, on Apple platforms, ImageIO, and `webp-tools animation-encoder-differential` with libwebp's `WebPAnimDecoder`.
- The encoder needs one canvas more than a still image, plus the encoded frames. [The measurements](../performance/m7-animation-encoder.md) compare its size, speed and memory with libwebp's.
- `WebPImageInfo.hasAlpha` can be true for an animation that never shows a transparent pixel.
- All frames of an animation share one ICC profile, given when the encoder is created.
- Key frames and merging equal frames can be added without breaking the API. [ADR 0012](0012-lossy-animation-frames.md) adds lossy frames.
