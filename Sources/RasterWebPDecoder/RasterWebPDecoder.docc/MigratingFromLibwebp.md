# Migrating from libwebp

Find the counterparts of libwebp's functions, and the differences that matter when replacing it or a Swift wrapper around it.

## Overview

For still images and animations, this package decodes to the same pixels as libwebp with its default settings and straight alpha. The project checks this with the test files of libwebp and with random images. The functions differ in shape: results are values that Swift frees automatically, and errors are thrown.

## Replace decoding functions

| libwebp | This package |
|---|---|
| `WebPGetInfo`, `WebPGetFeatures` | `WebPImageInfo(parsing:)` |
| `WebPDecodeRGBA`, `WebPDecodeBGRA`, `WebPDecodeRGB`, `WebPDecodeBGR` | ``WebPDecoder/decode(_:options:)-([UInt8],_)`` with a `pixelFormat` |
| `WebPDecodeRGBAInto` and its variants | ``WebPDecoder/decode(_:into:bytesPerRow:options:)`` |
| `WebPDecode` with `MODE_rgbA` or `MODE_bgrA` | The `premultiplied` alpha mode in ``WebPDecodingOptions`` |
| `WebPAnimDecoder` | ``WebPAnimationDecoder`` |
| `WebPDemuxGetFrame` | ``WebPAnimationDecoder/frames`` |
| `WebPDemuxGetChunk` for `ICCP`, `EXIF` and `XMP ` | `WebPMetadata(parsing:)` |

A decoding function that returned a pointer to free becomes a call that returns an image:

```swift
let options = WebPDecodingOptions(pixelFormat: .bgra8)
let image = try WebPDecoder.decode(bytes, options: options)
```

Watch for these differences:

- **Complete files.** `WebPGetInfo` needs only the first bytes of a file, while `WebPImageInfo` reads the complete file and reports a part of it as truncated.
- **Animated files.** `WebPDecode` reports an animated file as unsupported, while ``WebPDecoder`` returns its first frame. Check `WebPImageInfo.isAnimated` where that matters.
- **Times of frames.** `WebPAnimDecoderGetNext` returns the time at which a frame ends. ``WebPAnimationFrame/timestamp`` is the time at which it starts, and ``WebPAnimationFrame/duration`` says how long it is shown.
- **Premultiplied animations.** libwebp blends premultiplied values in its premultiplied modes. This package always blends straight values and converts the result, which can differ in the last bit.
- **Limits.** The decoder rejects images above the limits of ``WebPDecodingLimits``. <doc:DecodingUntrustedFiles> lists the defaults.

## Replace encoding functions

| libwebp | This package |
|---|---|
| `WebPEncodeLosslessRGBA` and its variants | `WebPEncoder.encodeLossless` |
| `WebPConfig.method` and `quality`, for lossless files | `WebPLosslessEncodingOptions.effort` |
| `WebPEncodeRGBA` and its variants | `WebPEncoder.encodeLossy` |
| `WebPConfig.quality` and `method`, for lossy files | `WebPLossyEncodingOptions.quality` and `effort` |
| `WebPConfig.exact` | `WebPLosslessEncodingOptions.preservesTransparentColor` |
| `WebPMuxSetChunk` for metadata | The `metadata` parameter of `encodeLossless` and `encodeLossy` |
| `WebPAnimEncoder` | `WebPAnimationEncoder` |

libwebp changes the color of fully transparent pixels by default, even in lossless files. This package keeps it. To get libwebp's behavior, which usually makes smaller files, turn that off:

```swift
let options = WebPLosslessEncodingOptions(preservesTransparentColor: false)
let file = try WebPEncoder.encodeLossless(pixels, width: 640, height: 480, options: options)
```

`WebPAnimEncoderAdd` takes the time at which a frame starts, while `WebPAnimationEncoder` takes how long it is shown. It also keeps frames that change nothing, which libwebp merges with the one before. Each frame is lossless or lossy, as the caller chooses; there is no counterpart of `allow_mixed`, which tries both.

A quality number gives lossy files of about the same size and quality as in libwebp, but not the same bytes.

The encoder expects straight alpha and reports an error for a `WebPImage` with premultiplied alpha.

## Replace a wrapper that returns platform images

On Apple platforms, the `RasterWebPCoreGraphics` product decodes to `CGImage`, which `UIImage`, `NSImage` and SwiftUI's `Image` accept:

```swift
let image = try WebPDecoder.decodeCGImage(bytes)
```

## Know what is missing

This package has no counterpart for these features of libwebp:

- near-lossless encoding;
- the other settings of `WebPConfig` for lossy files, such as a target size, the filter, the number of segments and lossy alpha;
- decoding a file while it arrives;
- scaling or cropping while decoding;
- decoding to YUV, or to pixels of 16 bits;
- decoding with several threads.
