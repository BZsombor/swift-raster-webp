# Decoding files while they arrive

Show the upper part of an image before its file has been downloaded completely.

## Overview

``WebPIncrementalDecoder`` decodes the rows whose data is there and continues when more arrives. Append every part of the file to the same array and pass all of it:

```swift
var decoder = WebPIncrementalDecoder()
var bytes: [UInt8] = []
for try await part in download {
    bytes += part
    try decoder.update(bytes)
    if let image = decoder.image() {
        show(image)
    }
}
```

The decoder does not keep the file, so it needs the earlier bytes in every call. It does not decode them again.

The image has its full size from the start. The rows that are still missing are transparent, or black in a pixel format without alpha. ``WebPIncrementalDecoder/info`` has the size before the first row, as soon as the header of the file is there, so an application can reserve the space.

## Show the image at the right time

``WebPIncrementalDecoder/image()`` copies all pixels and converts them to the output format. A file that arrives in hundreds of parts does not need hundreds of images, so create one only when there is something new to show:

```swift
let previousRowCount = decoder.decodedRowCount
try decoder.update(bytes)
if decoder.decodedRowCount > previousRowCount, let image = decoder.image() {
    show(image)
}
```

An application can also wait until some time has passed since the last image.

How early the first rows appear depends on the file. WebP stores the description of the whole image before its pixels, which takes about the first tenth of a typical photo and can take more than half of a small lossy icon. After that, the rows appear about as fast as the file arrives. An animation appears when its first frame is complete. The decoder returns only that frame; use ``WebPAnimationDecoder`` for the others, once the whole file is there.

## Check that the file is complete

Missing data is not an error, because it may still arrive. When the download has ended, check whether the image did too:

```swift
guard let info = decoder.info, decoder.decodedRowCount == info.height else {
    throw IncompleteImage()
}
```

Any other problem throws a `WebPError`. After that, every further call throws the same error, and ``WebPIncrementalDecoder/image()`` still returns the rows that were decoded before.

For a file that is not damaged, the finished image is the one that ``WebPDecoder`` returns. Its rows do not change after they have appeared.

## Know the cost

If the whole file is already there, use ``WebPDecoder``, which needs less memory. Besides the file, this decoder keeps four bytes per pixel for a lossy image and eight for a lossless one. Every image that it returns takes four more. ``WebPDecodingLimits`` applies to the decoder and one such image.
