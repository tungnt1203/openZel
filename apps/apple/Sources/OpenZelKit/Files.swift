import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Thông tin để tải và giải mã một file, nằm trong tin nhắn đã mã hoá.
public struct FileRef: Codable, Hashable, Sendable {
    public let id: String
    let key: Data
    let sha256: Data
    public let name: String
    public let size: Int

    public var isImage: Bool {
        UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .image) == true
    }

    /// Tin nhắn thoại là file âm thanh đặt tên theo mẫu, kèm số giây.
    private static let voicePrefix = "tin-nhan-thoai-"

    public static func voiceName(seconds: Int) -> String { "\(voicePrefix)\(seconds)s.m4a" }

    public var voiceSeconds: Int? {
        guard name.hasPrefix(Self.voicePrefix), name.hasSuffix("s.m4a") else { return nil }
        return Int(name.dropFirst(Self.voicePrefix.count).dropLast("s.m4a".count)).flatMap { $0 > 0 ? $0 : nil }
    }
}

public let maxFileSize = 25 * 1024 * 1024

enum Files {
    static func seal(_ data: Data) throws -> (ciphertext: Data, key: Data) {
        let key = SymmetricKey(size: .bits256)
        return (try AES.GCM.seal(data, using: key).combined!, key.withUnsafeBytes { Data($0) })
    }

    /// Kiểm tra mã băm trước khi giải mã.
    static func open(_ ciphertext: Data, _ file: FileRef) throws -> Data {
        guard Data(SHA256.hash(data: ciphertext)) == file.sha256,
              let box = try? AES.GCM.SealedBox(combined: ciphertext),
              let data = try? AES.GCM.open(box, using: SymmetricKey(data: file.key))
        else { throw APIError("bad_file") }
        return data
    }

    static let avatarSize = 256

    /// Cắt vuông ở giữa, thu về 256 điểm, nền trắng, ghi lại thành JPEG.
    static func avatar(_ data: Data) throws -> Data {
        let bad = APIError("invalid_avatar")
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1024,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw bad }
        let side = min(image.width, image.height)
        let crop = CGRect(x: (image.width - side) / 2, y: (image.height - side) / 2, width: side, height: side)
        let target = CGRect(x: 0, y: 0, width: avatarSize, height: avatarSize)
        guard let square = image.cropping(to: crop),
              let context = CGContext(
                data: nil, width: avatarSize, height: avatarSize, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw bad }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(target)
        context.interpolationQuality = .high
        context.draw(square, in: target)
        let output = NSMutableData()
        guard let result = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw bad }
        CGImageDestinationAddImage(
            destination, result, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw bad }
        return output as Data
    }

    /// Bỏ vị trí và các thông tin kèm theo ảnh, chỉ giữ hướng ảnh.
    /// Không phải ảnh tĩnh thì trả nguyên. Ảnh mà không làm sạch được thì báo lỗi.
    static func stripMetadata(_ data: Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source),
              [UTType.jpeg, .png, .heic, .tiff, .webP].contains(where: { $0.identifier == type as String })
        else { return data }
        let output = NSMutableData()
        guard CGImageSourceGetCount(source) > 0,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let destination = CGImageDestinationCreateWithData(output, type, 1, nil)
        else { throw APIError("image_metadata") }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var kept: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.92]
        kept[kCGImagePropertyOrientation] = properties?[kCGImagePropertyOrientation]
        CGImageDestinationAddImage(destination, image, kept as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw APIError("image_metadata") }
        return output as Data
    }
}
