import AppKit
import AVFoundation
import MCP

typealias ToolArguments = [String: Value]

@MainActor
final class SamplerSession {
    private(set) var model = SamplerViewModel()
    private var busy = false

    func call(_ tool: SamplerTool, arguments args: ToolArguments) async -> CallTool.Result {
        do {
            try tool.validate(args)
            guard !busy else { throw ToolFailure("Another call is in progress. Retry when it finishes.") }
            busy = true
            defer { busy = false }
            if tool != .openVideo && tool != .state && model.asset == nil {
                throw ToolFailure("Open a video with open_video first.")
            }
            return try await perform(tool, args)
        } catch {
            return .init(content: [.text(text: error.localizedDescription, annotations: nil, _meta: nil)], isError: true)
        }
    }

    private func perform(_ tool: SamplerTool, _ args: ToolArguments) async throws -> CallTool.Result {
        switch tool {
        case .openVideo:
            let url = try localURL(args["path"])
            guard try url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw ToolFailure("Expected a local video or .vfsclip file.")
            }
            let preset = url.pathExtension.lowercased() == "vfsclip" ? try SolidClipPreset.read(url) : nil
            let opened = SamplerViewModel()
            guard await opened.loadVideo(preset?.videoURL(relativeTo: url) ?? url, preset: preset).value else {
                opened.stopPlayback()
                throw ToolFailure(opened.status)
            }
            model.stopPlayback()
            model = opened
        case .state:
            break
        case .playback:
            guard !args.isEmpty, let player = model.player else { throw ToolFailure("Provide time and/or playing.") }
            let time = try args["time"].map { try videoTime($0.number) }
            if args["playing"]?.boolValue == false { player.pause() }
            if let time {
                let finished = await withCheckedContinuation { continuation in
                    model.seek(to: time) { continuation.resume(returning: $0) }
                }
                guard finished else { throw ToolFailure("The seek did not finish.") }
            }
            if args["playing"]?.boolValue == true { player.play() }
        case .segment:
            try setSegment(args)
        case .sample:
            try await ensureFrames()
            return try result(try framePage(args, defaultLimit: 100).info)
        case .select:
            try await ensureFrames()
            let indices = Set(args["indices"]?.arrayValue?.compactMap(\.intValue) ?? [])
            guard indices.allSatisfy(model.previews.indices.contains) else {
                throw ToolFailure("A selected index is outside this batch. Call sample_frames for the current indices.")
            }
            model.selectFrames(at: indices)
        case .fusion:
            try setFusion(args)
        case .exposure:
            try setExposure(args)
        case .background:
            let mode = args["mode"]?.stringValue
            guard (mode == "time") == (args["time"] != nil) else { throw ToolFailure("Supply time only for mode=time.") }
            if mode == "auto" {
                model.useAutomaticBackground()
            } else {
                let time = try videoTime(args["time"]?.number ?? model.currentTime)
                guard await model.useCurrentFrameAsBackground(at: time)?.value == true else { throw ToolFailure(model.status) }
            }
        case .reset:
            model.resetCompositeSettings()
        case .preview:
            return try await preview(args)
        case .exportComposite, .exportSheet, .exportFrames:
            return try await export(tool, args)
        }
        return try result(state)
    }

    func videoTime(_ value: Double?) throws -> Double {
        guard let value, (0...model.duration).contains(value) else {
            throw ToolFailure("Time must be between 0 and \(model.duration) seconds.")
        }
        return value
    }

    func localURL(_ value: Value?) throws -> URL {
        guard let path = value?.stringValue, path.hasPrefix("/"), !path.utf8.contains(0) else {
            throw ToolFailure("Expected an absolute local filesystem path.")
        }
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    private func setSegment(_ args: ToolArguments) throws {
        guard !args.isEmpty else { throw ToolFailure("Provide a boundary, interval or mark.") }
        let mark = args["mark"]?.stringValue
        if let mark, args[mark] != nil { throw ToolFailure("Specify either mark or an explicit value for that boundary.") }
        let start = try videoTime(mark == "start" ? model.currentTime : args["start"]?.number ?? model.startTime)
        let end = try videoTime(mark == "end" ? model.currentTime : args["end"]?.number ?? model.endTime)
        let interval = args["interval"]?.number ?? Double(model.intervalText) ?? 1
        guard start <= end, interval > 0 else { throw ToolFailure("Require start ≤ end and interval > 0.") }
        model.startTime = start
        model.endTime = end
        model.intervalText = String(interval)
    }

    private func setFusion(_ args: ToolArguments) throws {
        guard !args.isEmpty else { throw ToolFailure("Provide at least one fusion setting.") }
        if let bounds = args["region"]?.arrayValue?.compactMap(\.number) {
            guard bounds.count == 4, bounds[0] < bounds[2], bounds[1] < bounds[3] else {
                throw ToolFailure("region requires left < right and top < bottom.")
            }
            model.solidOptions.region = CGRect(x: bounds[0], y: bounds[1], width: bounds[2] - bounds[0], height: bounds[3] - bounds[1])
        }
        if let key = args["mode"]?.stringValue, let mode = CompositeBlendMode.allCases.first(where: { $0.mcpName == key }) {
            model.blendMode = mode
        }
        if let n = args["differenceThreshold"]?.intValue { model.differenceThreshold = n }
        if let n = args["lightenBrightnessThreshold"]?.intValue { model.lightenBrightnessThreshold = n }
        if let n = args["darkenBrightnessThreshold"]?.intValue { model.darkenBrightnessThreshold = n }
        if let n = args["alphaPercent"]?.intValue { model.alphaPercent = n }
        if let enabled = args["solidSubjects"]?.boolValue { model.solidSubjects = enabled }
        if let n = args["solidThreshold"]?.intValue { model.solidThreshold = n }
        if let n = args["solidOpacity"]?.intValue { model.solidOpacity = n }
        if let n = args["repairRadius"]?.intValue { model.solidOptions.repairRadius = n }
    }

    private func setExposure(_ args: ToolArguments) throws {
        guard args.count == 1 else { throw ToolFailure("Specify exactly one of preset or curve.") }
        if let preset = args["preset"]?.stringValue {
            model.subjectCurve = preset == "linear" ? .linear : .standardS
        } else if let points = args["curve"]?.arrayValue?.compactMap(\.intValue), points.count == 3,
                  let curve = SubjectExposureCurve.custom(shadows: points[0], midtones: points[1], highlights: points[2]) {
            model.subjectCurve = curve
        } else { throw ToolFailure("curve requires shadows ≤ midtones ≤ highlights.") }
    }

    private var state: ToolArguments {
        let region = model.solidOptions.region
        let settings: ToolArguments = [
            "mode": .string(model.blendMode.mcpName), "differenceThreshold": .int(model.differenceThreshold),
            "lightenBrightnessThreshold": .int(model.lightenBrightnessThreshold), "darkenBrightnessThreshold": .int(model.darkenBrightnessThreshold),
            "alphaPercent": .int(model.alphaPercent), "solidSubjects": .bool(model.solidSubjects), "solidThreshold": .int(model.solidThreshold),
            "solidOpacity": .int(model.solidOpacity), "repairRadius": .int(model.solidOptions.repairRadius),
            "region": .array([region.minX, region.minY, region.maxX, region.maxY].map { .double(Double($0)) })
        ]
        return [
            "video": model.videoURL.map { .string($0.path) } ?? .null, "duration": .double(model.duration),
            "time": .double(model.currentTime), "playing": .bool((model.player?.rate ?? 0) != 0),
            "start": .double(model.startTime), "end": .double(model.endTime), "interval": .double(Double(model.intervalText) ?? 1),
            "estimatedCount": .int(model.estimatedCount), "sampledCount": .int(model.previews.count),
            "selectedCount": .int(model.selectedPreviewCount), "fusion": .object(settings),
            "curve": .array(SubjectExposureCurve.Point.allCases.map { .int(model.subjectCurve[$0]) }),
            "backgroundTime": model.subjectBackgroundTime.map(Value.double) ?? .null
        ]
    }

    func ensureFrames() async throws {
        if model.previews.isEmpty { _ = await model.generatePreviews()?.value }
        guard !model.previews.isEmpty else { throw ToolFailure(model.status) }
    }

    func framePage(_ args: ToolArguments, defaultLimit: Int) throws -> (frames: [FramePreview], info: ToolArguments) {
        let frames = model.previews
        let offset = args["offset"]?.intValue ?? 0
        guard frames.indices.contains(offset) else { throw ToolFailure("offset must be less than \(frames.count).") }
        let page = frames.dropFirst(offset).prefix(args["limit"]?.intValue ?? defaultLimit)
        let entries: [Value] = page.enumerated().map { i, frame in
            .object(["index": .int(offset + i), "time": .double(frame.time), "selected": .bool(frame.isIncludedInComposite)])
        }
        let next = offset + page.count
        return (Array(page), ["frames": .array(entries), "count": .int(frames.count),
                              "nextOffset": next < frames.count ? .int(next) : .null])
    }

    func result(_ fields: ToolArguments, image: CGImage? = nil) throws -> CallTool.Result {
        var fields = fields
        var content = [Tool.Content]()
        if let image {
            guard let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else {
                throw ToolFailure("Could not encode preview image.")
            }
            fields["width"] = .int(image.width)
            fields["height"] = .int(image.height)
            content.append(.image(data: jpeg.base64EncodedString(), mimeType: "image/jpeg", annotations: nil, _meta: nil))
        }
        let data = try JSONEncoder().encode(fields)
        content.insert(.text(text: String(decoding: data, as: UTF8.self), annotations: nil, _meta: nil), at: 0)
        return .init(content: content, structuredContent: Optional(Value.object(fields)), isError: false)
    }
}

private extension CompositeBlendMode {
    var mcpName: String {
        switch self {
        case .lighten: return "lighten"
        case .darken: return "darken"
        case .alpha: return "alpha"
        }
    }
}
