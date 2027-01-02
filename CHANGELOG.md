# Changelog

This file lists the notable changes. The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and version numbers are chosen according to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- `WebPAnimationEncoder`, which writes animations with lossless frames, a loop count and metadata. It takes images of the whole canvas and stores only what changes between them, and every frame decodes to exactly its pixels. Durations are `Duration` values, whose rounding errors do not add up.
- `WebPAnimationEncoder.appendLossless` for a `CGImage`, in `RasterWebPCoreGraphics`.
- `WebPEncoder.encodeLossy`, which writes lossy (VP8) images with a quality from 0 to 100, three effort levels, exact transparency and metadata. The same input gives the same file on every platform.
- `WebPEncoder.encodeLossy` for a `CGImage`, in `RasterWebPCoreGraphics`.

### Changed

- The error for metadata that makes a file too large has a more general message, because the frames of an animation can do the same.

## [1.0.0] - 2027-01-02

The code of the library is the same as in 1.0.0-rc.1. Code written for 0.5 must be adapted once, as the [notes of 1.0.0-rc.1](https://github.com/BZsombor/swift-raster-webp/releases/tag/1.0.0-rc.1) describe.

### Changed

- The guides show how to decode an animation from `Data`, which text of an error to display, and how to encode a WebP file again with its exact pixels and metadata.

## [1.0.0-rc.1] - 2026-12-31

The API changed in six places. Code written for 0.5 must be adapted once; the compiler reports each place, and the entries under Changed give the replacements.

### Added

- `RasterWebPCoreGraphics`, a separate product for Apple platforms: `WebPDecoder.decodeCGImage`, `WebPImage.makeCGImage`, `WebPMetadata.makeColorSpace` and `WebPEncoder.encodeLossless` for a `CGImage`, with the color space of the file or the image. Colors of a premultiplied `CGImage` are converted to straight alpha, so that conversion is not bit-exact.
- `WebPImage(pixels:width:height:bytesPerRow:pixelFormat:alphaMode:)`, which checks that the size and the pixels fit together, for encoding changed or padded pixels.
- `WebPDecodingLimits.init` takes all four limits.
- `pixelFormat` defaults to `.rgba8` in the `Span` variant of `encodeLossless` too.
- Guides for decoding images, animations and untrusted files, and for migrating from libwebp.
- `Examples/webp-info`, a command-line program that prints the properties of WebP files.
- `THIRD_PARTY_NOTICES.md`, with the BSD licenses of the tables that come from RFC 6386 and RFC 9649. Earlier versions lack these notices.

### Changed

- **Breaking:** `WebPDecoder.decode(_:into:)` takes the output span `inout` instead of consuming it, like `WebPAnimationDecoder.nextFrame(into:)`. Store the span in a variable and pass it with `&`.
- **Breaking:** `duration` and `timestamp` in `WebPAnimationFrame`, `WebPFrameTiming` and `WebPFrameInfo` are of type `Duration` instead of milliseconds as `Int`. Use `frame.duration / .milliseconds(1)` for a number of milliseconds. Text made by interpolating a time also changes, from `40` to `0.04 seconds`, which the compiler does not report.
- **Breaking:** `WebPFrameDisposal.none` is now `WebPFrameDisposal.keep`.
- **Breaking:** Metadata is a parameter, `encodeLossless(…, metadata:)`, instead of a property of the encoding options.
- **Breaking:** `WebPEncodingOptions` is now `WebPLosslessEncodingOptions`.
- **Breaking:** The `format:` parameter of `encodeLossless` is now `pixelFormat:`.
- Lossy images decode about 3% faster.

## [0.5.1] - 2026-12-29

### Fixed

- `maximumMemoryByteCount` now also counts the image that `WebPAnimationDecoder` returns and the buffer it keeps between frames, the growing tables of lossless images, and the row buffers of lossy images. A crafted file could use about 2.5 times the limit.
- `WebPAnimationDecoder` throws the error of a damaged still image again on later calls, until `reset()`, instead of returning `nil`.

### Changed

- Each frame of an animation counts for at least 1/16 of the canvas toward `maximumAnimationPixelCount`, because every call returns the whole canvas. A file with many tiny frames on a huge canvas could take hours with the default limits.

## [0.5.0] - 2026-12-27

### Added

- Lossless (VP8L) encoding with `WebPEncoder.encodeLossless`, from RGBA, BGRA, RGB or BGR pixels, with or without row padding, or from a decoded `WebPImage`. The same input gives the same file on every platform.
- `WebPEncodingOptions` with three effort levels (`.fast`, `.balanced`, `.best`), ICC, EXIF and XMP metadata in a `VP8X` container, and `preservesTransparentColor` to let the encoder clear the color of fully transparent pixels.
- `WebPMetadata(iccProfile:exif:xmp:)` for creating metadata to encode.
- `WebPError.Kind.invalidImage` for pixels, sizes, layouts and metadata that cannot form a WebP file.

### Changed

- `WebPPixelFormat`, `WebPAlphaMode` and `WebPImage` moved from `RasterWebPDecoder` to `RasterWebPCore`, because the encoder uses them too. `RasterWebPDecoder` re-exports `RasterWebPCore`, so code that imports either module keeps compiling.

## [0.4.0] - 2026-11-25

### Added

- Animation decoding with `WebPAnimationDecoder`, frame by frame, bit-exact with libwebp's `WebPAnimDecoder`, also into caller-provided memory.
- `WebPFrameInfo` for reading the position, size, timing, blending and disposal of every frame without decoding.
- `WebPMetadata` for reading the ICC profile and the EXIF and XMP metadata.
- `maximumFrameCount` and `maximumAnimationPixelCount` limits for untrusted animations.

### Changed

- `WebPDecoder` decodes the first frame of an animated file instead of reporting an unsupported feature.

## [0.3.0] - 2026-11-21

### Added

- Lossy (VP8) image decoding, bit-exact with libwebp's `dwebp`, including segments, both loop filters and multiple token partitions.
- Transparency in lossy images, from raw and lossless-compressed `ALPH` chunks with every filter.

## [0.2.0] - 2026-11-20

### Added

- Lossless (VP8L) image decoding with `WebPDecoder`.
- RGBA, BGRA, RGB and BGR output, with straight or premultiplied alpha.
- Decoding into caller-provided memory.
- Pixel and memory limits for untrusted files.

## [0.1.0] - 2026-11-18

### Added

- RIFF container parsing.
- `WebPImageInfo` for reading image properties without decoding pixels.

[Unreleased]: https://github.com/BZsombor/swift-raster-webp/compare/1.0.0...HEAD
[1.0.0]: https://github.com/BZsombor/swift-raster-webp/releases/tag/1.0.0
[1.0.0-rc.1]: https://github.com/BZsombor/swift-raster-webp/releases/tag/1.0.0-rc.1
[0.5.1]: https://github.com/BZsombor/swift-raster-webp/releases/tag/0.5.1
[0.5.0]: https://github.com/BZsombor/swift-raster-webp/releases/tag/0.5.0
[0.4.0]: https://github.com/BZsombor/swift-raster-webp/releases/tag/0.4.0
[0.3.0]: https://github.com/BZsombor/swift-raster-webp/releases/tag/0.3.0
[0.2.0]: https://github.com/BZsombor/swift-raster-webp/releases/tag/0.2.0
[0.1.0]: https://github.com/BZsombor/swift-raster-webp/releases/tag/0.1.0
