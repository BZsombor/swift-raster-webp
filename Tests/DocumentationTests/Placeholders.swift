import RasterWebP

// The names that the snippets use for the code of an application.

let file = PackageResources.animation_webp
let pixelsOf640x480 = [UInt8](repeating: 0x7F, count: 640 * 480 * 4)

struct ImageTooLarge: Error {}
struct UploadRejected: Error {}
struct IncompleteImage: Error {}

func show(_ image: WebPImage) {}
func show(_ image: WebPImage, for duration: Duration) {}
func show(_ image: WebPImage, at timestamp: Duration, for duration: Duration) {}
func store(_ image: WebPImage) {}
func reject(_ reason: String) {}
