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

    static func avatar(_ data: Data) throws -> Data { try picture(data, width: 256, height: 256) }
    static func cover(_ data: Data) throws -> Data { try picture(data, width: 960, height: 360) }

    private static let maxPhoto = 512 * 1024

    /// Ảnh đăng Nhật ký: giữ tỉ lệ, cạnh dài tối đa 1280, nhỏ hơn 512 KB.
    static func photo(_ data: Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 1280,
              ] as CFDictionary)
        else { throw APIError("invalid_image") }
        var scale = 1.0
        // Ảnh nhiều chi tiết thì thu nhỏ dần cho tới khi đủ nhỏ.
        while true {
            let result = try picture(
                data, width: max(1, Int(Double(image.width) * scale)), height: max(1, Int(Double(image.height) * scale)))
            if result.count <= maxPhoto { return result }
            scale *= 0.75
        }
    }

    /// Cắt giữa theo tỉ lệ, thu về đúng cỡ, nền trắng, ghi lại thành JPEG.
    private static func picture(_ data: Data, width: Int, height: Int) throws -> Data {
        let bad = APIError("invalid_avatar")
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw bad }
        let scale = min(Double(image.width) / Double(width), Double(image.height) / Double(height))
        let size = CGSize(width: Double(width) * scale, height: Double(height) * scale)
        let crop = CGRect(
            x: (Double(image.width) - size.width) / 2, y: (Double(image.height) - size.height) / 2,
            width: size.width, height: size.height)
        let target = CGRect(x: 0, y: 0, width: width, height: height)
        guard let square = image.cropping(to: crop),
              let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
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
