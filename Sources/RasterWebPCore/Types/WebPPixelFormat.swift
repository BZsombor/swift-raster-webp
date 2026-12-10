/// The memory layout of pixels.
public struct WebPPixelFormat: Hashable, Sendable {
    package enum Layout: Hashable, Sendable {
        case rgba
        case bgra
        case rgb
        case bgr
    }

    package let layout: Layout

    private init(_ layout: Layout) {
        self.layout = layout
    }

    /// Four bytes per pixel, in red, green, blue, alpha order.
    public static var rgba8: WebPPixelFormat { WebPPixelFormat(.rgba) }

    /// Four bytes per pixel, in blue, green, red, alpha order.
    public static var bgra8: WebPPixelFormat { WebPPixelFormat(.bgra) }

    /// Three bytes per pixel, in red, green, blue order, without alpha.
    public static var rgb8: WebPPixelFormat { WebPPixelFormat(.rgb) }

    /// Three bytes per pixel, in blue, green, red order, without alpha.
    public static var bgr8: WebPPixelFormat { WebPPixelFormat(.bgr) }

    /// The number of bytes that each pixel occupies.
    public var bytesPerPixel: Int {
        switch layout {
        case .rgba, .bgra: 4
        case .rgb, .bgr: 3
        }
    }
}

/// How the color channels of pixels relate to the alpha channel.
public enum WebPAlphaMode: Hashable, Sendable {
    /// Color channels are independent of the alpha channel.
    case straight

    /// Color channels are multiplied by the alpha channel.
    case premultiplied
}
