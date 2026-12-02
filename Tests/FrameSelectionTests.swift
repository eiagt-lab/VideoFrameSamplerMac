import Foundation
import CoreGraphics
import ImageIO
import AVFoundation

@main
@MainActor
enum FrameSelectionTests {
    private static var checks = 0

    static func main() async throws {
        let movie = URL(fileURLWithPath: CommandLine.arguments[1])
        let directory = URL(fileURLWithPath: CommandLine.arguments[2])
        let model = SamplerViewModel()
        model.loadVideo(movie)
        try await waitUntil("load movie") { model.duration > 0 }
        model.endTime = 2
        try await render(model)

        let frames = model.previews
        check(frames.map(\.time) == [0, 1, 2], "decoded three chronological frames")
        check(model.selectedPreviewCount == 3 && frames.allSatisfy(\.isIncludedInComposite), "initially all selected")
        for (channel, frame) in frames.enumerated() {
            let pixel = pixels(frame.image)
            check(pixel[channel] > 200 && pixel[(channel + 1) % 3] < 60, "distinct red, green and blue fixture frames")
        }
        expectComposite(model, frames: frames)

        model.setIncludedInComposite(false, for: frames[1].id)
        check(model.selectedPreviewCount == 2 && model.compositeImage == nil, "selection invalidates old preview")
        try await render(model)
        check(model.previews.map(\.id) == frames.map(\.id), "regeneration retains thumbnails")
        check(!model.previews[1].isIncludedInComposite, "regeneration retains selection")
        expectComposite(model, frames: [frames[0], frames[2]])
        let cachedExport = directory.appendingPathComponent("previewed.png")
        try await render(model, savingTo: cachedExport)
        expectComposite(model, frames: [frames[0], frames[2]], png: cachedExport)

        model.setIncludedInComposite(false, for: frames[0].id)
        let directExport = directory.appendingPathComponent("direct.png")
        try await render(model, savingTo: directExport)
        expectComposite(model, frames: [frames[2]], png: directExport)

        model.setIncludedInComposite(false, for: frames[2].id)
        let emptyExport = directory.appendingPathComponent("empty.png")
        try await render(model)
        try await render(model, savingTo: emptyExport)
        check(model.compositeImage == nil && model.selectedPreviewCount == 0, "empty selection clears composite")
        check(!FileManager.default.fileExists(atPath: emptyExport.path), "empty selection writes no file")
        check(model.previews.count == 3, "all thumbnails still available for selection")

        model.setIncludedInComposite(true, for: frames[2].id)
        model.setIncludedInComposite(true, for: frames[1].id)
        model.blendMode = .alpha
        model.solidSubjects = false
        model.alphaPercent = 25
        try await render(model)
        expectComposite(model, frames: [frames[1], frames[2]])
        model.alphaPercent = 75
        check(model.compositeImage == nil, "new blend settings invalidate preview")
        try await render(model, savingTo: directExport)
        expectComposite(model, frames: [frames[1], frames[2]], png: directExport)

        model.intervalText = "1"
        check(model.selectedPreviewCount == 2, "equivalent interval preserves choices")
        model.intervalText = "2"
        check(model.previews.isEmpty && model.compositeImage == nil, "new sampling interval hides obsolete results")
        try await render(model)
        check(model.previews.map(\.time) == [0, 2] && model.selectedPreviewCount == 2, "new samples default to all selected")
        model.setIncludedInComposite(false, for: model.previews[0].id)
        model.startTime = 2
        try await render(model)
        check(model.previews.map(\.time) == [2] && model.selectedPreviewCount == 1, "new segment defaults to all selected")

        model.setIncludedInComposite(false, for: model.previews[0].id)
        model.loadVideo(movie)
        check(model.previews.isEmpty && model.compositeImage == nil, "reimport clears previous batch")
        try await waitUntil("reload movie") { model.duration > 0 }
        model.endTime = 2
        try await render(model)
        check(model.selectedPreviewCount == 2, "reimported video starts fully selected")
        try await testSubjectExposure(movie: URL(fileURLWithPath: CommandLine.arguments[3]), directory: directory)
        try await testSolidClip(movie: URL(fileURLWithPath: CommandLine.arguments[3]), directory: directory)
        try await testFullResolution(movie: URL(fileURLWithPath: CommandLine.arguments[4]), directory: directory)
        print("PASS: \(checks) selection, exposure and image export checks")
    }

    private static func testSolidClip(movie: URL, directory: URL) async throws {
        let model = SamplerViewModel()
        let preset = directory.appendingPathComponent("motion.vfsclip")
        let json: [String: Any] = ["video": movie.path, "start": 0, "end": 4, "interval": 1,
                                   "threshold": 18, "repairRadius": 4, "left": 0, "right": 1, "top": 0.25, "bottom": 0.75]
        try JSONSerialization.data(withJSONObject: json).write(to: preset)
        model.openFile(preset)
        try await waitUntil("preset automatically renders") { model.selectedPreviewCount == 5 && !model.isGenerating }
        check(model.usesSolidSubjects && model.solidOpacity == 100, "calibrated segment opens in opaque mode")
        check(model.solidThreshold == 18 && model.solidOptions.repairRadius == 4 && model.solidOptions.region.minY == 0.25,
              "preset restores the mask threshold, repair radius and flight region")
        let frames = model.previews
        let offset = (16 * frames[0].image.width + 40) * 4
        let original = pixels(frames[2].image)
        check(pixels(model.compositeImage)[offset] == original[offset], "early opaque square matches its decoded source")
        model.setIncludedInComposite(false, for: frames[2].id)
        let file = directory.appendingPathComponent("solid-selected.tiff")
        try await render(model, savingTo: file)
        let disk = CGImageSourceCreateWithURL(file as CFURL, nil)!
        let bytes = pixels(CGImageSourceCreateImageAtIndex(disk, 0, nil))
        check(bytes == pixels(model.compositeImage) && bytes[offset] == pixels(frames[0].image)[offset],
              "direct export follows checkbox changes without introducing a pose from reference samples")
        model.solidOptions.region = SolidSubjectOptions.fullFrame
        check(model.compositeImage == nil && model.selectedPreviewCount == 4, "editing the region keeps selection and invalidates old results")
        var manual = json
        manual["backgroundTime"] = 0
        try JSONSerialization.data(withJSONObject: manual).write(to: preset)
        model.openFile(preset)
        try await waitUntil("manual preset renders") { model.subjectBackgroundTime == 0 && model.compositeImage != nil && !model.isGenerating }
        check(pixels(model.compositeImage)[offset] == original[offset], "preset clean frame is used at its saved time")
        model.loadVideo(movie)
        check(model.solidOptions.region == SolidSubjectOptions.fullFrame && model.subjectBackgroundTime == nil,
              "opening a different video clears scene-specific geometry and reference")
    }

    private static func testSubjectExposure(movie: URL, directory: URL) async throws {
        // Frame zero is a clean plate. A light square moves over gray in frames 1–4.
        // The colored strip on the right is stationary in every frame.
        let model = SamplerViewModel()
        model.loadVideo(movie)
        try await waitUntil("load motion fixture") { model.duration > 0 }
        model.endTime = 4
        try await render(model)
        let thumbnails = model.previews
        check(thumbnails.count == 5, "five frames in motion fixture")
        let neutral = pixels(model.compositeImage)
        let width = thumbnails[0].image.width
        let subject = (16 * width + 40) * 4
        let stationary = (16 * width + 88) * 4

        model.subjectCurve = .standardS
        check(model.compositeImage == nil, "editing curve invalidates cached preview")
        try await render(model)
        let adjusted = pixels(model.compositeImage)
        check(Int(adjusted[subject]) > Int(neutral[subject]) + 10, "curve brightens the moving square")
        for row in 0..<thumbnails[0].image.height {
            let strip = (row * width + 84) * 4..<(row + 1) * width * 4
            check(neutral[strip] == adjusted[strip], "entire stationary strip is pixel-identical")
        }
        let png = directory.appendingPathComponent("subject-exposure.png")
        model.subjectCurve[.highlights] = 238
        try await render(model, savingTo: png)
        let exported = pixels(model.compositeImage)
        let file = CGImageSourceCreateWithURL(png as CFURL, nil)!
        check(exported == pixels(CGImageSourceCreateImageAtIndex(file, 0, nil)), "direct PNG export matches current curve preview")
        check(exported[subject] > adjusted[subject], "direct export honors latest control point")
        model.setIncludedInComposite(false, for: thumbnails[2].id)
        try await render(model)
        check(pixels(model.compositeImage)[subject] == pixels(thumbnails[0].image)[subject], "reference samples do not add an excluded pose")

        model.seek(to: 0)
        model.useCurrentFrameAsBackground()
        try await waitUntil("read empty reference") { !model.isGenerating }
        check(model.subjectBackgroundTime == 0 && model.compositeImage == nil, "manual reference invalidates the composite")
        model.startTime = 2
        model.endTime = 2
        try await render(model)
        let single = pixels(model.previews[0].image)
        let gradedSingle = pixels(model.compositeImage)
        check(gradedSingle[subject] > single[subject] && gradedSingle[stationary] == single[stationary], "manual plate grades a single pose")

        model.useAutomaticBackground()
        let previousPNG = try Data(contentsOf: png)
        try await render(model, savingTo: png)
        let retainedPNG = try Data(contentsOf: png)
        check(model.compositeImage == nil && previousPNG == retainedPNG, "undefined single-frame motion preserves existing export")

        model.startTime = 1
        model.endTime = 4
        model.intervalText = "3"
        try await render(model)
        let sparse = pixels(model.compositeImage)
        let firstPose = (16 * width + 24) * 4
        check(model.previews.count == 2 && sparse[firstPose] > pixels(model.previews[0].image)[firstPose], "sparse extraction uses extra background samples")
        model.resetCompositeSettings()
        try await render(model)
        check(model.subjectCurve == .linear, "restore defaults resets curve")
        expectComposite(model, frames: model.previews)
    }

    private static func render(_ model: SamplerViewModel, savingTo url: URL? = nil) async throws {
        model.generatePreviews(savingCompositeTo: url)
        try await waitUntil("finish preview or export") { !model.isGenerating }
    }

    private static func testFullResolution(movie: URL, directory: URL) async throws {
        // The 4K fixture has a 90-degree display transform, single-pixel stripes,
        // an empty first frame and a patch in a different position at each later time.
        let originalMovie = try Data(contentsOf: movie)
        let asset = AVURLAsset(url: movie)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let native = try (0..<4).map { second in
            let time = CMTime(value: Int64(second), timescale: 1)
            return (time: Double(second), image: try generator.copyCGImage(at: time, actualTime: nil))
        }
        check(native[0].image.width == 2160 && native[0].image.height == 3840, "fixture displays in portrait 4K")
        let model = SamplerViewModel()
        model.loadVideo(movie)
        try await waitUntil("load 4K movie") { model.duration > 0 }
        model.endTime = 3
        try await render(model)
        check(model.previews.count == 4 && model.previews[0].image.height == 1400, "4K preview is capped at 1400")
        model.setIncludedInComposite(false, for: model.previews[2].id)
        let selected = [native[0], native[1], native[3]]
        try await render(model)

        func verifyFile(_ url: URL, background: MotionCompositor.FramePixels? = nil) throws {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { fatalError("Missing export: \(model.status)") }
            check(image.width == 2160 && image.height == 3840, "export has original rotated dimensions")
            let expected = MotionCompositor.makeComposite(selected, settings: model.compositeSettings, subjectBackground: background)
            check(pixels(image) == pixels(expected), "all output pixels match fusion of original decoded frames")
            check(model.compositeImage?.height == 1400, "export leaves the display-size preview cached")
            if url.pathExtension == "png" {
                check(CGImageSourceGetType(source) as String? == "public.png", "full-resolution legacy PNG encoding")
            } else {
                check(CGImageSourceGetType(source) as String? == "public.tiff", "real TIFF file")
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as NSDictionary?
                let tiff = properties?[kCGImagePropertyTIFFDictionary] as? NSDictionary
                let compression = tiff?[kCGImagePropertyTIFFCompression] as? NSNumber
                check(compression?.intValue == 1, "TIFF compression tag is 1 (none)")
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                check(size >= image.width * image.height * 3, "uncompressed TIFF stores full-size RGB samples")
            }
        }

        let tiff = directory.appendingPathComponent("original.tiff")
        try await render(model, savingTo: tiff)
        try verifyFile(tiff)

        model.subjectCurve = .standardS
        model.blendMode = .alpha
        model.solidOpacity = 67
        let png = directory.appendingPathComponent("original.png")
        try await render(model, savingTo: png)
        try verifyFile(png, background: MotionCompositor.estimateBackground(from: native)!.pixels)

        model.seek(to: 1)
        model.useCurrentFrameAsBackground()
        try await waitUntil("capture manual reference") { !model.isGenerating }
        let manualTIFF = directory.appendingPathComponent("manual.tif")
        try await render(model, savingTo: manualTIFF)
        try verifyFile(manualTIFF, background: MotionCompositor.rgbaBuffer(from: native[1].image))

        model.resetCompositeSettings()
        for frame in model.previews { model.setIncludedInComposite(frame.time == 1, for: frame.id) }
        let still = directory.appendingPathComponent("original-frame.tiff")
        try await render(model, savingTo: still)
        let stillSource = CGImageSourceCreateWithURL(still as CFURL, nil)!
        let stillImage = CGImageSourceCreateImageAtIndex(stillSource, 0, nil)!
        check(pixels(stillImage) == pixels(native[1].image), "one neutral selection saves the original decoded image")
        let movieAfterExport = try Data(contentsOf: movie)
        check(movieAfterExport == originalMovie, "export leaves the source video byte-identical")

        let previous = Data("existing export".utf8)
        let incomplete = directory.appendingPathComponent("incomplete.tiff")
        try previous.write(to: incomplete)
        do {
            _ = try await CompositeExporter.export(asset: asset, times: [0, 999], settings: .init(mode: .lighten),
                                                   background: .automatic([]), to: incomplete)
            fatalError("Export silently skipped an unreadable selected frame")
        } catch {
            let retained = try Data(contentsOf: incomplete)
            check(retained == previous, "failed full-size extraction preserves existing file")
        }
    }

    private static func waitUntil(_ label: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(15)
        while !condition() {
            guard Date() < deadline else { fatalError("Timeout: \(label)") }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private static func expectComposite(_ model: SamplerViewModel, frames: [FramePreview], png: URL? = nil) {
        let inputs = frames.map { (time: $0.time, image: $0.image) }
        let expected = pixels(MotionCompositor.makeComposite(inputs, settings: model.compositeSettings))
        check(pixels(model.compositeImage) == expected, "preview uses frames at \(frames.map(\.time))")
        if let png {
            guard let source = CGImageSourceCreateWithURL(png as CFURL, nil),
                  CGImageSourceGetType(source) as String? == "public.png" else {
                fatalError("Missing PNG at \(png.path)")
            }
            check(pixels(CGImageSourceCreateImageAtIndex(source, 0, nil)) == expected, "export matches preview pixels")
        }
    }

    private static func pixels(_ image: CGImage?) -> [UInt8] {
        guard let image else { fatalError("Missing image") }
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }

    private static func check(_ condition: Bool, _ label: String) {
        guard condition else { fatalError("FAIL: \(label)") }
        checks += 1
    }
}
