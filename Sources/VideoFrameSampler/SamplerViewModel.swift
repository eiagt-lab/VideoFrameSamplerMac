import Combine
import AVFoundation
import AppKit
import UniformTypeIdentifiers

struct FramePreview: Identifiable {
    let id = UUID()
    let time: Double
    let image: CGImage
    var isIncludedInComposite = true
}

private struct SamplingPlan: Equatable {
    let start: Double
    let end: Double
    let interval: Double

    var times: [Double] {
        var result: [Double] = []
        var time = start
        while time <= end + 1e-6 && result.count < 2000 {
            result.append(time)
            time += interval
        }
        if let last = result.last, end > start, abs(last - end) > min(0.02, interval * 0.25) {
            result.append(end)
        }
        return result
    }
}

private struct PreviewBatch {
    let sampling: SamplingPlan
    var frames: [FramePreview]
    let settings: CompositeSettings
    var composite: CGImage?
    let automaticBackground: MotionCompositor.EstimatedBackground?
}

@MainActor
final class SamplerViewModel: ObservableObject {
    @Published var videoURL: URL?
    @Published var player: AVPlayer?
    @Published var duration: Double = 0
    @Published var currentTime: Double = 0
    @Published var startTime: Double = 0
    @Published var endTime: Double = 0
    @Published var intervalText: String = "1.0"
    @Published var blendMode: CompositeBlendMode = .lighten
    @Published var differenceThreshold: Int = 0
    @Published var lightenBrightnessThreshold: Int = 0
    @Published var darkenBrightnessThreshold: Int = 255
    @Published var alphaPercent: Int = 45
    @Published var solidSubjects = true
    @Published var solidThreshold = 22
    @Published var solidOpacity = 100
    @Published var solidOptions = SolidSubjectOptions()
    @Published var showingSolidOptions = false
    @Published var subjectCurve = SubjectExposureCurve.linear
    @Published var showingSubjectCurve = false
    @Published private var manualBackground: (time: Double, pixels: MotionCompositor.FramePixels)?
    @Published private var batch: PreviewBatch?
    @Published var status: String = "导入视频后，拖动进度条选择片段并生成预览。"
    @Published var isGenerating: Bool = false

    private(set) var asset: AVAsset?
    private var timeObserver: Any?
    nonisolated static let previewSize = CGSize(width: 1400, height: 1400)

    var subjectBackgroundTime: Double? { manualBackground?.time }
    var usesSolidSubjects: Bool { blendMode == .alpha && solidSubjects }

    private var samplingPlan: SamplingPlan? {
        guard let interval = Double(intervalText), interval.isFinite, interval > 0 else { return nil }
        return SamplingPlan(start: startTime, end: endTime, interval: interval)
    }

    private var currentBatch: PreviewBatch? {
        guard let batch, batch.sampling == samplingPlan else { return nil }
        return batch
    }

    var previews: [FramePreview] { currentBatch?.frames ?? [] }

    var selectedPreviewCount: Int { previews.lazy.filter(\.isIncludedInComposite).count }

    var canGeneratePreview: Bool {
        duration > 0 && !isGenerating && (previews.isEmpty || selectedPreviewCount > 0)
    }

    var estimatedCount: Int { duration > 0 ? samplingPlan?.times.count ?? 0 : 0 }
    var samplingTimes: [Double] { samplingPlan?.times ?? [] }

    var compositeImage: CGImage? {
        guard let batch = currentBatch, batch.settings == compositeSettings else { return nil }
        return batch.composite
    }

    var compositeSettings: CompositeSettings {
        CompositeSettings(
            mode: blendMode,
            differenceThreshold: usesSolidSubjects ? solidThreshold : differenceThreshold,
            brightnessThreshold: blendMode == .darken ? darkenBrightnessThreshold : lightenBrightnessThreshold,
            alphaPercent: usesSolidSubjects ? solidOpacity : alphaPercent,
            subjectCurve: subjectCurve,
            solidSubject: usesSolidSubjects ? solidOptions : nil
        )
    }

    func resetCompositeSettings() {
        differenceThreshold = 0
        lightenBrightnessThreshold = 0
        darkenBrightnessThreshold = 255
        alphaPercent = 45
        solidSubjects = true
        solidThreshold = 22
        solidOpacity = 100
        solidOptions = SolidSubjectOptions()
        subjectCurve = .linear
        useAutomaticBackground()
    }

    func useAutomaticBackground() {
        guard !isGenerating, manualBackground != nil else { return }
        manualBackground = nil
        batch?.composite = nil
    }

    @discardableResult
    func useCurrentFrameAsBackground(at seconds: Double? = nil) -> Task<Bool, Never>? {
        guard let asset, duration > 0, !isGenerating else { return nil }
        let time = Self.clamp(seconds ?? currentTime, 0, max(0, duration - 1.0 / 600))
        isGenerating = true
        status = "正在读取背景参考帧…"
        return Task.detached {
            let frame = Self.extractCGImages(asset: asset, times: [time], maximumSize: Self.previewSize).first
            let pixels = frame.flatMap { MotionCompositor.rgbaBuffer(from: $0.image) }
            return await MainActor.run {
                guard self.asset === asset else { return false }
                self.isGenerating = false
                guard let pixels else {
                    self.status = "未能读取背景参考帧，请稍微移动播放位置后重试。"
                    return false
                }
                self.manualBackground = (time, pixels)
                self.batch?.composite = nil
                self.status = "已选取 \(Self.formatTime(time)) 的画面作为运动主体的背景参考。"
                return true
            }
        }
    }

    func openVideo() {
        let panel = NSOpenPanel()
        panel.title = "选择飞行视频或调校片段"
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie, .video, .solidClip]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        if panel.runModal() == .OK, let url = panel.url {
            openFile(url)
        }
    }

    func openFile(_ url: URL) {
        guard url.isFileURL else { return }
        guard url.pathExtension.lowercased() == "vfsclip" else { loadVideo(url); return }
        do {
            let preset = try SolidClipPreset.read(url)
            loadVideo(preset.videoURL(relativeTo: url), preset: preset)
        } catch {
            status = "无法打开调校片段：" + error.localizedDescription
        }
    }

    @discardableResult
    func loadVideo(_ url: URL, preset: SolidClipPreset? = nil) -> Task<Bool, Never> {
        videoURL = url
        batch = nil
        manualBackground = nil
        solidOptions.region = SolidSubjectOptions.fullFrame
        isGenerating = false
        duration = 0
        startTime = 0
        endTime = 0
        currentTime = 0
        status = "正在读取视频..."

        let newAsset = AVURLAsset(url: url)
        asset = newAsset

        stopPlayback()

        let item = AVPlayerItem(asset: newAsset)
        let newPlayer = AVPlayer(playerItem: item)
        player = newPlayer

        timeObserver = newPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.05, preferredTimescale: 600),
            queue: .main
        ) { [weak self, weak newPlayer] time in
            Task { @MainActor in
                guard let self, let newPlayer, self.player === newPlayer else { return }
                self.currentTime = time.seconds.isFinite ? time.seconds : 0
            }
        }

        return Task {
            do {
                let loadedDuration = try await newAsset.load(.duration).seconds
                let tracks = try await newAsset.loadTracks(withMediaType: .video)
                guard asset === newAsset else { return false }
                guard loadedDuration.isFinite, loadedDuration > 0, !tracks.isEmpty else {
                    status = "文件没有可读取的视频轨道或时长。"
                    return false
                }
                duration = loadedDuration
                startTime = 0
                endTime = min(duration, 10)
                currentTime = 0
                status = "已导入：\(url.lastPathComponent)"
                if let preset {
                    guard duration >= preset.end, preset.backgroundTime.map({ $0 < duration }) ?? true else {
                        status = "调校片段的时间超出了这个视频的时长。"
                        return false
                    }
                    resetCompositeSettings()
                    blendMode = .alpha
                    solidThreshold = preset.threshold
                    solidOptions = SolidSubjectOptions(region: preset.region, repairRadius: preset.repairRadius)
                    startTime = preset.start
                    endTime = preset.end
                    intervalText = String(preset.interval)
                    seek(to: preset.start)
                    if let time = preset.backgroundTime {
                        isGenerating = true
                        let reference = await Task.detached {
                            let reader = VideoFrameReader(asset: newAsset, maximumSize: Self.previewSize)
                            return (try? reader.image(at: time)).flatMap(MotionCompositor.rgbaBuffer)
                        }.value
                        guard asset === newAsset else { return false }
                        isGenerating = false
                        guard let reference else { status = "无法读取调校片段中的背景参考帧。"; return false }
                        manualBackground = (time, reference)
                    }
                    return await generatePreviews()?.value == true
                }
                return true
            } catch {
                guard asset === newAsset else { return false }
                status = "读取视频失败：\(error.localizedDescription)"
                return false
            }
        }
    }

    func stopPlayback() {
        player?.pause()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
    }

    func seek(to seconds: Double, completion: @escaping @Sendable (Bool) -> Void = { _ in }) {
        let clamped = Self.clamp(seconds, 0, duration)
        currentTime = clamped
        guard let player else { completion(false); return }
        player.seek(
            to: CMTime(seconds: clamped, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero,
            completionHandler: completion
        )
    }

    func markStart() {
        startTime = Self.clamp(currentTime, 0, max(0, endTime))
    }

    func markEnd() {
        endTime = Self.clamp(currentTime, min(duration, startTime), duration)
    }

    func normalizeSegment() {
        startTime = Self.clamp(startTime, 0, duration)
        endTime = Self.clamp(endTime, 0, duration)

        if endTime < startTime {
            swap(&startTime, &endTime)
        }
    }

    func setIncludedInComposite(_ included: Bool, for id: FramePreview.ID) {
        guard !isGenerating, let index = previews.firstIndex(where: { $0.id == id }),
              previews[index].isIncludedInComposite != included else { return }

        batch?.frames[index].isIncludedInComposite = included
        batch?.composite = nil
        status = selectedPreviewCount == 0
            ? "请至少勾选一张缩略图用于融合。"
            : "已选 \(selectedPreviewCount) 张。点击“生成预览”查看融合图，或直接导出融合图。"
    }

    func selectFrames(at indices: Set<Int>) {
        guard !isGenerating, var updated = currentBatch else { return }
        for index in updated.frames.indices {
            updated.frames[index].isIncludedInComposite = indices.contains(index)
        }
        updated.composite = nil
        batch = updated
    }

    @discardableResult
    func generatePreviews(savingCompositeTo destination: URL? = nil, overwrite: Bool = true) -> Task<Bool, Never>? {
        guard !isGenerating else { return nil }
        guard let asset, duration > 0 else {
            status = "请先导入视频。"
            return nil
        }

        normalizeSegment()

        guard let sampling = samplingPlan else {
            status = "分割间隔必须是大于 0 的数字。"
            return nil
        }

        let cachedFrames = currentBatch?.frames
        if destination != nil && cachedFrames == nil {
            status = "请先生成当前片段的抽帧缩略图。"
            return nil
        }
        if cachedFrames != nil && selectedPreviewCount == 0 {
            status = "请至少勾选一张缩略图用于融合。"
            return nil
        }
        let cachedImage = compositeImage
        let selectedSettings = compositeSettings
        let manualReference = manualBackground
        let cachedBackground = currentBatch?.automaticBackground
        isGenerating = true
        if destination != nil {
            status = "正在按视频原始分辨率融合 \(selectedPreviewCount) 张抽帧…"
        } else if cachedFrames != nil {
            status = "正在融合已选的 \(selectedPreviewCount) 张抽帧…"
        } else {
            batch = nil
            status = "正在抽取 \(sampling.times.count) 张预览…"
        }

        return Task.detached {
            let frames = cachedFrames ?? Self.extractCGImages(
                asset: asset,
                times: sampling.times,
                maximumSize: Self.previewSize
            ).map { FramePreview(time: $0.time, image: $0.image) }
            let selected = frames.filter(\.isIncludedInComposite).map { (time: $0.time, image: $0.image) }
            let needsBackground = selectedSettings.needsBackground(frameCount: selected.count) && manualReference == nil && !frames.isEmpty
            let automaticBackground = cachedBackground ?? (needsBackground
                ? Self.estimateBackground(for: frames, sampling: sampling, asset: asset) : nil)
            let reference = manualReference?.pixels ?? automaticBackground?.pixels
            let composite = cachedImage ?? MotionCompositor.makeComposite(
                selected, settings: selectedSettings, subjectBackground: reference
            )
            let message: String
            var succeeded = false
            if frames.isEmpty {
                message = "当前片段未能抽取到图像，请调整片段后重试。"
            } else if needsBackground && reference == nil {
                message = "当前片段不足以估算背景。请移到没有主体的画面，在“主体曝光”中点“用当前画面作背景”。"
            } else if let destination {
                let source = manualReference.map { CompositeExporter.Background.manual($0.time) }
                    ?? .automatic(automaticBackground?.times ?? [])
                do {
                    let size = try await CompositeExporter.export(
                        asset: asset, times: selected.map(\.time), settings: selectedSettings,
                        background: source, to: destination, overwrite: overwrite
                    )
                    message = "已导出原尺寸融合图（\(size.width) × \(size.height)，\(selected.count) 张抽帧）：\(destination.path)"
                    succeeded = true
                } catch {
                    message = "导出融合图失败：\(error.localizedDescription)"
                }
            } else if composite != nil {
                message = "已用 \(selected.count)/\(frames.count) 张抽帧生成\(selectedSettings.mode.rawValue)融合图（\(selectedSettings.summary)）。"
                succeeded = true
            } else {
                message = "生成融合图失败，请重试。"
            }
            let completed = succeeded
            return await MainActor.run {
                guard self.asset === asset else { return false }
                self.batch = frames.isEmpty ? nil : PreviewBatch(
                    sampling: sampling, frames: frames, settings: selectedSettings, composite: composite,
                    automaticBackground: automaticBackground
                )
                self.isGenerating = false
                self.status = message
                return completed
            }
        }
    }

    func exportFrames() {
        guard let asset else {
            status = "请先导入视频。"
            return
        }

        normalizeSegment()

        guard let sampling = samplingPlan else {
            status = "分割间隔必须是大于 0 的数字。"
            return
        }

        let panel = NSOpenPanel()
        panel.title = "选择抽帧保存目录"
        panel.prompt = "保存到这里"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let directory = panel.url else {
            return
        }

        let times = sampling.times
        guard !times.isEmpty else {
            status = "当前片段没有可抽取的帧。"
            return
        }

        isGenerating = true
        status = "正在导出 \(times.count) 张原始帧..."

        Task.detached {
            let message: String
            do {
                let result = try FrameExporter.write(asset: asset, times: times, to: directory)
                message = "导出完成：\(result.filenames.count)/\(times.count) 张，保存到 \(directory.path)"
            } catch {
                message = "导出抽帧失败：\(error.localizedDescription)"
            }
            await MainActor.run {
                guard self.asset === asset else { return }
                self.isGenerating = false
                self.status = message
            }
        }
    }

    func exportContactSheet() {
        guard !previews.isEmpty else {
            status = "请先生成预览。"
            return
        }

        let panel = NSSavePanel()
        panel.title = "保存预览拼图"
        panel.nameFieldStringValue = "video_frame_contact_sheet.png"
        panel.allowedContentTypes = [.png]

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        guard let image = Self.makeContactSheet(previews) else {
            status = "生成拼图失败。"
            return
        }

        do {
            try CompositeExportFormat.png.write(image, to: url)
            status = "预览拼图已保存：\(url.path)"
        } catch {
            status = "保存拼图失败：\(error.localizedDescription)"
        }
    }

    func exportComposite(format: CompositeExportFormat = .tiff) {
        guard selectedPreviewCount > 0, !isGenerating else {
            status = "请先生成缩略图并勾选至少一张。"
            return
        }

        let panel = NSSavePanel()
        panel.title = "保存原尺寸融合图"
        panel.message = format == .tiff ? "按视频原始分辨率保存为未压缩 TIFF。" : "按视频原始分辨率保存为无损 PNG。"
        panel.nameFieldStringValue = "motion_composite.\(format.rawValue)"
        panel.allowedContentTypes = [format.contentType]

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        generatePreviews(savingCompositeTo: url)
    }

    nonisolated private static func estimateBackground(
        for frames: [FramePreview], sampling: SamplingPlan, asset: AVAsset
    ) -> MotionCompositor.EstimatedBackground? {
        if frames.count >= 3 {
            return MotionCompositor.estimateBackground(from: frames.map { (time: $0.time, image: $0.image) })
        }
        guard sampling.end > sampling.start else { return nil }
        // With sparse sampling, take five reference frames inside the segment.
        // These extra samples only estimate the background and never enter the blend.
        let times = (0..<5).map { sampling.start + (Double($0) + 0.5) / 5 * (sampling.end - sampling.start) }
        let references = extractCGImages(asset: asset, times: times, maximumSize: previewSize)
        return MotionCompositor.estimateBackground(from: references)
    }

    nonisolated private static func extractCGImages(
        asset: AVAsset,
        times: [Double],
        maximumSize: CGSize
    ) -> [(time: Double, image: CGImage)] {
        let reader = VideoFrameReader(asset: asset, maximumSize: maximumSize)

        var output: [(time: Double, image: CGImage)] = []

        for seconds in times {
            do {
                let image = try reader.image(at: seconds)
                output.append((time: seconds, image: image))
            } catch {
                continue
            }
        }

        return output
    }

    nonisolated private static func dilate(
        _ mask: [UInt8],
        width: Int,
        height: Int,
        radius: Int
    ) -> [UInt8] {
        guard radius > 0 else {
            return mask
        }

        var output = mask

        for y in 0..<height {
            for x in 0..<width {
                let index = y * width + x
                guard mask[index] > 0 else {
                    continue
                }

                let minY = max(0, y - radius)
                let maxY = min(height - 1, y + radius)
                let minX = max(0, x - radius)
                let maxX = min(width - 1, x + radius)

                for yy in minY...maxY {
                    for xx in minX...maxX {
                        output[yy * width + xx] = 255
                    }
                }
            }
        }

        return output
    }

    nonisolated static func makeContactSheet(_ previews: [FramePreview], cellWidth: Int = 420) -> CGImage? {
        guard !previews.isEmpty else { return nil }
        let columns = min(4, max(1, previews.count))
        let cellHeight = cellWidth * 5 / 7
        let labelHeight = 34
        let rows = Int(ceil(Double(previews.count) / Double(columns)))
        let width = columns * cellWidth
        let height = rows * (cellHeight + labelHeight)

        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )

        guard let bitmap, let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            return nil
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context

        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 18, weight: .medium),
            .foregroundColor: NSColor.black,
            .paragraphStyle: paragraph
        ]

        for (index, item) in previews.enumerated() {
            let row = index / columns
            let col = index % columns
            let x = col * cellWidth
            let y = height - (row + 1) * (cellHeight + labelHeight)

            let imageRect = NSRect(x: x + 10, y: y + labelHeight + 10, width: cellWidth - 20, height: cellHeight - 20)
            NSImage(cgImage: item.image, size: .zero).draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1.0)

            let label = "t = \(formatTime(item.time))"
            label.draw(in: NSRect(x: x, y: y + 4, width: cellWidth, height: labelHeight), withAttributes: attrs)
        }

        NSGraphicsContext.restoreGraphicsState()
        return bitmap.cgImage
    }

    nonisolated private static func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
        min(max(value, low), high)
    }

    nonisolated static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0.000s" }
        return String(format: "%.3fs", seconds)
    }
}
