#if canImport(CoreGraphics)
    public import CoreGraphics
    public import RasterWebPCore
    public import RasterWebPEncoder

    extension WebPEncoder {
        /// Encodes a `CGImage` as a lossless WebP file.
        ///
        /// Images with eight bits per component, RGB colors and no premultiplied alpha are stored
        /// exactly. Other images are converted to that form first, which can change their colors:
        ///
        /// - Premultiplied colors are divided by their alpha and rounded. The file gives back the same
        ///   premultiplied values, but a color cannot be more precise than its premultiplied one.
        /// - Images with more bits per component, and images that are not RGB, such as gray, indexed
        ///   and CMYK ones, are drawn into an RGB image with eight bits per component.
        ///
        /// The file stores the ICC profile of the image's color space, unless that is sRGB or a device
        /// color space.
        ///
        /// - Parameters:
        ///   - image: The image to encode.
        ///   - metadata: The metadata to store in the file. Its ICC profile, if there is one, replaces
        ///     the profile of the image without converting the pixels.
        ///   - options: The options for encoding.
        /// - Returns: The contents of the WebP file.
        /// - Throws: A `WebPError` if the image is wider or higher than 16383 pixels or cannot be
        ///   converted, or if the metadata is too large for a WebP file.
        public static func encodeLossless(
            _ image: CGImage,
            metadata: WebPMetadata = WebPMetadata(),
            options: WebPLosslessEncodingOptions = WebPLosslessEncodingOptions()
        ) throws(WebPError) -> [UInt8] {
            // Checked before the conversion, which allocates memory for every pixel.
            guard image.width <= maximumDimension, image.height <= maximumDimension else {
                throw WebPError(.invalidImageSize)
            }
            let source = try StraightImage(image)
            let metadata = WebPMetadata(
                iccProfile: metadata.iccProfile ?? source.iccProfile,
                exif: metadata.exif,
                xmp: metadata.xmp
            )
            return try encodeLossless(source.image, metadata: metadata, options: options)
        }
    }
#endif
