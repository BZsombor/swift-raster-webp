public import RasterWebPCore

extension WebPAnimationEncoder {
    /// Appends a lossy frame, which is much smaller than a lossless one for photos and video.
    ///
    /// The shown frame looks similar, but its colors are not exactly the same. Transparency is
    /// exact, except that the color of fully transparent pixels is not kept. Changes that are
    /// smaller than the loss at this quality, like the noise of a camera, are not stored: that part
    /// of the canvas stays as it is until the changes add up. At quality 100, every change is
    /// stored.
    ///
    /// Lossy and lossless frames can be mixed. A lossless frame after lossy ones is still exact,
    /// and stores the area that they changed again.
    ///
    /// - Parameters:
    ///   - pixels: The pixels of the whole canvas in scan-line order, with straight alpha.
    ///   - bytesPerRow: The distance between the starts of consecutive rows in `pixels`.
    ///   - duration: How long the frame is shown, up to 16,777,215 milliseconds. Files store whole
    ///     milliseconds, so the start of every frame is rounded, and errors do not add up. Many
    ///     viewers show frames of 10 milliseconds or less for longer.
    ///   - pixelFormat: The memory layout of each pixel.
    ///   - options: The options for encoding the frame.
    /// - Throws: A `WebPError` if `pixels` cannot hold the canvas, the duration is negative or too
    ///   long, or the file gets too large. The frame is not appended then.
    public mutating func appendLossy(
        _ pixels: Span<UInt8>,
        bytesPerRow: Int,
        duration: Duration,
        pixelFormat: WebPPixelFormat = .rgba8,
        options: WebPLossyEncodingOptions = WebPLossyEncodingOptions()
    ) throws(WebPError) {
        let milliseconds = try self.milliseconds(for: duration)
        let image = try ARGBImage(
            pixels,
            width: width,
            height: height,
            bytesPerRow: bytesPerRow,
            format: pixelFormat
        )
        let limit = options.quality < 100 ? BaseQuantizer(quality: options.quality).acStep : 0
        var difference = visibleDifference(of: image, clearing: nil, limit: limit)
        var cleared: FrameArea?
        // Clearing the last area only helps where something becomes transparent.
        if image.hasAlpha, let lastArea {
            let other = visibleDifference(of: image, clearing: lastArea, limit: limit)
            if (other.area?.pixelCount ?? 1) < (difference.area?.pixelCount ?? 1) {
                difference = other
                cleared = lastArea
            }
        }

        let frame: Frame
        if let area = difference.area {
            let header = RIFFWriter.frameHeader(area, milliseconds: milliseconds, blends: difference.blends)
            if difference.blends {
                let pixels = storedPixels(of: image, difference: difference, area: area)
                frame = try pixels.withElementSpan { (pixels) throws(WebPError) in
                    try Self.encode(
                        pixels,
                        area: area,
                        bytesPerRow: area.width &* 4,
                        pixelFormat: .rgba8,
                        options: options,
                        header: header
                    )
                }
            } else {
                // The image was loaded from the pixels, so they hold the area too.
                let start = area.y &* bytesPerRow &+ area.x &* pixelFormat.bytesPerPixel
                frame = try Self.encode(
                    pixels.extracting(droppingFirst: start),
                    area: area,
                    bytesPerRow: bytesPerRow,
                    pixelFormat: pixelFormat,
                    options: options,
                    header: header
                )
            }
        } else {
            frame = try Self.unchangedFrame(milliseconds: milliseconds)
        }

        try append(
            frame,
            area: difference.area ?? Self.unchangedArea,
            clearsLastArea: cleared != nil,
            duration: duration,
            canvas: canvas(after: image, difference: difference, clearing: cleared),
            inexactArea: difference.area.map { inexactArea?.union($0) ?? $0 } ?? inexactArea
        )
    }

    /// Appends a lossy frame of tightly packed pixels.
    ///
    /// - Parameters:
    ///   - pixels: The pixels of the whole canvas in scan-line order, with straight alpha and no
    ///     padding between rows.
    ///   - duration: How long the frame is shown, up to 16,777,215 milliseconds. Files store whole
    ///     milliseconds, so the start of every frame is rounded, and errors do not add up.
    ///   - pixelFormat: The memory layout of each pixel.
    ///   - options: The options for encoding the frame.
    /// - Throws: A `WebPError` if `pixels` cannot hold the canvas, the duration is negative or too
    ///   long, or the file gets too large. The frame is not appended then.
    public mutating func appendLossy(
        _ pixels: [UInt8],
        duration: Duration,
        pixelFormat: WebPPixelFormat = .rgba8,
        options: WebPLossyEncodingOptions = WebPLossyEncodingOptions()
    ) throws(WebPError) {
        try pixels.withElementSpan { (span) throws(WebPError) in
            try appendLossy(
                span,
                bytesPerRow: width &* pixelFormat.bytesPerPixel,
                duration: duration,
                pixelFormat: pixelFormat,
                options: options
            )
        }
    }

    /// Appends an image, such as a decoded one, as a lossy frame.
    ///
    /// - Parameters:
    ///   - image: An image of the size of the canvas. Its alpha must be straight.
    ///   - duration: How long the frame is shown, up to 16,777,215 milliseconds. Files store whole
    ///     milliseconds, so the start of every frame is rounded, and errors do not add up.
    ///   - options: The options for encoding the frame.
    /// - Throws: A `WebPError` if the image has premultiplied alpha or another size, the duration
    ///   is negative or too long, or the file gets too large. The frame is not appended then.
    public mutating func appendLossy(
        _ image: WebPImage,
        duration: Duration,
        options: WebPLossyEncodingOptions = WebPLossyEncodingOptions()
    ) throws(WebPError) {
        guard image.width == width, image.height == height else {
            throw WebPError(.frameImageSizeMismatch)
        }
        guard image.alphaMode == .straight else {
            throw WebPError(.premultipliedImage)
        }
        try image.pixels.withElementSpan { (span) throws(WebPError) in
            try appendLossy(
                span,
                bytesPerRow: image.bytesPerRow,
                duration: duration,
                pixelFormat: image.pixelFormat,
                options: options
            )
        }
    }
}

extension WebPAnimationEncoder {
    /// The area of a frame that changes nothing.
    private static var unchangedArea: FrameArea { FrameArea(x: 0, y: 0, width: 1, height: 1) }

    /// Encodes a frame that changes nothing: one transparent pixel, which is the smallest without
    /// loss.
    private static func unchangedFrame(milliseconds: UInt32) throws(WebPError) -> Frame {
        let pixel: [UInt8] = [0, 0, 0, 0]
        return try pixel.withElementSpan { (pixel) throws(WebPError) in
            var image = try ARGBImage(pixel, width: 1, height: 1, bytesPerRow: 4, format: .rgba8)
            return write(
                &image,
                choice: .spatial(subtractsGreen: false, predicts: false),
                configuration: LosslessEncoder.Configuration(.fast),
                header: RIFFWriter.frameHeader(unchangedArea, milliseconds: milliseconds, blends: true)
            )
        }
    }

    /// Encodes the pixels of an area after the header of its frame.
    private static func encode(
        _ pixels: Span<UInt8>,
        area: FrameArea,
        bytesPerRow: Int,
        pixelFormat: WebPPixelFormat,
        options: WebPLossyEncodingOptions,
        header: [UInt8]
    ) throws(WebPError) -> Frame {
        var frame = try LossyEncoder.encode(
            pixels,
            width: area.width,
            height: area.height,
            bytesPerRow: bytesPerRow,
            format: pixelFormat,
            options: options,
            opaqueHeader: header,
            alphaHeader: header
        )
        RIFFWriter.endChunk(at: 0, in: &frame.bytes)
        return (frame.bytes, frame.hasAlpha)
    }

    private func visibleDifference(
        of image: borrowing ARGBImage,
        clearing cleared: FrameArea?,
        limit: Int
    ) -> VisibleDifference {
        image.pixels.withElementSpan { frame in
            canvas.withElementSpan { canvas in
                VisibleDifference(of: frame, from: canvas, width: width, clearing: cleared, limit: limit)
            }
        }
    }

    /// Copies the area of a frame in RGBA order, with the pixels that it does not store transparent.
    private func storedPixels(
        of image: borrowing ARGBImage,
        difference: VisibleDifference,
        area: FrameArea
    ) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: area.pixelCount &* 4)
        image.pixels.withElementSpan { pixels in
            bytes.withMutableElementSpan { bytes in
                var index = 0
                for row in area.y..<(area.y &+ area.height) {
                    for column in area.columns(inRow: row) {
                        if difference.stores(row: row, column: column) {
                            let pixel = pixels[row &* width &+ column]
                            bytes[index] = UInt8(truncatingIfNeeded: pixel &>> 16)
                            bytes[index &+ 1] = UInt8(truncatingIfNeeded: pixel &>> 8)
                            bytes[index &+ 2] = UInt8(truncatingIfNeeded: pixel)
                            bytes[index &+ 3] = UInt8(truncatingIfNeeded: pixel &>> 24)
                        }
                        index &+= 4
                    }
                }
            }
        }
        return bytes
    }

    /// Returns the canvas after a frame: its stored pixels, and the old ones elsewhere.
    private func canvas(
        after image: consuming ARGBImage,
        difference: VisibleDifference,
        clearing cleared: FrameArea?
    ) -> [UInt32] {
        image.pixels.withMutableElementSpan { pixels in
            canvas.withElementSpan { canvas in
                for row in 0..<height {
                    let storedColumns = difference.area?.columns(inRow: row) ?? 0..<0
                    let clearedColumns = cleared?.columns(inRow: row) ?? 0..<0
                    for column in 0..<width {
                        if storedColumns.contains(column), difference.stores(row: row, column: column) { continue }
                        let index = row &* width &+ column
                        pixels[index] = clearedColumns.contains(column) ? 0 : canvas[index]
                    }
                }
            }
        }
        return image.pixels
    }
}
