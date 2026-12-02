import Accelerate
import CoreGraphics

struct SolidSubjectOptions: Equatable {
    static let fullFrame = CGRect(x: 0, y: 0, width: 1, height: 1)
    var region = fullFrame
    // Radius at a 1400-pixel long edge. Export uses the same footprint in scene coordinates.
    var repairRadius = 5
}

/// Selects a source frame for each supported foreground region. The confidence
/// map controls ownership independently of opacity, so later background samples
/// cannot gradually dissolve an earlier pose.
struct SolidSubjectOverlay {
    private let x: Int, y: Int, width: Int, height: Int
    private let scale: Double
    private let repairRadius: Int
    private let threshold: Int
    private var reference: [UInt8] = []
    private let plate: MotionCompositor.FramePixels
    private var strongest: [UInt16]

    init?(reference plate: MotionCompositor.FramePixels, options: SolidSubjectOptions, threshold: Int) {
        let box = options.region.standardized.intersection(SolidSubjectOptions.fullFrame)
        guard !box.isNull, !box.isEmpty, plate.width > 0, plate.height > 0 else { return nil }
        self.plate = plate
        x = min(plate.width - 1, Int(floor(box.minX * Double(plate.width))))
        y = min(plate.height - 1, Int(floor(box.minY * Double(plate.height))))
        width = min(plate.width, Int(ceil(box.maxX * Double(plate.width)))) - x
        height = min(plate.height, Int(ceil(box.maxY * Double(plate.height)))) - y
        scale = Double(max(plate.width, plate.height)) / 1400
        self.repairRadius = min(max(options.repairRadius, 0), 12)
        self.threshold = threshold
        strongest = [UInt16](repeating: 0, count: width * height)
        guard let rgb = smoothedRGB(plate) else { return nil }
        reference = rgb
    }

    private func kernel(_ radius: Int) -> Int {
        let scaled = Int((Double(radius) * scale).rounded())
        return 2 * min(scaled, (min(width, height) - 1) / 2) + 1
    }

    private func smoothedRGB(_ pixels: MotionCompositor.FramePixels) -> [UInt8]? {
        let side = UInt32(kernel(1))
        var result = [UInt8](repeating: 0, count: width * height * 4)
        let error = pixels.data.withUnsafeBytes { source in
            result.withUnsafeMutableBytes { dest in
                var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source.baseAddress!.advanced(by: (y * pixels.width + x) * 4)),
                                        height: UInt(height), width: UInt(width), rowBytes: pixels.width * 4)
                var dst = vImage_Buffer(data: dest.baseAddress!, height: UInt(height), width: UInt(width), rowBytes: width * 4)
                if side == 1 { return vImageCopyBuffer(&src, &dst, 4, vImage_Flags(kvImageNoFlags)) }
                return vImageBoxConvolve_ARGB8888(&src, &dst, nil, 0, 0, side, side, nil, vImage_Flags(kvImageEdgeExtend))
            }
        }
        return error == kvImageNoError ? result : nil
    }

    private enum Filter { case mean, maximum, minimum }

    private func filter(_ pixels: [UInt8], _ operation: Filter, radius: Int) -> [UInt8]? {
        let side = UInt(kernel(radius))
        guard side > 1 else { return pixels }
        var result = [UInt8](repeating: 0, count: pixels.count)
        let error = pixels.withUnsafeBytes { source in
            result.withUnsafeMutableBytes { dest in
                var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source.baseAddress!),
                                        height: UInt(height), width: UInt(width), rowBytes: width)
                var dst = vImage_Buffer(data: dest.baseAddress!, height: UInt(height), width: UInt(width), rowBytes: width)
                let flags = vImage_Flags(kvImageEdgeExtend)
                switch operation {
                case .mean: return vImageBoxConvolve_Planar8(&src, &dst, nil, 0, 0, UInt32(side), UInt32(side), 0, flags)
                case .maximum: return vImageMax_Planar8(&src, &dst, nil, 0, 0, side, side, flags)
                case .minimum: return vImageMin_Planar8(&src, &dst, nil, 0, 0, side, side, flags)
                }
            }
        }
        return error == kvImageNoError ? result : nil
    }

    private func distance(_ frame: [UInt8], _ background: [UInt8], at p: Int) -> Int {
        max(abs(Int(frame[p]) - Int(background[p])),
            abs(Int(frame[p + 1]) - Int(background[p + 1])),
            abs(Int(frame[p + 2]) - Int(background[p + 2])))
    }

    private func coverage(_ local: [UInt8]) -> [UInt8]? {
        guard repairRadius > 0 else { return local }
        // Grayscale closing fills gaps in the evidence inside a moving silhouette.
        // A lower-confidence rim recovers nearby blurred propeller and arm edges.
        guard let peak = filter(local, .maximum, radius: repairRadius),
              var closed = filter(peak, .minimum, radius: repairRadius),
              let rim = filter(closed, .maximum, radius: (repairRadius + 1) / 2) else { return nil }
        for i in closed.indices { closed[i] = max(closed[i], UInt8(clamping: Int(rim[i]) - 6)) }
        return closed
    }

    mutating func merge(
        _ frame: MotionCompositor.FramePixels, base: MotionCompositor.FramePixels, into output: inout [UInt8],
        opacity: Int, grade: (SIMD3<UInt8>, UInt8, Int) -> SIMD3<UInt8>
    ) -> Bool {
        guard opacity > 0 else { return true }
        guard let rgb = smoothedRGB(frame) else { return false }
        var detail = [UInt8](repeating: 0, count: width * height)
        for i in detail.indices { detail[i] = UInt8(distance(rgb, reference, at: i * 4)) }
        guard let local = filter(detail, .mean, radius: 2), let score = coverage(local) else { return false }
        // A thin arm can have strong pixel contrast but too little area to pass
        // the body threshold. Admit weak detail only near a supported silhouette.
        let reach = repairRadius == 0 ? 0 : min(24, repairRadius * 4 + 4)
        guard let nearby = filter(score, .maximum, radius: reach) else { return false }
        let low = max(6, threshold / 3)
        let feather = min(6, 256 - threshold)
        let denominator = 100 * feather
        for row in 0..<height {
            let start = (y + row) * frame.width + x
            for column in 0..<width {
                let i = row * width + column
                let s = Int(score[i])
                guard Int(nearby[i]) >= threshold else { continue }
                let p = 4 * (start + column)
                let pixel = distance(frame.data, plate.data, at: p)
                let fine = max(Int(detail[i]), (pixel + Int(detail[i])) / 2)
                let thin = min(Int(nearby[i]) - threshold + 1, fine - low + 1, Int(local[i]) - low / 2 + 1)
                let edge = min(feather, max(s - threshold + 1, thin))
                guard edge > 0 else { continue }
                // A repaired silhouette can reach into a neighbouring pose. Prefer
                // direct local detail (e.g. its motor) over the other pose's filled rim.
                let support = s + 5 * Int(detail[i]) + 2 * pixel
                let rank = UInt16(support * edge)
                guard rank > strongest[i] else { continue }
                strongest[i] = rank
                let color = grade(SIMD3(frame.data[p], frame.data[p + 1], frame.data[p + 2]), frame.data[p + 3], p)
                let weight = opacity * edge
                for c in 0..<3 {
                    output[p + c] = UInt8((Int(color[c]) * weight + Int(base.data[p + c]) * (denominator - weight) + denominator / 2) / denominator)
                }
                output[p + 3] = UInt8((Int(frame.data[p + 3]) * weight + Int(base.data[p + 3]) * (denominator - weight) + denominator / 2) / denominator)
            }
        }
        return true
    }
}
