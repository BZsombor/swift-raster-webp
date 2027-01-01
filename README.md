# swift-raster-webp

WebP support written entirely in Swift, with no C dependencies and no Foundation requirement.

This package is the first building block of **raster**, a planned cross-platform image library for Swift.

It decodes every kind of WebP file: lossless and lossy images, transparency and animations, and it reads ICC profiles and EXIF and XMP metadata. It encodes lossless and lossy images and animations.

## Requirements

- Swift 6.3 or later
- macOS 13, iOS 16, tvOS 16, watchOS 9 or visionOS 1 on Apple platforms
- Linux, Windows, Android or WebAssembly, which CI also builds for

## Usage

Add the package to your `Package.swift`:

```swift
.package(url: "https://github.com/BZsombor/swift-raster-webp.git", from: "1.0.0-rc.1")
```

```swift
.product(name: "RasterWebP", package: "swift-raster-webp")
```

An application that only decodes can use the `RasterWebPDecoder` product instead, which leaves the encoder out of the binary.

Decode an image:

```swift
import RasterWebP

let image = try WebPDecoder.decode(bytes)

print(image.width, image.height)
print(image.pixels.count)    // RGBA, four bytes per pixel
```

Choose the output format and limit the resources that untrusted files can use:

```swift
var options = WebPDecodingOptions()
options.pixelFormat = .bgra8
options.alphaMode = .premultiplied
options.limits.maximumPixelCount = 50_000_000

let image = try WebPDecoder.decode(bytes, options: options)
```

Decode the frames of an animation, whose times are `Duration` values. `WebPDecoder` returns the first frame of an animated file:

```swift
var decoder = try WebPAnimationDecoder(bytes)

while let frame = try decoder.nextFrame() {
    show(frame.image, at: frame.timestamp, for: frame.duration)
}
```

Encode pixels as a lossless WebP file. The file decodes to exactly these pixels, and the same input gives the same file on every platform:

```swift
let file = try WebPEncoder.encodeLossless(pixels, width: 640, height: 480)    // RGBA by default
```

Choose the effort, store a color profile and metadata, or encode a decoded image again:

```swift
let file = try WebPEncoder.encodeLossless(
    pixels,
    width: 640,
    height: 480,
    pixelFormat: .bgra8,
    metadata: WebPMetadata(iccProfile: profile, exif: exif),
    options: WebPLosslessEncodingOptions(effort: .best)    // .fast, .balanced (default) or .best
)
let again = try WebPEncoder.encodeLossless(try WebPDecoder.decode(bytes))
```

Encode a photo with loss, which makes a much smaller file that looks similar. Transparency stays exact:

```swift
let options = WebPLossyEncodingOptions(quality: 80)    // from 0 to 100, 75 by default
let file = try WebPEncoder.encodeLossy(pixels, width: 640, height: 480, options: options)
```

Encode an animation from images of the whole canvas. Only what changes between two frames is stored, and every frame decodes to exactly its pixels:

```swift
var encoder = try WebPAnimationEncoder(width: 640, height: 480)
for image in images {
    try encoder.appendLossless(image, duration: .milliseconds(40))
}
let file = try encoder.finish()
```

For photos and video, append lossy frames instead, or mix both kinds. Changes too small to be stored at the chosen quality, like the noise of a camera, are left out:

```swift
try encoder.appendLossy(image, duration: .milliseconds(40), options: options)
```

Read the properties of a file without decoding it, and its color profile and metadata:

```swift
let info = try WebPImageInfo(parsing: bytes)
print(info.width, info.height, info.compression, info.hasAlpha, info.isAnimated)

let metadata = try WebPMetadata(parsing: bytes)
print(metadata.iccProfile?.count ?? 0, metadata.exif?.count ?? 0, metadata.xmp?.count ?? 0)
```

On Apple platforms, the separate `RasterWebPCoreGraphics` product converts to and from `CGImage`, with the color space of the file:

```swift
import RasterWebPCoreGraphics

let image = try WebPDecoder.decodeCGImage(bytes)
let file = try WebPEncoder.encodeLossless(image)
```

## Guides

- [Decoding images](Sources/RasterWebPDecoder/RasterWebPDecoder.docc/DecodingImages.md): output formats, Foundation's `Data`, your own memory, and how much memory decoding needs
- [Decoding animations](Sources/RasterWebPDecoder/RasterWebPDecoder.docc/DecodingAnimations.md): playing, repeating and reusing memory
- [Decoding untrusted files](Sources/RasterWebPDecoder/RasterWebPDecoder.docc/DecodingUntrustedFiles.md): limits, errors and metadata
- [Migrating from libwebp](Sources/RasterWebPDecoder/RasterWebPDecoder.docc/MigratingFromLibwebp.md): counterparts, differences and missing features
- [Example](Examples/README.md): a command-line program that prints the properties of WebP files

## Performance

Compared with every independent WebP decoder we found, on one thread, in the same Linux container on an Apple M5:

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/performance/charts/speed-photo-q75-dark.svg">
  <img alt="Lossy decoding speed: libwebp 144, zenwebp 120, swift-raster-webp 102, image-webp 67, ImageSharp 53, Go 50, jwebp 41 and TwelveMonkeys 25 megapixels per second" src="docs/performance/charts/speed-photo-q75-light.svg">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/performance/charts/speed-photo-lossless-dark.svg">
  <img alt="Lossless decoding speed: libwebp 72, zenwebp 60, swift-raster-webp 55, image-webp 50, jwebp 50, ImageSharp 41, Go 35 and TwelveMonkeys 21 megapixels per second" src="docs/performance/charts/speed-photo-lossless-light.svg">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/performance/charts/memory-photo-lossless-dark.svg">
  <img alt="Extra memory for lossless decoding: swift-raster-webp 2.5 MB, Go 5.5 MB, TwelveMonkeys 65 MB, zenwebp 71 MB, image-webp 74 MB, libwebp 95 MB, jwebp 128 MB and ImageSharp 226 MB" src="docs/performance/charts/memory-photo-lossless-light.svg">
</picture>

swift-raster-webp decodes every file of the libwebp test corpus to the same pixels as libwebp, uses no platform intrinsics and checks the bounds of every memory access while decoding. See [the full comparison](docs/performance/comparison.md) for small images, binary size, macOS with Apple's ImageIO, the method and a script that reproduces it.

The lossless encoder, compared with libwebp 1.6.0 on 147 icons, screenshots, photos and textures:

| Encoder | Size | Speed | Extra memory, 24 Mpx photo |
|---|---:|---:|---:|
| libwebp `-z 1` | 103.6% | 10.0 Mpx/s | 30.8 bytes/pixel |
| libwebp `-z 6` (default) | 100% | 4.2 Mpx/s | 30.3 bytes/pixel |
| libwebp `-z 9` | 98.5% | 0.28 Mpx/s | 55.3 bytes/pixel |
| swift-raster-webp `.fast` | 106.2% | 39.2 Mpx/s | 5.4 bytes/pixel |
| swift-raster-webp `.balanced` (default) | 100.4% | 14.5 Mpx/s | 5.5 bytes/pixel |
| swift-raster-webp `.best` | 97.6% | 3.8 Mpx/s | 5.4 bytes/pixel |

libwebp still writes smaller icons. Two of the encoder's loops skip bounds checks after checking their ranges up front; [the encoder's measurements](docs/performance/m5-vp8l-encoder.md) cover each category, the method and the binary size.

The lossy encoder, compared with libwebp 1.6.0 on 12 photos of the Kodak set. The size is that of files that are equally close to the original, by their structural similarity (SSIM), an automatic measure:

| Encoder | Size | Speed | Extra memory |
|---|---:|---:|---:|
| libwebp `-m 4` (default) | 100% | 20.3 Mpx/s | 4.4 bytes/pixel |
| libwebp `-m 6` | 99.4% | 9.6 Mpx/s | 4.3 bytes/pixel |
| swift-raster-webp `.fast` | 100.9% | 43.5 Mpx/s | 1.2 bytes/pixel |
| swift-raster-webp `.balanced` (default) | 97.5% | 31.2 Mpx/s | 1.2 bytes/pixel |
| swift-raster-webp `.best` | 96.2% | 17.4 Mpx/s | 1.2 bytes/pixel |

By other measures and on other images the results differ, as [the measurements](docs/performance/m7-lossy-encoder.md) show.

Animations of ten lossless frames, compared with libwebp 1.6.0's `WebPAnimEncoder` in twelve kinds of changes put together from the same images, as geometric means:

| Encoder | Size | Time | Extra memory |
|---|---:|---:|---:|
| libwebp, default | 100% | 100% | 100% |
| libwebp, smallest size | 98.6% | 244% | 133% |
| swift-raster-webp `.fast` | 107.5% | 8% | 16% |
| swift-raster-webp `.balanced` (default) | 101.2% | 17% | 16% |
| swift-raster-webp `.best` | 97.6% | 74% | 16% |

These are not recordings, and real animations can give other results. [The measurements](docs/performance/m7-animation-encoder.md) list every animation.

Lossy animations, compared with `img2webp -lossy` at quality 75 in 21 kinds of changes, are 52% smaller on average in the five with camera noise. In 14 others they are 1% smaller, but only because of one animation with two distant icons: without it, they are 1% larger. The two with faint changes are twice as large, because this package keeps changes that libwebp leaves out. On average, the frames are slightly closer to the originals. [The measurements](docs/performance/m7-lossy-animation.md) show where this is not so.

## Roadmap

- [x] RIFF container parsing and image properties
- [x] Lossless decoding (VP8L)
- [x] Lossy decoding (VP8) with alpha
- [x] Animation decoding, and ICC, EXIF and XMP access
- [x] Lossless encoding (VP8L) with metadata
- [ ] The 1.0 release
- [x] Animation encoding with lossless frames
- [x] Lossy encoding (VP8) with alpha
- [x] Lossy frames in encoded animations

Ideas for later versions, without a schedule or a promise:

- [ ] Decoding a file while it arrives
- [ ] Decoding row by row, for thumbnails of large images

## Implementation

The code is written from the WebP specifications, [RFC 9649](https://www.rfc-editor.org/rfc/rfc9649.html) and [RFC 6386](https://www.rfc-editor.org/rfc/rfc6386.html). Libraries in other languages serve only as references for comparing approaches and verifying results. No code is copied or ported from them.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Please report security issues as described in [SECURITY.md](SECURITY.md).

## License

Licensed under the [Apache License 2.0](LICENSE). Some tables come from the WebP specifications and are under BSD licenses, which [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) contains.

### Patents

The Apache License 2.0 grants rights only from the contributors to this project. Others may hold patents on the video format VP8, which lossy WebP images use:

- Google publishes a [patent license](https://www.webmproject.org/license/bitstream/) for implementations of the WebM specifications, which include VP8. It covers Google's own patents.
- The [VP8 cross-license](https://www.webmproject.org/cross-license/vp8/faq/) covers patents of further companies. Each organization accepts it for itself.

The patent terms on these pages do not mention WebP by name, nor its lossless format VP8L. This project does not assess whether you need either license. This section is not legal advice.

### No warranty

This is a free open source project, provided as is, without warranty, support or liability of any kind, as sections 7 and 8 of the license describe.
