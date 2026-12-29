# Changelog

This file lists the notable changes. The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and version numbers are chosen according to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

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

[Unreleased]: https://github.com/BZsombor/swift-raster-webp/compare/0.5.1...HEAD
[0.5.1]: https://github.com/BZsombor/swift-raster-webp/releases/tag/0.5.1
[0.5.0]: https://github.com/BZsombor/swift-raster-webp/releases/tag/0.5.0
[0.4.0]: https://github.com/BZsombor/swift-raster-webp/releases/tag/0.4.0
[0.3.0]: https://github.com/BZsombor/swift-raster-webp/releases/tag/0.3.0
[0.2.0]: https://github.com/BZsombor/swift-raster-webp/releases/tag/0.2.0
[0.1.0]: https://github.com/BZsombor/swift-raster-webp/releases/tag/0.1.0
