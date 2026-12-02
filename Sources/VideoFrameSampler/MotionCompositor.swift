import Foundation
import CoreGraphics

enum CompositeBlendMode: String, CaseIterable, Identifiable {
    case lighten = "亮部保留"
    case alpha = "透明叠加"
    case darken = "暗部保留"

    var id: String { rawValue }
}

struct CompositeSettings: Equatable {
    let mode: CompositeBlendMode
    let differenceThreshold: Int
    let brightnessThreshold: Int
    let alphaPercent: Int
    let subjectCurve: SubjectExposureCurve
    let solidSubject: SolidSubjectOptions?

    init(
        mode: CompositeBlendMode,
        differenceThreshold: Int = 0,
        brightnessThreshold: Int? = nil,
        alphaPercent: Int = 45,
        subjectCurve: SubjectExposureCurve = .linear,
        solidSubject: SolidSubjectOptions? = nil
    ) {
        self.mode = mode
        self.differenceThreshold = min(max(differenceThreshold, 0), 255)
        self.brightnessThreshold = min(max(brightnessThreshold ?? (mode == .darken ? 255 : 0), 0), 255)
        self.alphaPercent = min(max(alphaPercent, 0), 100)
        self.subjectCurve = subjectCurve
        self.solidSubject = mode == .alpha ? solidSubject : nil
    }

    func needsBackground(frameCount: Int) -> Bool {
        subjectCurve != .linear || (solidSubject != nil && frameCount > 1)
    }

    var summary: String {
        switch mode {
        case .lighten:
            return "变化阈值 \(differenceThreshold)，亮度 ≥ \(brightnessThreshold)"
        case .darken:
            return "变化阈值 \(differenceThreshold)，亮度 ≤ \(brightnessThreshold)"
        case .alpha:
            if let solidSubject {
                return "实心主体，阈值 \(differenceThreshold)，轮廓修补 \(solidSubject.repairRadius)，不透明度 \(alphaPercent)%"
            }
            return "变化阈值 \(differenceThreshold)，叠加强度 \(alphaPercent)%"
        }
    }
}

enum MotionCompositor {
    typealias FramePixels = (data: [UInt8], width: Int, height: Int)

    struct EstimatedBackground {
        let times: [Double]
        let pixels: FramePixels
    }

    static func estimateBackground(from frames: [(time: Double, image: CGImage)]) -> EstimatedBackground? {
        guard let first = frames.first?.image else { return nil }
        let candidates = frames.filter { $0.image.width == first.width && $0.image.height == first.height }
        guard candidates.count >= 3 else { return nil }
        let count = candidates.count >= 5 ? 5 : 3
        let chosen = (0..<count).map { i in
            let index = Int((Double(i * (candidates.count - 1)) / Double(count - 1)).rounded())
            return candidates[index]
        }
        let pixels = chosen.compactMap { rgbaBuffer(from: $0.image) }
        guard pixels.count == count, let background = medianBackground(pixels) else { return nil }
        return EstimatedBackground(times: chosen.map(\.time), pixels: background)
    }

    // The temporal median rejects a moving object wherever the background
    // is visible in most samples, including where the object was in frame one.
    static func medianBackground(_ frames: [FramePixels]) -> FramePixels? {
        guard let first = frames.first, frames.count == 3 || frames.count == 5,
              frames.allSatisfy({ $0.width == first.width && $0.height == first.height }) else { return nil }
        let samples = frames.map(\.data)
        let a = samples[0], b = samples[1], c = samples[2]
        var median = a
        if samples.count == 3 {
            for i in median.indices {
                median[i] = medianOfThree(a[i], b[i], c[i])
            }
        } else {
            let d = samples[3], e = samples[4]
            for i in median.indices {
                // Discard the extremes of the first two pairs.
                let lower = max(min(a[i], b[i]), min(c[i], d[i]))
                let upper = min(max(a[i], b[i]), max(c[i], d[i]))
                median[i] = medianOfThree(lower, upper, e[i])
            }
        }
        return (median, first.width, first.height)
    }

    private static func medianOfThree(_ a: UInt8, _ b: UInt8, _ c: UInt8) -> UInt8 {
        max(min(a, b), min(max(a, b), c))
    }

    private static func difference(_ color: SIMD3<UInt8>, from pixels: [UInt8], at offset: Int) -> Int {
        max(abs(Int(color.x) - Int(pixels[offset])),
            abs(Int(color.y) - Int(pixels[offset + 1])),
            abs(Int(color.z) - Int(pixels[offset + 2])))
    }

    private static func luminance(_ color: SIMD3<UInt8>) -> Int {
        (299 * Int(color.x) + 587 * Int(color.y) + 114 * Int(color.z)) / 1000
    }

    private struct SubjectExposure {
        let reference: [UInt8]
        let table: [UInt8]
        let threshold: Int

        func apply(to color: SIMD3<UInt8>, alpha: UInt8, at offset: Int) -> SIMD3<UInt8> {
            let distance = difference(color, from: reference, at: offset)
            guard distance >= threshold, alpha > 0 else { return color }

            let y = luminance(color)
            let white = Int(alpha)
            let input = (y * 255 + white / 2) / white
            let target = (Int(table[input]) * white + 127) / 255
            // Feather borderline changes in color distance to protect noise and fine edges.
            let feather = min(12, 256 - threshold)
            let weight = min(feather, distance - threshold + 1)
            let delta = (target - y) * weight / feather
            guard delta != 0 else { return color }

            // Shift luma while retaining chroma. Compress chroma only where
            // the shift would put a channel outside the premultiplied gamut.
            let low = Int(min(color.x, color.y, color.z))
            let high = Int(max(color.x, color.y, color.z))
            let newY = y + delta
            var numerator = 1, denominator = 1
            if high + delta > white {
                numerator = white - newY
                denominator = high - y
            } else if low + delta < 0 {
                numerator = newY
                denominator = y - low
            }
            func channel(_ value: UInt8) -> UInt8 {
                UInt8(clamping: newY + (Int(value) - y) * numerator / denominator)
            }
            return SIMD3(channel(color.x), channel(color.y), channel(color.z))
        }
    }

    static func makeComposite(
        _ frames: [(time: Double, image: CGImage)],
        settings: CompositeSettings,
        subjectBackground: FramePixels? = nil
    ) -> CGImage? {
        guard let first = frames.first else { return nil }
        if settings.solidSubject != nil && frames.count == 1 && settings.subjectCurve == .linear { return first.image }
        guard var accumulator = Accumulator(first: first.image, settings: settings, subjectBackground: subjectBackground) else { return nil }
        for frame in frames.dropFirst() {
            if !accumulator.append(frame.image), settings.solidSubject != nil { return nil }
        }
        return accumulator.makeImage()
    }

    struct Accumulator {
        private let background: FramePixels
        private let settings: CompositeSettings
        private let exposure: SubjectExposure?
        private var solidOverlay: SolidSubjectOverlay?
        private var output: [UInt8]

        init?(first: CGImage, settings: CompositeSettings, subjectBackground: FramePixels?) {
            guard let background = rgbaBuffer(from: first) else { return nil }
            self.background = background
            self.settings = settings
            output = background.data
            guard settings.subjectCurve != .linear || settings.solidSubject != nil else {
                exposure = nil
                return
            }
            guard let reference = subjectBackground, reference.width == background.width,
                  reference.height == background.height, reference.data.count == output.count else { return nil }
            let adjustment = settings.subjectCurve == .linear ? nil : SubjectExposure(
                reference: reference.data, table: settings.subjectCurve.lookupTable(),
                threshold: max(8, settings.differenceThreshold)
            )
            exposure = adjustment
            if let options = settings.solidSubject {
                solidOverlay = SolidSubjectOverlay(reference: reference, options: options, threshold: settings.differenceThreshold)
                guard mergeSolid(background) else { return nil }
                return
            }
            guard let adjustment else { return }
            for offset in stride(from: 0, to: output.count, by: 4) {
                let color = SIMD3(output[offset], output[offset + 1], output[offset + 2])
                let adjusted = adjustment.apply(to: color, alpha: output[offset + 3], at: offset)
                output[offset] = adjusted.x
                output[offset + 1] = adjusted.y
                output[offset + 2] = adjusted.z
            }
        }

        private mutating func mergeSolid(_ frame: FramePixels) -> Bool {
            let adjustment = exposure
            return solidOverlay?.merge(frame, base: background, into: &output, opacity: settings.alphaPercent) { color, alpha, offset in
                adjustment?.apply(to: color, alpha: alpha, at: offset) ?? color
            } ?? false
        }

        mutating func append(_ image: CGImage) -> Bool {
            guard image.width == background.width, image.height == background.height,
                  let current = rgbaBuffer(from: image) else { return false }
            if solidOverlay != nil { return mergeSolid(current) }
            for offset in stride(from: 0, to: output.count, by: 4) {
                let original = SIMD3(current.data[offset], current.data[offset + 1], current.data[offset + 2])
                // Keep the first frame as a stable reference, so filtering does not
                // depend on the accumulated blend or the selected alpha strength.
                // Zero skips the filter and preserves the original full-frame blend.
                if settings.differenceThreshold > 0 {
                    if difference(original, from: background.data, at: offset) < settings.differenceThreshold {
                        continue
                    }
                }

                // Weighted RGB brightness in 0...255. Apply it to the incoming
                // pixel; the first frame remains the base image in every mode.
                if (settings.mode == .lighten && settings.brightnessThreshold > 0)
                    || (settings.mode == .darken && settings.brightnessThreshold < 255) {
                    let brightness = luminance(original)
                    if settings.mode == .lighten && brightness < settings.brightnessThreshold {
                        continue
                    }
                    if settings.mode == .darken && brightness > settings.brightnessThreshold {
                        continue
                    }
                }

                let color = exposure?.apply(to: original, alpha: current.data[offset + 3], at: offset) ?? original
                switch settings.mode {
                case .lighten:
                    output[offset] = max(output[offset], color.x)
                    output[offset + 1] = max(output[offset + 1], color.y)
                    output[offset + 2] = max(output[offset + 2], color.z)
                case .darken:
                    output[offset] = min(output[offset], color.x)
                    output[offset + 1] = min(output[offset + 1], color.y)
                    output[offset + 2] = min(output[offset + 2], color.z)
                case .alpha:
                    for channel in 0..<3 {
                        output[offset + channel] = UInt8(
                            (Int(color[channel]) * settings.alphaPercent
                                + Int(output[offset + channel]) * (100 - settings.alphaPercent)) / 100
                        )
                    }
                }

                output[offset + 3] = 255
            }
            return true
        }

        func makeImage() -> CGImage? {
            guard let provider = CGDataProvider(data: Data(output) as CFData) else { return nil }
            return CGImage(
                width: background.width, height: background.height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: background.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
            )
        }
    }

    static func rgbaBuffer(from image: CGImage) -> FramePixels? {
        let width = image.width
        let height = image.height
        let bytesPerRow = width * 4
        var data = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue

        let ok = data.withUnsafeMutableBytes { pointer -> Bool in
            guard let context = CGContext(
                data: pointer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                return false
            }

            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }

        return ok ? (data, width, height) : nil
    }
}
