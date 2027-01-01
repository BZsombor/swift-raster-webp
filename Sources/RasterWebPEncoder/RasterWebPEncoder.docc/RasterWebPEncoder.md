# ``RasterWebPEncoder``

Encode WebP images in pure Swift, without C dependencies or Foundation.

## Overview

Encode RGBA pixels as a lossless WebP file:

```swift
import RasterWebP

let file = try WebPEncoder.encodeLossless(pixels, width: 640, height: 480)
```

Lossless files decode to exactly the pixels that were encoded, including the color of fully transparent pixels, unless ``WebPLosslessEncodingOptions/preservesTransparentColor`` is `false`. The same input and options produce the same file on every platform.

Store a color profile and metadata with the image:

```swift
let file = try WebPEncoder.encodeLossless(
    pixels,
    width: 640,
    height: 480,
    metadata: WebPMetadata(iccProfile: profile, exif: exif),
    options: WebPLosslessEncodingOptions(effort: .best)
)
```

Encode a photo with loss, which makes a much smaller file that looks similar:

```swift
let options = WebPLossyEncodingOptions(quality: 80)    // from 0 to 100, 75 by default
let file = try WebPEncoder.encodeLossy(pixels, width: 640, height: 480, options: options)
```

Transparency stays exact, except that the color of fully transparent pixels is not kept. Colors are stored at half the resolution, so text and thin lines in strong colors get softer. Such images, and those with few colors, are often better without loss.

Encode an animation from images of the whole canvas:

```swift
var encoder = try WebPAnimationEncoder(width: 640, height: 480)
for image in images {
    try encoder.appendLossless(image, duration: .milliseconds(40))
}
let file = try encoder.finish()
```

For photos and video, append lossy frames with ``WebPAnimationEncoder/appendLossy(_:duration:options:)`` instead, or mix both kinds: titles without loss between lossy scenes, for example. A lossless frame after a lossy one is exact, so it stores everything that lossy frames changed again. Changing between the kinds in every frame makes large files.

A lossy frame leaves out changes that are smaller than the loss at its quality. The noise of a camera then stands still where nothing else changes, which makes files much smaller. Small changes that go on, like a slow fade, are stored as soon as they add up. Quality 100 leaves nothing out.

The encoder reads `WebPPixelFormat` and `WebPImage` from RasterWebPCore, which this module re-exports, so a decoded image can be encoded again directly.

## Topics

### Encoding

- ``WebPEncoder``
- ``WebPAnimationEncoder``

### Configuring the encoder

- ``WebPLosslessEncodingOptions``
- ``WebPLossyEncodingOptions``
- ``WebPEncodingEffort``
