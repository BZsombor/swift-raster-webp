# ADR 0008: The public API of 1.0

**Status:** Accepted

## Context

After 1.0, breaking changes are meant to come only with a new major version. This record reviews every public declaration of `RasterWebPCore`, `RasterWebPDecoder` and `RasterWebPEncoder` as of commit 25a7a24, and decides what changes before then. It also sketches the features planned after 1.0, lossy encoding, animation encoding and incremental decoding, to make sure that they can be added without breaking anything.

The review used three tests: whether a name says what it means at the point of use, whether two parts of the API do the same thing differently, and whether a planned feature would need a different shape. The shapes below were compiled as stubs with Swift 6.4 on macOS, for a macOS 13 target, and with Swift 6.3 on Linux.

## Breaking changes

| # | Before | After |
|---|---|---|
| 1 | `WebPDecoder.decode(_:into: consuming MutableSpan<UInt8>, …)` | `into: inout MutableSpan<UInt8>` |
| 2 | `duration: Int` and `timestamp: Int`, in milliseconds, in `WebPAnimationFrame`, `WebPFrameTiming` and `WebPFrameInfo` | `duration: Duration` and `timestamp: Duration` |
| 3 | `WebPFrameDisposal.none` | `WebPFrameDisposal.keep` |
| 4 | `WebPEncodingOptions.metadata` | A `metadata:` parameter of `encodeLossless` |
| 5 | `WebPEncodingOptions` | `WebPLosslessEncodingOptions` |
| 6 | `encodeLossless(…, format:)` | `encodeLossless(…, pixelFormat:)` |

**1. An `inout` output span.** `WebPAnimationDecoder.nextFrame(into:)` already takes its output `inout`, while `WebPDecoder` consumes it. A function that receives an `inout MutableSpan` cannot pass it on to a consuming parameter: the compiler reports a missing reinitialization. The `inout` form works there and for repeated decoding into the same memory. Its cost is that a caller must name the span in a variable first.

**2. `Duration` for times.** Only the documentation says that the integers are milliseconds. The standard library's `Duration` is available on every platform that the package supports, carries its unit, represents every stored value exactly, and goes straight into `Task.sleep(for:)`. A caller that needs a number divides: `frame.duration / .seconds(1)`. The type change also makes arithmetic and comparisons with integers fail to compile, instead of silently meaning something else.

**3. `keep` instead of `none`.** Compared with an optional, such as `frames.last?.disposal == .none`, `.none` means `Optional.none`. The compiler only warns, and the comparison is wrong.

**4. Metadata is content, not a setting.** Options describe how to encode, and the same options serve many images, while an ICC profile or EXIF data belongs to one file. In an animation, options apply to each frame but metadata to the whole file, so an animation encoder could not use options that hold metadata.

**5. Options for one kind of compression.** Lossy encoding will need a quality and perhaps settings for alpha, which mean nothing for a lossless file. With one shared type, `encodeLossless` would accept them and ignore them. `preservesTransparentColor` also needs different defaults: `true` keeps the promise of lossless encoding, while a lossy file has no exact colors to protect. `WebPEncodingEffort` stays shared.

**6. One name for the pixel format.** `WebPImage` and `WebPDecodingOptions` call it `pixelFormat`.

The old names are not kept as deprecated aliases. The changelog lists the replacements.

## Additions

- **`WebPImage(pixels:width:height:bytesPerRow:pixelFormat:alphaMode:)`**, a public initializer that throws a `WebPError` of kind `invalidImage` when the size, the row size and the pixels do not fit together. `bytesPerRow` defaults to tightly packed rows. A decoded image can then be changed and encoded again. It also gives callers with padded rows in an array a way to encode them without unsafe code: `Array.span` needs macOS 26, while the package supports macOS 13.
- **`WebPDecodingLimits.init` with all four limits.** Today it takes two of them.
- **A default `pixelFormat` of `.rgba8`** in the `Span` variant of `encodeLossless`, like in the array variant.

## Clarified behavior

- **`maximumMemoryByteCount`** covers everything that a decoding call allocates, including the pixels it returns, but not the file or memory that the caller provides. Up to and including 0.5.0, `WebPAnimationDecoder` did not count the image that `nextFrame()` returns, nor the frame buffer that it keeps while later frames are drawn straight onto the canvas, so it could exceed the limit by the size of the canvas and of the largest frame. The security audit before 1.0 measures whether any other allocation escapes the count.
- **`maximumFrameCount` and `maximumAnimationPixelCount`** apply to `WebPAnimationDecoder` only. `WebPDecoder` decodes a single frame.
- **Error messages.** `WebPError` describes itself through `description`. Foundation's `localizedDescription` returns a generic text, because the package does not import Foundation and so cannot conform to `LocalizedError`. The documentation says to use `String(describing:)`.

## Kept as it is

- **`WebPAnimationFrame` repeats the three fields of `WebPFrameTiming`.** Nesting a `timing` value would remove the repetition but make the most common use longer, `frame.timing.duration` instead of `frame.duration`.
- **Enums and structs.** `WebPCompression`, `WebPAlphaMode`, `WebPFrameBlending` and `WebPFrameDisposal` stay enums, because the file format closes their sets of values. `WebPPixelFormat`, `WebPError.Kind` and `WebPEncodingEffort` stay structs with static values, so that values can be added.
- **`WebPAnimationDecoder` takes an array only.** It keeps the file between calls, so it must own it. A `Span` would have to be copied.
- **A separate CoreGraphics module**, described in [ADR 0009](0009-coregraphics-integration.md), adds functions to the existing types and is not re-exported by `RasterWebP`.
- **No Foundation module.** `Data.span` and `Data.mutableSpan` work with the existing functions from macOS 13 on, and with `FoundationEssentials` on Linux.
- **Default limits** of 256 million pixels and 2 GiB (1 GiB on 32-bit platforms). The documentation recommends lower values for servers.

## Room for later features

None of these is part of 1.0, and their details may change. They only add declarations.

```swift
// Lossy encoding
let file = try WebPEncoder.encodeLossy(image, metadata: metadata, options: .init(quality: 80))

// Animation encoding
var encoder = try WebPAnimationEncoder(width: 640, height: 480, loopCount: 0, metadata: metadata)
try encoder.appendLossless(image, duration: .milliseconds(40))
try encoder.appendLossy(image, duration: .milliseconds(40), options: .init(quality: 80))
let animation = try encoder.finish()

// Incremental decoding
var decoder = WebPIncrementalDecoder(options: options)
try decoder.append(data.span)
if let header = decoder.header { layOut(header.width, header.height) }
```

- An animation stores whole milliseconds in 24 bits, so the encoder must round a `Duration` and reject one that is too long.
- An incremental decoder cannot return a `WebPImageInfo` early. The frame count and the presence of EXIF and XMP are only known at the end of the file, so it needs its own, smaller header type.
- Multithreading, near-lossless encoding and cancellation can become new options or new functions.

## What counts as a breaking change

This describes how version numbers are chosen. It is an intention, not a commitment to users.

A change is breaking if code that uses the public API no longer compiles, or if a valid file decodes to different pixels. These changes are not breaking:

- the bytes that the encoder writes, although they always decode to the same pixels;
- the `WebPError.Kind` and the message for a particular invalid file;
- the minimum Swift version and the minimum versions of Apple platforms;
- how much of a damaged file is accepted.

The package is distributed as source and does not aim for binary compatibility.

## Consequences

- Users of 0.5.0 must adapt their code once. All six changes ship together in 1.0.0-rc.1.
- The compiler reports every change, with one exception: text made by interpolating a time changes from `40` to `0.04 seconds`.
- From the first 1.0 tag on, release candidates included, the API compatibility check in CI fails on breaking changes. It compares only products, so `RasterWebPCore` is a product too.
