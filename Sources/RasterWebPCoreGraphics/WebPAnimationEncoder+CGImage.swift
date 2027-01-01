#if canImport(CoreGraphics)
    public import CoreGraphics
    public import RasterWebPCore
    public import RasterWebPEncoder

    extension WebPAnimationEncoder {
        /// Appends a `CGImage` as a frame without loss.
        ///
        /// The image is converted like a still image, as `WebPEncoder.encodeLossless(_:metadata:options:)`
        /// for a `CGImage` describes. A file has only one color profile, so the color space of the
        /// image is not stored. If the frames are not sRGB, pass their common ICC profile, such as
        /// `colorSpace.copyICCData()`, in the metadata of the encoder.
        ///
        /// - Parameters:
        ///   - image: An image of the size of the canvas.
        ///   - duration: How long the frame is shown, up to 16,777,215 milliseconds. Files store whole
        ///     milliseconds, so the start of every frame is rounded, and errors do not add up.
        ///   - options: The options for encoding the frame.
        /// - Throws: A `WebPError` if the image has another size than the canvas or cannot be
        ///   converted, the duration is negative or too long, or the file gets too large. The frame
        ///   is not appended then.
        public mutating func appendLossless(
            _ image: CGImage,
            duration: Duration,
            options: WebPLosslessEncodingOptions = WebPLosslessEncodingOptions()
        ) throws(WebPError) {
            // Checked before the conversion, which allocates memory for every pixel.
            guard image.width == width, image.height == height else {
                throw WebPError(.frameImageSizeMismatch)
            }
            try appendLossless(StraightImage(image).image, duration: duration, options: options)
        }

        /// Appends a `CGImage` as a lossy frame, which is much smaller than a lossless one for photos
        /// and video.
        ///
        /// The image is converted like a lossless frame, and its color space is not stored either.
        ///
        /// - Parameters:
        ///   - image: An image of the size of the canvas.
        ///   - duration: How long the frame is shown, up to 16,777,215 milliseconds. Files store whole
        ///     milliseconds, so the start of every frame is rounded, and errors do not add up.
        ///   - options: The options for encoding the frame.
        /// - Throws: A `WebPError` if the image has another size than the canvas or cannot be
        ///   converted, the duration is negative or too long, or the file gets too large. The frame
        ///   is not appended then.
        public mutating func appendLossy(
            _ image: CGImage,
            duration: Duration,
            options: WebPLossyEncodingOptions = WebPLossyEncodingOptions()
        ) throws(WebPError) {
            // Checked before the conversion, which allocates memory for every pixel.
            guard image.width == width, image.height == height else {
                throw WebPError(.frameImageSizeMismatch)
            }
            try appendLossy(StraightImage(image).image, duration: duration, options: options)
        }
    }
#endif
