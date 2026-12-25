# ADR 0009: CoreGraphics integration

**Status:** Accepted

## Context

Most applications on Apple platforms need a `CGImage`. Creating one from decoded pixels is short, but it is easy to get the byte order, the alpha or the color space wrong. The opposite direction is harder: a `CGImage` can hold pixels in many formats, and most images with transparency have premultiplied alpha, while a WebP file stores straight alpha.

## Decision

**A separate product.** `RasterWebPCoreGraphics` extends the types of the package with four functions: `WebPDecoder.decodeCGImage`, `WebPImage.makeCGImage`, `WebPMetadata.makeColorSpace` and `WebPEncoder.encodeLossless` for a `CGImage`. `RasterWebP` does not re-export it, so programs that do not import it do not link CoreGraphics. On other platforms the module is empty, so a package that depends on it still builds there.

**Decoding without a copy.** `decodeCGImage` allocates the pixels, decodes into them and hands them to the image. The format is premultiplied BGRA, or BGRA marked as opaque for a file without transparency. The memory limit counts the pixels, as in every other decoding call.

**Color space.** An image has the color space of the file's ICC profile. RFC 9649 says that a file without one is sRGB. A profile that CoreGraphics cannot read, or that is not an RGB profile, is ignored in the same way.

**Exact encoding where the format allows it.** RGB pixels with eight bits per component are read directly, in any channel order. Straight and opaque ones are stored exactly.

**Premultiplied images are accepted.** Their colors are divided by alpha and rounded to the nearest value. Multiplying by alpha again gives back every premultiplied value, which the tests check for all combinations, so nothing visible is lost. The core encoder still rejects premultiplied pixels, because there the caller chose the format. Rejecting them here would exclude most images with transparency.

**Other formats are drawn.** Deeper, gray, indexed and CMYK images are drawn into eight-bit RGB. The color space is kept if CoreGraphics can draw into it. Otherwise it becomes Display P3 for a wide-gamut image and sRGB for any other.

**The profile of the image is stored**, unless it is sRGB, which is the default of the format, or a device color space, which has no profile.

## Not included

The EXIF orientation is not applied, because that would change the size and the pixels of the image. There is no animation player: `makeCGImage` converts one frame.
