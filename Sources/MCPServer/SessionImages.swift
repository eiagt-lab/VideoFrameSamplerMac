import AppKit
import AVFoundation
import Darwin
import ImageIO
import MCP

extension SamplerSession {
    func preview(_ args: ToolArguments) async throws -> CallTool.Result {
        switch args["kind"]?.stringValue {
        case "frame":
            guard args["offset"] == nil, args["limit"] == nil, args["time"] == nil || args["index"] == nil else {
                throw ToolFailure("For frame previews specify at most one of time or index.")
            }
            if let index = args["index"]?.intValue {
                try await ensureFrames()
                guard model.previews.indices.contains(index) else { throw ToolFailure("Frame index out of range.") }
                let frame = model.previews[index]
                return try result(["index": .int(index), "time": .double(frame.time)], image: frame.image)
            }
            guard let asset = model.asset else { throw ToolFailure("Open a video first.") }
            let time = try videoTime(args["time"]?.number ?? model.currentTime)
            // The movie's end is the first instant after its last displayed frame.
            let sampleTime = min(time, max(0, model.duration - 1.0 / 600))
            let image = try await Task.detached {
                try VideoFrameReader(asset: asset, maximumSize: SamplerViewModel.previewSize).image(at: sampleTime)
            }.value
            return try result(["time": .double(sampleTime)], image: image)
        case "contact_sheet":
            guard args["time"] == nil, args["index"] == nil else { throw ToolFailure("Use offset and limit for a contact sheet.") }
            try await ensureFrames()
            let page = try framePage(args, defaultLimit: 12)
            guard let image = SamplerViewModel.makeContactSheet(page.frames, cellWidth: 280) else {
                throw ToolFailure("Could not draw the contact sheet.")
            }
            return try result(page.info, image: image)
        default:
            guard args.count == 1 else { throw ToolFailure("A composite preview takes only kind.") }
            try await ensureFrames()
            if model.compositeImage == nil { _ = await model.generatePreviews()?.value }
            guard let image = model.compositeImage else { throw ToolFailure(model.status) }
            return try result(["selectedCount": .int(model.selectedPreviewCount)], image: image)
        }
    }

    func export(_ tool: SamplerTool, _ args: ToolArguments) async throws -> CallTool.Result {
        if tool == .exportFrames {
            guard let asset = model.asset else { throw ToolFailure("Open a video first.") }
            let directory = try localURL(args["directory"])
            let times = model.samplingTimes
            let saved = try await Task.detached {
                try Self.writeFrameDirectory(asset: asset, times: times, directory: directory)
            }.value
            return try result(["directory": .string(directory.path), "savedCount": .int(saved.filenames.count),
                               "files": .array(saved.filenames.map(Value.string)), "skippedTimes": .array(saved.skippedTimes.map(Value.double))])
        }

        let url = try localURL(args["path"])
        guard let format = CompositeExportFormat(url: url), tool == .exportComposite || format == .png else {
            throw ToolFailure(tool == .exportSheet ? "A contact sheet needs a .png path." : "Use a .png, .tif or .tiff path.")
        }
        guard url.resolvingSymlinksInPath() != model.videoURL?.resolvingSymlinksInPath() else {
            throw ToolFailure("Choose an output path separate from the input video.")
        }
        let overwrite = args["overwrite"]?.boolValue ?? false
        if !overwrite && FileManager.default.fileExists(atPath: url.path) {
            throw ToolFailure("The image already exists. Choose another path or set overwrite=true.")
        }
        try await ensureFrames()
        let count: Int
        if tool == .exportComposite {
            guard await model.generatePreviews(savingCompositeTo: url, overwrite: overwrite)?.value == true else {
                throw ToolFailure(model.status)
            }
            count = model.selectedPreviewCount
        } else {
            let frames = model.previews
            try await Task.detached {
                guard let sheet = SamplerViewModel.makeContactSheet(frames) else { throw ToolFailure("Could not draw the contact sheet.") }
                try format.write(sheet, to: url, overwrite: overwrite)
            }.value
            count = frames.count
        }
        var info: ToolArguments = ["path": .string(url.path), "format": .string(format.rawValue), "frameCount": .int(count)]
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int {
            info["width"] = .int(width)
            info["height"] = .int(height)
        }
        return try result(info)
    }

    /// Stage the whole batch beside the destination. POSIX rename can replace an empty
    /// directory but cannot remove a nonempty one, even if another client wrote to it meanwhile.
    private nonisolated static func writeFrameDirectory(asset: AVAsset, times: [Double], directory: URL) throws -> FrameExporter.Result {
        let fm = FileManager.default
        if fm.fileExists(atPath: directory.path) {
            guard try fm.contentsOfDirectory(atPath: directory.path).isEmpty else {
                throw ToolFailure("Choose a new or empty directory for the frame batch.")
            }
        }
        let stage = directory.deletingLastPathComponent().appendingPathComponent(".VideoFrameSampler-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        let written = try FrameExporter.write(asset: asset, times: times, to: stage)
        guard !written.filenames.isEmpty else { throw ToolFailure("No frames could be decoded from this segment.") }
        guard rename(stage.path, directory.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return written
    }
}
