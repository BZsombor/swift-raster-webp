# Decoding images

Choose the output format, decode from `Data` or into your own memory, and know how much memory decoding needs.

## Choose the product

The `RasterWebP` product decodes and encodes. An application that only decodes can use the `RasterWebPDecoder` product instead, which leaves the encoder out of the binary. The code is the same apart from the import:

```swift
import RasterWebPDecoder

let image = try WebPDecoder.decode(bytes)
```

## Choose the output format

The default output is RGBA with straight alpha. ``WebPDecodingOptions`` selects another order of the channels, three bytes per pixel without alpha, or premultiplied alpha, which most drawing systems expect:

```swift
let options = WebPDecodingOptions(pixelFormat: .bgra8, alphaMode: .premultiplied)
let image = try WebPDecoder.decode(bytes, options: options)
```

The decoder does not convert colors. If `WebPMetadata` returns an ICC profile, the pixels are in the color space of that profile, otherwise they are sRGB. The EXIF orientation is not applied either.

## Decode Foundation data

The package does not import Foundation, but `Data` provides its bytes as a `Span`, which the decoder reads without copying them:

```swift
let data = try Data(contentsOf: url)
let image = try WebPDecoder.decode(data.span)
```

This works on every system version that the package supports. In contrast, the `span` property of `Array` needs macOS 26 or iOS 26, so ``WebPDecoder`` also accepts an array directly.

``WebPAnimationDecoder`` accepts only an array. <doc:DecodingAnimations> shows how to pass `Data` to it.

## Decode away from the main actor

Decoding runs on the thread that calls it and uses no other threads. ``WebPDecoder`` has no shared state, so several images can be decoded at the same time. The image is `Sendable`, so a concurrent function can decode it for the user interface:

```swift
@concurrent
func loadImage(at url: URL) async throws -> WebPImage {
    let data = try Data(contentsOf: url)
    return try WebPDecoder.decode(data.span)
}
```

## Decode into your own memory

A decoding call can write into memory that already exists, such as a buffer that is used again for every image. The caller reads the size first and provides the memory:

```swift
let info = try WebPImageInfo(parsing: data.span)
guard info.width <= 8192, info.height <= 8192 else {
    throw ImageTooLarge()
}

let bytesPerRow = info.width * 4
var pixels = Data(count: bytesPerRow * info.height)
var output = pixels.mutableSpan
try WebPDecoder.decode(data.span, into: &output, bytesPerRow: bytesPerRow)
```

Check the size before allocating memory for it: the limits of the options apply only to the decoding call, and a file of a few bytes can claim a canvas of billions of pixels.

Rows can have padding, with a larger `bytesPerRow`. Decoding needs no second copy of the image if the format has four bytes per pixel, the rows have no padding and the memory starts at a multiple of four bytes. Otherwise the decoder allocates four bytes per pixel for the duration of the call.

## Know the memory that decoding needs

An image takes four bytes per pixel, so a photo with 24 million pixels takes 96 MB. Decoding happens in place, in the memory of the result. Besides the file and the pixels, decoding such a photo needed less than 4 MB in the project's measurements.

The formats with three bytes per pixel do not save memory in ``WebPDecoder/decode(_:options:)-([UInt8],_)``. Their pixels are packed after decoding, and the array keeps the storage of four bytes per pixel.

``WebPDecodingLimits`` restricts the memory that a call may allocate. <doc:DecodingUntrustedFiles> explains how to choose the limits.
