import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

// Daily photos are viewing copies, not original-photo archives.
// Re-encode pixels rather than copying source metadata.
enum FeedPhotoPreparation {
    static let maximumDimension = 1920
    static let preferredBytes = 768 * 1024
    static let maximumUploadBytes = 50 * 1024 * 1024

    static func prepare(_ data: Data) throws -> Data {
        guard !data.isEmpty, data.count <= maximumUploadBytes else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) else {
            throw URLError(.cannotDecodeContentData)
        }
        // Preserve animated GIFs rather than silently flattening their frames.
        // Their original bytes and metadata are not sanitized by this path.
        if (type as String) == UTType.gif.identifier && CGImageSourceGetCount(source) > 1 {
            return data
        }
        var last: Data?
        for dimension in [maximumDimension, 1600, 1280] {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: dimension,
                kCGImageSourceShouldCacheImmediately: true
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw URLError(.cannotDecodeContentData)
            }
            for quality in [0.84, 0.74, 0.64] {
                let buffer = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(buffer as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
                    throw URLError(.cannotDecodeContentData)
                }
                CGImageDestinationAddImage(destination, image, [
                    kCGImageDestinationLossyCompressionQuality: quality
                ] as CFDictionary)
                guard CGImageDestinationFinalize(destination) else {
                    throw URLError(.cannotDecodeContentData)
                }
                let jpeg = buffer as Data
                last = jpeg
                if jpeg.count <= preferredBytes { return jpeg }
            }
        }
        // The size target is a preference, not a reason to drop a valid photo.
        guard let last, !last.isEmpty, last.count <= maximumUploadBytes else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        return last
    }
}
