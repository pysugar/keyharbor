import Foundation
import ImageIO
import Vision

public enum OTPImage {
    public enum ReadError: LocalizedError {
        case unreadable, notFound, multiple
        public var errorDescription: String? {
            switch self {
            case .unreadable: "无法读取图片，请选择 24 MB 以内的本地图片。"
            case .notFound: "图片中未找到受支持的 TOTP 设置二维码。"
            case .multiple: "图片中有多个验证码，请裁剪后只保留本条目的二维码。"
            }
        }
    }

    public static func setupURI(from file: URL) throws -> String {
        guard file.isFileURL, let bytes = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              bytes <= 24 * 1024 * 1024, let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { throw ReadError.unreadable }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 3072]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw ReadError.unreadable }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: image).perform([request])
        let values = Set((request.results ?? []).compactMap(\.payloadStringValue).filter { TimeCode.read($0) != nil })
        guard let uri = values.first else { throw ReadError.notFound }
        guard values.count == 1 else { throw ReadError.multiple }
        return uri
    }
}
