# Decoding untrusted files

Limit the memory and the work that a file can cause, and tell the reasons for a failure apart.

## Overview

The decoder treats every file as untrusted and reports a `WebPError` for a file that it cannot decode. Some valid files are still expensive: a file of a few kilobytes can describe an image that takes a gigabyte, or an animation with thousands of frames. Only the application knows which images it expects, so it should set the limits.

## Set limits

The defaults of ``WebPDecodingLimits`` suit applications that open files of their users. A server usually expects much smaller images:

```swift
let limits = WebPDecodingLimits(
    maximumPixelCount: 16_000_000,
    maximumMemoryByteCount: 256 << 20,
    maximumFrameCount: 1_000,
    maximumAnimationPixelCount: 500_000_000
)
let image = try WebPDecoder.decode(bytes, options: WebPDecodingOptions(limits: limits))
```

| Limit | Restricts | Default |
|---|---|---|
| ``WebPDecodingLimits/maximumPixelCount`` | The size of the image or canvas | 256 million pixels |
| ``WebPDecodingLimits/maximumMemoryByteCount`` | What one decoding call may allocate, including the pixels that it returns | 2 GiB, or 1 GiB on 32-bit platforms |
| ``WebPDecodingLimits/maximumFrameCount`` | The number of frames in an animation | 65,536 |
| ``WebPDecodingLimits/maximumAnimationPixelCount`` | The pixels of all frames together, and so the time to decode an animation | About 4.3 billion pixels, or half of that on 32-bit platforms |

Consider these points when choosing them:

- An image needs four bytes per pixel, so the memory limit should be at least four times the pixel limit, with a few megabytes to spare. An animation needs up to three times as much: its canvas, the returned image and a buffer for a frame.
- ``WebPIncrementalDecoder`` needs up to three times as much too, and its limits apply to the whole image, not to each part of the file.
- The limits apply to one call. A server that decodes several files at the same time needs memory for all of them.
- The decoder cannot limit the size of the file, because it receives the bytes from the application. Limit uploads before reading them into memory.
- There is no time limit. The pixel limits bound the work, so measure how long the largest accepted image takes on your hardware.

## Reject files early

`WebPImageInfo` reads the properties of a file without decoding pixels, so an application can reject a file for its size or for being animated:

```swift
let info = try WebPImageInfo(parsing: bytes)
guard !info.isAnimated, info.width <= 4096, info.height <= 4096 else {
    throw UploadRejected()
}
```

Reading the properties checks the structure of the file, not the compressed pixels, so decoding can still fail. The format has no checksums: a damaged file can also decode without an error, to wrong pixels.

## Handle errors

Every function that reads a file throws a `WebPError`. Its `kind` separates the cases that an application may treat differently, and its description explains the problem in English:

```swift
do {
    let image = try WebPDecoder.decode(bytes, options: options)
    store(image)
} catch {
    switch error.kind {
    case .limitExceeded:
        reject("The image is too large.")
    case .notWebP:
        reject("The file is not a WebP image.")
    default:
        reject("The image is damaged: \(error)")
    }
}
```

Use the description and not `localizedDescription`, which returns only a generic text, because the package does not import Foundation.

A decoding call that fails returns no pixels. ``WebPIncrementalDecoder`` keeps the rows that it decoded before the error. When it writes into your own memory, that memory can contain a part of the image.

## Treat metadata as untrusted

`WebPMetadata` returns the ICC profile and the EXIF and XMP data as they are in the file. This package does not check their contents, so the library that interprets them must be able to handle damaged data. They can also contain private information, such as the place where a photo was taken. Encoding an image does not copy the metadata of the original file unless the caller passes it on.
