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

Encode an animation from images of the whole canvas:

```swift
var encoder = try WebPAnimationEncoder(width: 640, height: 480)
for image in images {
    try encoder.appendLossless(image, duration: .milliseconds(40))
}
let file = try encoder.finish()
```

The encoder reads `WebPPixelFormat` and `WebPImage` from RasterWebPCore, which this module re-exports, so a decoded image can be encoded again directly.

## Topics

### Encoding

- ``WebPEncoder``
- ``WebPAnimationEncoder``

### Configuring the encoder

- ``WebPLosslessEncodingOptions``
- ``WebPEncodingEffort``
