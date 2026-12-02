import Foundation
import CoreGraphics
import UniformTypeIdentifiers

extension UTType {
    static let solidClip = UTType(exportedAs: "local.codex.videoframesampler.clip", conformingTo: .json)
}

/// A calibrated segment. Coordinates are fractions of the displayed image, measured from its top left.
struct SolidClipPreset: Decodable {
    let video: String
    let start, end, interval: Double
    let threshold, repairRadius: Int
    let backgroundTime: Double?
    private let left, top, right, bottom: Double

    var region: CGRect { CGRect(x: left, y: top, width: right - left, height: bottom - top) }

    func videoURL(relativeTo preset: URL) -> URL {
        URL(fileURLWithPath: video, relativeTo: preset.deletingLastPathComponent()).standardizedFileURL
    }

    static func read(_ url: URL) throws -> Self {
        let preset = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard !preset.video.isEmpty, preset.start >= 0, preset.end > preset.start, preset.interval > 0,
              (0...255).contains(preset.threshold), (0...12).contains(preset.repairRadius),
              preset.left >= 0, preset.right <= 1, preset.left < preset.right,
              preset.top >= 0, preset.bottom <= 1, preset.top < preset.bottom,
              preset.backgroundTime.map({ $0 >= 0 }) ?? true else { throw CocoaError(.fileReadCorruptFile) }
        let video = preset.videoURL(relativeTo: url)
        guard FileManager.default.isReadableFile(atPath: video.path) else {
            throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: video.path])
        }
        return preset
    }
}
