import Foundation
import CoreGraphics

@main
enum MotionCompositorTests {
    private static var checks = 0

    static func main() {
        // Known results from the original three full-frame blend modes.
        let originalFrames = [[20, 100, 200], [80, 50, 240], [60, 120, 30]]
        expect(originalFrames, .init(mode: .lighten), [80, 120, 240], "original lighten")
        expect(originalFrames, .init(mode: .darken), [20, 50, 30], "original darken")
        expect(originalFrames, .init(mode: .alpha), [52, 96, 133], "original 45% alpha")

        // Below-threshold changes are skipped; equality is included.
        expect([[100, 100, 100], [109, 105, 102]], .init(mode: .lighten, differenceThreshold: 10), [100, 100, 100], "small changes filtered")
        expect([[100, 100, 100], [110, 100, 100]], .init(mode: .lighten, differenceThreshold: 10), [110, 100, 100], "difference boundary included")
        expect([[100, 100, 100], [95, 95, 95]], .init(mode: .darken, differenceThreshold: 10), [100, 100, 100], "darken difference filter")
        expect([[100, 100, 100], [105, 105, 105]], .init(mode: .alpha, differenceThreshold: 10), [100, 100, 100], "alpha difference filter")
        expect([[0, 0, 0], [254, 0, 0]], .init(mode: .lighten, differenceThreshold: 255), [0, 0, 0], "maximum threshold rejects 254")
        expect([[0, 0, 0], [0, 255, 0]], .init(mode: .lighten, differenceThreshold: 255), [0, 255, 0], "maximum threshold includes 255")

        // Filtering uses the first frame, never the changing accumulated result.
        expect([[0, 0, 0], [100, 100, 100], [110, 110, 110]], .init(mode: .lighten, differenceThreshold: 50), [110, 110, 110], "stable reference across frames")
        expect([[0, 0, 0], [100, 100, 100], [100, 100, 100]], .init(mode: .alpha, differenceThreshold: 80, alphaPercent: 50), [75, 75, 75], "stable reference with alpha")

        expect([[10, 10, 10], [99, 99, 99]], .init(mode: .lighten, brightnessThreshold: 100), [10, 10, 10], "lighten below brightness")
        expect([[10, 10, 10], [100, 100, 100]], .init(mode: .lighten, brightnessThreshold: 100), [100, 100, 100], "lighten brightness equality")
        expect([[240, 240, 240], [101, 101, 101]], .init(mode: .darken, brightnessThreshold: 100), [240, 240, 240], "darken above brightness")
        expect([[240, 240, 240], [100, 100, 100]], .init(mode: .darken, brightnessThreshold: 100), [100, 100, 100], "darken brightness equality")
        expect([[0, 0, 0], [255, 0, 0]], .init(mode: .lighten, brightnessThreshold: 77), [0, 0, 0], "brightness uses weighted color")
        expect([[0, 0, 0], [0, 255, 0]], .init(mode: .lighten, brightnessThreshold: 77), [0, 255, 0], "weighted green passes")
        expect([[0, 0, 0], [254, 254, 254], [255, 255, 255]], .init(mode: .lighten, brightnessThreshold: 255), [255, 255, 255], "lighten maximum brightness")
        expect([[255, 255, 255], [1, 1, 1], [0, 0, 0]], .init(mode: .darken, brightnessThreshold: 0), [0, 0, 0], "darken minimum brightness")

        expect(originalFrames, .init(mode: .alpha, alphaPercent: 0), [20, 100, 200], "zero strength retains base")
        expect(originalFrames, .init(mode: .alpha, alphaPercent: 100), [60, 120, 30], "full strength uses latest frame")
        expect([[10, 20, 30], [110, 120, 130]], .init(mode: .alpha, alphaPercent: 50), [60, 70, 80], "half strength")
        expect([[0, 0, 0], [100, 100, 100]], .init(mode: .alpha, brightnessThreshold: 255), [45, 45, 45], "brightness inactive for alpha")
        expect(originalFrames, .init(mode: .lighten, alphaPercent: 0), [80, 120, 240], "strength inactive for lighten")
        expect(originalFrames, .init(mode: .darken, alphaPercent: 100), [20, 50, 30], "strength inactive for darken")

        expect([[100, 100, 100], [120, 120, 120]], .init(mode: .lighten, differenceThreshold: 30, brightnessThreshold: 110), [100, 100, 100], "both filters: difference rejects")
        expect([[100, 100, 100], [140, 140, 140]], .init(mode: .lighten, differenceThreshold: 30, brightnessThreshold: 150), [100, 100, 100], "both filters: brightness rejects")
        expect([[100, 100, 100], [150, 150, 150]], .init(mode: .lighten, differenceThreshold: 30, brightnessThreshold: 150), [150, 150, 150], "both filters pass")

        // Multiple pixels ensure filtering stays local and cannot skip whole frames.
        expect([[100, 100, 100, 100, 100, 100], [105, 105, 105, 150, 150, 150]], .init(mode: .lighten, differenceThreshold: 10), [100, 100, 100, 150, 150, 150], "independent pixel decisions")
        for mode in CompositeBlendMode.allCases {
            expect([[15, 25, 35]], .init(mode: mode, differenceThreshold: 255, brightnessThreshold: 127), [15, 25, 35], "single frame remains intact: \(mode)")
            check(MotionCompositor.makeComposite([], settings: .init(mode: mode)) == nil, "empty frames: \(mode)")
        }
        let mismatch = [(time: 0.0, image: makeImage([10, 20, 30])), (time: 1.0, image: makeImage([200, 200, 200, 200, 200, 200]))]
        check(readRGB(MotionCompositor.makeComposite(mismatch, settings: .init(mode: .lighten))!) == [10, 20, 30], "mismatched dimensions skipped")
        let low = CompositeSettings(mode: .lighten, differenceThreshold: -1, brightnessThreshold: -1, alphaPercent: -1)
        let high = CompositeSettings(mode: .darken, differenceThreshold: 999, brightnessThreshold: 999, alphaPercent: 999)
        check(low.differenceThreshold == 0 && low.brightnessThreshold == 0 && low.alphaPercent == 0, "clamp negative input")
        check(high.differenceThreshold == 255 && high.brightnessThreshold == 255 && high.alphaPercent == 100, "clamp high input")
        testSubjectExposure()
        testSolidSubjects()
        print("PASS: \(checks) compositor checks")
    }

    private static func testSolidSubjects() {
        let width = 1400, height = 64
        let gray = SIMD3<UInt8>(repeating: 96), body = SIMD3<UInt8>(27, 53, 143)
        func image(at position: Int?, outside: Bool = false) -> CGImage {
            var bytes = [UInt8](repeating: 255, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    var color = gray
                    if let position, abs(x - position) <= 12, (14...34).contains(y) {
                        color = abs(x - position) < 4 && (21...27).contains(y) ? SIMD3<UInt8>(95, 96, 96) : body
                    }
                    if position == 120, y == 24, (133...153).contains(x) || (220...245).contains(x) {
                        color = SIMD3(32, 24, 16)
                    }
                    if outside && (80...96).contains(x) && y >= 48 { color = .zero }
                    let i = (y * width + x) * 4
                    bytes[i] = color.x
                    bytes[i + 1] = color.y
                    bytes[i + 2] = color.z
                }
            }
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                           space: CGColorSpaceCreateDeviceRGB(),
                           bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
                           provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        }
        let frames = [30, 75, 120].enumerated().map { (time: Double($0.offset), image: image(at: $0.element, outside: $0.offset == 2)) }
        let plate = MotionCompositor.rgbaBuffer(from: image(at: nil))!
        let options = SolidSubjectOptions(region: CGRect(x: 0, y: 0.125, width: 1, height: 0.5), repairRadius: 6)
        func result(_ opacity: Int, curve: SubjectExposureCurve = .linear, region: SolidSubjectOptions? = nil) -> [UInt8] {
            let settings = CompositeSettings(mode: .alpha, differenceThreshold: 20, alphaPercent: opacity,
                                             subjectCurve: curve, solidSubject: region ?? options)
            return MotionCompositor.rgbaBuffer(from: MotionCompositor.makeComposite(frames, settings: settings, subjectBackground: plate)!)!.data
        }
        let rgb = result(100)
        func color(_ buffer: [UInt8], _ x: Int, _ y: Int) -> SIMD3<UInt8> {
            let i = (y * width + x) * 4
            return SIMD3(buffer[i], buffer[i + 1], buffer[i + 2])
        }
        for x in [30, 75, 120] {
            check(color(rgb, x - 7, 21) == body, "opaque source RGB persists at each pose")
            check(color(rgb, x, 24) == SIMD3(95, 96, 96), "closing restores low-contrast detail from its own frame")
        }
        check(color(rgb, 88, 53) == gray, "motion below the normalized ROI is excluded")
        check(color(rgb, 150, 24) == SIMD3(32, 24, 16), "thin arm within reach of the body retains its original RGB")
        check(color(rgb, 235, 24) == gray, "isolated weak line away from the body is excluded")
        check(color(result(100, region: .init()), 88, 53) == .zero, "full-image region includes the same motion")
        let base = MotionCompositor.rgbaBuffer(from: frames[0].image)!.data
        check(result(0) == base, "zero opacity retains the first selected frame")
        check(color(result(50), 68, 21) == SIMD3(62, 75, 120), "half opacity blends once against the base")
        let graded = result(100, curve: .standardS)
        check(color(graded, 23, 21) == color(graded, 68, 21) && color(graded, 23, 21) != body, "first and later subjects receive the same exposure curve")
        check(color(graded, 400, 20) == gray && color(graded, 88, 53) == gray, "curve leaves stationary and outside pixels intact")
        let solid = CompositeSettings(mode: .alpha, solidSubject: options)
        check(MotionCompositor.makeComposite(frames, settings: solid) == nil, "multiple solid poses require a reference")
        check(MotionCompositor.makeComposite([frames[0]], settings: solid) === frames[0].image, "one neutral pose returns its decoded image")
    }

    private static func testSubjectExposure() {
        check(SubjectExposureCurve.linear.lookupTable() == (0...255).map(UInt8.init), "identity curve is exact")
        var curve = SubjectExposureCurve.standardS
        let table = curve.lookupTable()
        check([0, 64, 128, 192, 255].map { table[$0] } == [0, 44, 128, 212, 255], "S curve passes through controls")
        curve[.midtones] = 255
        curve[.shadows] = -20
        curve[.highlights] = 0
        let bounded = curve.lookupTable()
        check(curve[.shadows] == 0 && curve[.highlights] == 212, "control points stay ordered and bounded")
        check(zip(bounded, bounded.dropFirst()).allSatisfy { $0 <= $1 }, "flat and steep spans stay monotone")

        let background = [96, 96, 96, 96, 96, 96, 96, 96, 96, 96, 96, 96, 96, 96, 96, 64, 64, 64]
        for mode in CompositeBlendMode.allCases {
            let subject = mode == .darken ? 64 : 192
            let frames = (0..<5).map { position in
                var image = background
                for channel in 0..<3 { image[position * 3 + channel] = subject }
                return (time: Double(position), image: makeImage(image))
            }
            let reference = MotionCompositor.estimateBackground(from: frames)!.pixels
            let plate = MotionCompositor.rgbaBuffer(from: makeImage(background))!
            check(reference.data == plate.data, "five-frame median recovers the empty background")
            let three = MotionCompositor.estimateBackground(from: Array(frames.prefix(3)))!.pixels
            check(three.data == plate.data, "three-frame median recovers the empty background")
            let settings = CompositeSettings(mode: mode, alphaPercent: 100, subjectCurve: .standardS)
            let result = MotionCompositor.makeComposite(frames, settings: settings, subjectBackground: reference)!
            var expected = background
            for position in 0..<5 where mode != .alpha || position == 4 {
                for channel in 0..<3 { expected[position * 3 + channel] = mode == .darken ? 44 : 212 }
            }
            check(readRGB(result) == expected, "moving poses, vacated pixels and static midtones in \(mode)")
            let first = MotionCompositor.makeComposite([frames[0]], settings: settings, subjectBackground: plate)!
            var firstExpected = background
            for channel in 0..<3 { firstExpected[channel] = mode == .darken ? 44 : 212 }
            check(readRGB(first) == firstExpected, "subject in first or only selected frame is also adjusted")
        }

        let base = makeImage([96, 96, 96])
        let reference = MotionCompositor.rgbaBuffer(from: base)!
        let pair = [(time: 0.0, image: base), (time: 1.0, image: makeImage([192, 192, 192]))]
        let gated = CompositeSettings(mode: .lighten, brightnessThreshold: 200, subjectCurve: .standardS)
        let filtered = MotionCompositor.makeComposite(pair, settings: gated, subjectBackground: reference)!
        check(readRGB(filtered) == [96, 96, 96], "brightness filtering uses the raw frame before the curve")
        let noise = [(time: 0.0, image: makeImage([101, 100, 98]))]
        let active = CompositeSettings(mode: .alpha, subjectCurve: .standardS)
        let stable = MotionCompositor.makeComposite(noise, settings: active, subjectBackground: reference)!
        check(readRGB(stable) == [101, 100, 98], "small background noise stays ungraded")
        check(MotionCompositor.makeComposite(pair, settings: active) == nil, "missing reference cannot grade the entire image")
    }

    private static func expect(_ frames: [[Int]], _ settings: CompositeSettings, _ expected: [Int], _ label: String) {
        let inputs = frames.enumerated().map { (time: Double($0.offset), image: makeImage($0.element)) }
        guard let image = MotionCompositor.makeComposite(inputs, settings: settings) else {
            fatalError("FAIL: \(label): no image")
        }
        let actual = readRGB(image)
        check(actual == expected, "\(label): expected \(expected), got \(actual)")
    }

    private static func check(_ condition: Bool, _ label: String) {
        guard condition else { fatalError("FAIL: \(label)") }
        checks += 1
    }

    private static func makeImage(_ rgb: [Int]) -> CGImage {
        precondition(!rgb.isEmpty && rgb.count % 3 == 0)
        var bytes: [UInt8] = []
        for index in stride(from: 0, to: rgb.count, by: 3) {
            bytes += [UInt8(rgb[index]), UInt8(rgb[index + 1]), UInt8(rgb[index + 2]), 255]
        }
        return CGImage(
            width: rgb.count / 3, height: 1, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: bytes.count, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil,
            shouldInterpolate: false, intent: .defaultIntent
        )!
    }

    private static func readRGB(_ image: CGImage) -> [Int] {
        let data = image.dataProvider!.data! as Data
        var rgb: [Int] = []
        for pixel in 0..<(image.width * image.height) {
            rgb += (0..<3).map { Int(data[pixel * 4 + $0]) }
        }
        return rgb
    }
}
