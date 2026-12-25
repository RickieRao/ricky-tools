import Foundation
import ImageIO
import UniformTypeIdentifiers

enum PNGEncoder {
    static func encode(_ flattened: FlattenedImage) throws -> Data {
        let endTiming = CaptureTiming.begin("Encode PNG")
        defer { endTiming() }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw RenderFailure.encoding }
        CGImageDestinationAddImage(destination, flattened.image, [
            kCGImageDestinationEmbedThumbnail: false
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw RenderFailure.encoding }
        // Some Image I/O versions add EXIF even to a new bitmap. Keep only image and color chunks.
        let encoded = data as Data
        var output = encoded.prefix(8)
        var offset = 8
        while offset + 12 <= encoded.count {
            let size = encoded[offset ..< offset + 4].reduce(0) { $0 * 256 + Int($1) }
            let end = offset + size + 12
            guard end <= encoded.count else { throw RenderFailure.encoding }
            let name = String(decoding: encoded[offset + 4 ..< offset + 8], as: UTF8.self)
            switch name {
            case "IHDR", "IDAT", "sRGB", "iCCP", "gAMA", "cHRM", "cICP", "PLTE", "tRNS":
                output.append(encoded[offset ..< end])
            case "IEND":
                output.append(encoded[offset ..< end])
                return output
            default: break
            }
            offset = end
        }
        throw RenderFailure.encoding
    }
}
