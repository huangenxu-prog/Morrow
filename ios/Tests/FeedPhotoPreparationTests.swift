import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

@main struct FeedPhotoPreparationTests {
    static func main() throws {
        let w = 2400, h = 1800
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { fatalError("fixture context") }
        context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        guard let image = context.makeImage() else { fatalError("fixture image") }
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(buffer as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { fatalError("fixture destination") }
        CGImageDestinationAddImage(destination, image, [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 30.0, kCGImagePropertyGPSLatitudeRef: "N", kCGImagePropertyGPSLongitude: 120.0, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "Private fixture"]
        ] as CFDictionary)
        precondition(CGImageDestinationFinalize(destination))
        guard let original = CGImageSourceCreateWithData(buffer as CFData, nil),
              let originalProperties = CGImageSourceCopyPropertiesAtIndex(original, 0, nil) as? [String: Any],
              originalProperties[kCGImagePropertyGPSDictionary as String] != nil else { fatalError("GPS fixture missing") }
        let result = try FeedPhotoPreparation.prepare(buffer as Data)
        guard let source = CGImageSourceCreateWithData(result as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
              let height = properties[kCGImagePropertyPixelHeight as String] as? Int else { fatalError("output decode") }
        precondition(max(width, height) <= 1920 && height > width, "dimension or orientation")
        precondition(properties[kCGImagePropertyGPSDictionary as String] == nil, "GPS retained")
        let tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
        precondition(tiff?[kCGImagePropertyTIFFModel as String] == nil, "device model retained")
        precondition(result.count <= FeedPhotoPreparation.preferredBytes)
        do {
            _ = try FeedPhotoPreparation.prepare(Data([1, 2, 3]))
            fatalError("invalid input accepted")
        } catch {}
        print("FEED_PHOTO_PREPARATION_TESTS_OK")
    }
}
