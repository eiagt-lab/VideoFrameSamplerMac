import AVFoundation
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct VideoFrameReader {
    private let generator: AVAssetImageGenerator
    private let duration: Double

    init(asset: AVAsset, maximumSize: CGSize, duration: Double = .infinity) {
        self.duration = duration
        generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = maximumSize
    }

    func image(at seconds: Double) throws -> CGImage {
        // AVAssetImageGenerator can return its last frame for a request past EOF.
        guard seconds.isFinite, seconds >= 0, seconds <= duration + 1e-6 else { throw ExportError.frame(seconds) }
        let time = CMTime(seconds: seconds, preferredTimescale: 600)
        return try generator.copyCGImage(at: time, actualTime: nil)
    }
}

enum CompositeExportFormat: String {
    case tiff, png

    var contentType: UTType { self == .tiff ? .tiff : .png }

    init?(url: URL) {
        let ext = url.pathExtension.lowercased()
        self.init(rawValue: ext == "tif" ? "tiff" : ext)
    }

    func write(_ image: CGImage, to url: URL, overwrite: Bool = true) throws {
        // Finalize a sibling file first so a failed encode cannot truncate an existing export.
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".VideoFrameSampler-\(UUID()).\(rawValue)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let output = CGImageDestinationCreateWithURL(temporary as CFURL, contentType.identifier as CFString, 1, nil) else {
            throw ExportError.encoding
        }
        let properties: CFDictionary? = self == .tiff
            ? [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 1]] as CFDictionary : nil
        CGImageDestinationAddImage(output, image, properties)
        guard CGImageDestinationFinalize(output) else { throw ExportError.encoding }
        let flags = overwrite ? UInt32(0) : UInt32(RENAME_EXCL)
        guard renamex_np(temporary.path, url.path, flags) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}

private enum ExportError: LocalizedError {
    case format, selection, background, encoding
    case frame(Double)

    var errorDescription: String? {
        switch self {
        case .format: return "请选择 TIFF 或 PNG 格式。"
        case .selection: return "请至少勾选一张抽帧。"
        case .background: return "无法取得原尺寸背景参考，请在主体曝光中重新选取空背景。"
        case .frame(let time): return String(format: "无法融合 %.3f 秒处的原尺寸帧。", time)
        case .encoding: return "无法写入图像，请检查保存位置与磁盘空间。"
        }
    }
}

enum CompositeExporter {
    enum Background {
        case manual(Double)
        case automatic([Double])

        fileprivate func read(using reader: VideoFrameReader) throws -> MotionCompositor.FramePixels {
            func pixels(at time: Double) throws -> MotionCompositor.FramePixels {
                try autoreleasepool {
                    let image = try reader.image(at: time)
                    guard let pixels = MotionCompositor.rgbaBuffer(from: image) else { throw ExportError.background }
                    return pixels
                }
            }
            switch self {
            case .manual(let time):
                return try pixels(at: time)
            case .automatic(let times):
                let samples = try times.map { try pixels(at: $0) }
                guard let result = MotionCompositor.medianBackground(samples) else { throw ExportError.background }
                return result
            }
        }
    }

    static func export(
        asset: AVAsset, times: [Double], settings: CompositeSettings, background: Background, to url: URL,
        overwrite: Bool = true
    ) async throws -> (width: Int, height: Int) {
        guard let format = CompositeExportFormat(url: url) else { throw ExportError.format }
        guard let firstTime = times.first else { throw ExportError.selection }
        let duration = try await asset.load(.duration).seconds
        let reader = VideoFrameReader(asset: asset, maximumSize: .zero, duration: duration)
        let first = try reader.image(at: firstTime)
        let image: CGImage
        if times.count == 1 && settings.subjectCurve == .linear {
            image = first
        } else {
            let reference = settings.needsBackground(frameCount: times.count) ? try background.read(using: reader) : nil
            guard var accumulator = MotionCompositor.Accumulator(first: first, settings: settings, subjectBackground: reference) else {
                throw ExportError.frame(firstTime)
            }
            for time in times.dropFirst() {
                try autoreleasepool {
                    let next = try reader.image(at: time)
                    guard accumulator.append(next) else { throw ExportError.frame(time) }
                }
            }
            guard let result = accumulator.makeImage() else { throw ExportError.encoding }
            image = result
        }
        try format.write(image, to: url, overwrite: overwrite)
        return (image.width, image.height)
    }
}

enum FrameExporter {
    struct Result {
        var filenames: [String] = []
        var skippedTimes: [Double] = []
    }

    static func write(asset: AVAsset, times: [Double], to directory: URL) throws -> Result {
        let reader = VideoFrameReader(asset: asset, maximumSize: .zero)
        var result = Result()
        var names = Set<String>()
        for (index, time) in times.enumerated() {
            try autoreleasepool {
                guard let image = try? reader.image(at: time) else {
                    result.skippedTimes.append(time)
                    return
                }
                let stamp = String(format: "%07.3f", locale: Locale(identifier: "en_US_POSIX"), time)
                    .replacingOccurrences(of: ".", with: "p")
                let stem = "frame_t_" + stamp
                let name = names.insert(stem).inserted ? "\(stem).png" : "\(stem)_\(index).png"
                try CompositeExportFormat.png.write(image, to: directory.appendingPathComponent(name))
                result.filenames.append(name)
            }
        }
        return result
    }
}
