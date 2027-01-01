# ADR 0012: Lossy frames in animations

**Status:** Accepted

## Context

[ADR 0010](0010-animation-encoder.md) describes how the animation encoder stores the part of the canvas that a frame changes, and [ADR 0011](0011-lossy-encoder.md) how a lossy image is encoded. Lossy frames need both, and one new decision: what counts as a change when the stored pixels are not exact anyway. A camera changes nearly every pixel of every frame by a little. In a prototype with ten frames of a photo with noise of one level, storing every changed pixel made the file ten times larger than leaving the noise out.

## Decision

**Changes are found in cells of 8x8 pixels.** A cell has changed if the alpha of any pixel differs, if the squared error of its colors is above a limit, or if the average of a color has moved by more than half of the limit's root, at most 2. The average separates noise from intent: noise has no direction, so its average stays close to zero, while a faint highlight or a slow fade moves it. Judging every pixel by its largest difference, the other obvious way, stored strong noise and lost faint highlights.

**The limit is the encoder's own error.** The mean squared error that is ignored is the step of the quantizer at the chosen quality, which is close to the error that the encoder causes on photos. A fixed limit either stored noise at low quality or cost up to 3 dB at high quality. At quality 100 the limit is zero, and every change is stored. There is no separate option.

**Frames are compared with the pixels that were last stored.** The encoder keeps the original pixels, before their loss, of what each place of the canvas last stored. A change that is ignored in one frame is therefore still there in the next, and slow changes add up until they are stored. Comparing with the previous frame would lose them for good. Decoding every frame would cost time and give no better answer.

**Lossless frames stay exact.** The encoder remembers the smallest area with every pixel that was stored with loss. A lossless frame counts all of this area as changed, stores it, and the area is empty again. An animation without lossy frames gives the same file as before.

**Blend or replace, by a rule.** Blending leaves the unchanged cells transparent, which costs a few bytes in the `ALPH` chunk. It is used if at least a quarter of the area is unchanged and every changed cell is opaque, because blending translucent pixels is rounded differently by decoders. Encoding both ways and keeping the smaller one made files 0.5% to 0.7% smaller in the prototype, for twice the time.

**The caller chooses between lossy and lossless.** libwebp's `-mixed` option, which tries both for every frame, changed no file in the tests.

**No line at the edge of an area.** Two modes for 4x4 blocks mix the constant pixels outside of an image into its first row or column. At the edge of a photo nobody sees this, but an area can end in the middle of a sky. The encoder does not use these modes there; the TrueMotion mode predicts the same without the constant.

## Consequences

- Where nothing but noise changes, the noise stands still. At high quality this lowers the similarity to a noisy original, and the files are a fraction of the size.
- Faint changes that libwebp leaves out at medium quality are kept, and animations made of them are about twice as large as those of libwebp. [The measurements](../performance/m7-lossy-animation.md) list them.
- Alternating lossy and lossless frames stores the same area again and again.
- The tests check that lossless frames and alpha are exact in every order of the two kinds. `webp-tools animation-encoder-differential` and the `animation-encoder` fuzzer mix them too.
- Better rules for changes alter the bytes of the files, which is not a breaking change (ADR 0008).
