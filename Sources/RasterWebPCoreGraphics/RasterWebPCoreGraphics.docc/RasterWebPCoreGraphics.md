# ``RasterWebPCoreGraphics``

Decode WebP files to `CGImage` and encode `CGImage` as WebP, on Apple platforms.

## Overview

Decode a file into an image that is ready to draw. The pixels are decoded straight into the memory of the image, and the image has the color space of the file:

```swift
import RasterWebP
import RasterWebPCoreGraphics

let image = try WebPDecoder.decodeCGImage(bytes)
```

Show it in SwiftUI, with a scale of 1 to use one point per pixel:

```swift
struct WebPView: View {
    let image: CGImage

    var body: some View {
        Image(decorative: image, scale: 1)
    }
}
```

Create the images of an animation. Premultiplied BGRA is the format that CoreGraphics draws without converting it:

```swift
let colorSpace = try WebPMetadata(parsing: bytes).makeColorSpace()
let options = WebPDecodingOptions(pixelFormat: .bgra8, alphaMode: .premultiplied)
var decoder = try WebPAnimationDecoder(bytes, options: options)

while let frame = try decoder.nextFrame() {
    show(try frame.image.makeCGImage(colorSpace: colorSpace), for: frame.duration)
}
```

Encode an image. Its color space is stored as an ICC profile, unless it is sRGB:

```swift
let file = try WebPEncoder.encodeLossless(image)
```

`encodeLossy(_:metadata:options:)` makes much smaller files for photos.

With the lossless method, images with eight bits per component, RGB colors and no premultiplied alpha are stored exactly. Premultiplied, deeper and other images are converted first.

The EXIF orientation of a file is not applied to the image. `WebPMetadata` returns the EXIF metadata.

On platforms without CoreGraphics, this module is empty.

## Topics

### Decoding

- ``RasterWebPDecoder/WebPDecoder``

### Converting decoded images

- ``RasterWebPCore/WebPImage``
- ``RasterWebPCore/WebPMetadata``

### Encoding

- ``RasterWebPEncoder/WebPEncoder``
- ``RasterWebPEncoder/WebPAnimationEncoder``
