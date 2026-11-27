# ``RasterWebPEncoder``

Encode WebP images in pure Swift, without C dependencies or Foundation.

## Overview

Encode RGBA pixels as a lossless WebP file:

```swift
import RasterWebP

let file = try WebPEncoder.encodeLossless(pixels, width: 640, height: 480)
```

Lossless files decode to exactly the pixels that were encoded, including the color of fully transparent pixels, unless ``WebPEncodingOptions/preservesTransparentColor`` is `false`. The same input and options produce the same file on every platform.

Store a color profile and metadata with the image:

```swift
var options = WebPEncodingOptions(effort: .best)
options.metadata = WebPMetadata(iccProfile: profile, exif: exif)
let file = try WebPEncoder.encodeLossless(pixels, width: 640, height: 480, options: options)
```

The encoder reads `WebPPixelFormat` and `WebPImage` from RasterWebPCore, which this module re-exports, so a decoded image can be encoded again directly.

## Topics

### Encoding

- ``WebPEncoder``

### Configuring the encoder

- ``WebPEncodingOptions``
- ``WebPEncodingEffort``
