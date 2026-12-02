import Foundation
import MCP

struct ToolFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

extension Value {
    var number: Double? { doubleValue ?? intValue.map(Double.init) }
}

/// The same constraints are advertised to the client and enforced before dispatch.
private indirect enum InputType {
    case text, boolean, choice([String]), integer(Int, Int?), number(Double, Double?)
    case list(InputType, ClosedRange<Int>)

    var schema: [String: Value] {
        switch self {
        case .text: return ["type": "string", "minLength": 1]
        case .boolean: return ["type": "boolean"]
        case .choice(let options): return ["type": "string", "enum": .array(options.map(Value.string))]
        case let .integer(low, high):
            var result: [String: Value] = ["type": "integer", "minimum": .int(low)]
            result["maximum"] = high.map(Value.int)
            return result
        case let .number(low, high):
            var result: [String: Value] = ["type": "number", "minimum": .double(low)]
            result["maximum"] = high.map(Value.double)
            return result
        case let .list(item, count):
            return ["type": "array", "items": .object(item.schema),
                    "minItems": .int(count.lowerBound), "maxItems": .int(count.upperBound)]
        }
    }

    func accepts(_ value: Value) -> Bool {
        switch self {
        case .text: return value.stringValue.map { !$0.isEmpty } == true
        case .boolean: return value.boolValue != nil
        case .choice(let options): return value.stringValue.map(options.contains) == true
        case let .integer(low, high):
            guard let n = value.intValue else { return false }
            return n >= low && n <= (high ?? Int.max)
        case let .number(low, high):
            guard let n = value.number, n.isFinite else { return false }
            return n >= low && n <= (high ?? .infinity)
        case let .list(item, count):
            guard let values = value.arrayValue else { return false }
            return count.contains(values.count) && values.allSatisfy(item.accepts)
        }
    }
}

private struct Field {
    let type: InputType
    let description: String
    init(_ type: InputType, _ description: String) {
        self.type = type
        self.description = description
    }
}

private struct Specification {
    let description: String
    let fields: [String: Field]
    let required: [String]
    init(_ description: String, _ fields: [String: Field] = [:], required: [String] = []) {
        self.description = description
        self.fields = fields
        self.required = required
    }
}

enum SamplerTool: String, CaseIterable {
    case openVideo = "open_video", state = "get_state", playback = "set_playback"
    case segment = "set_segment", sample = "sample_frames", select = "select_frames"
    case fusion = "set_fusion", exposure = "set_exposure", background = "set_background"
    case reset = "reset_settings", preview = "preview"
    case exportComposite = "export_composite", exportFrames = "export_frames", exportSheet = "export_contact_sheet"

    private var spec: Specification {
        let time = Field(.number(0, nil), "Seconds from the beginning of the video.")
        let index = Field(.integer(0, nil), "Zero-based index in the current sampled frame list.")
        let path = Field(.text, "Absolute local filesystem path.")
        let overwrite = Field(.boolean, "Replace an existing image atomically. Default false.")
        let byte = InputType.integer(0, 255)
        let percent = InputType.integer(0, 100)
        switch self {
        case .openVideo:
            return .init("Open a local video or .vfsclip calibrated segment. A preset also restores its settings and samples frames.",
                         ["path": path], required: ["path"])
        case .state:
            return .init("Read video, playhead, sampling range, selection count, fusion, exposure and background settings.")
        case .playback:
            return .init("Seek and/or play or pause the session video. Use preview to see a frame.",
                         ["time": time, "playing": Field(.boolean, "True to play, false to pause.")])
        case .segment:
            return .init("Set sampling boundaries and interval in seconds. Omitted values are preserved. mark uses the current playhead.",
                         ["start": time, "end": time, "interval": Field(.number(0, nil), "Positive interval in seconds."),
                          "mark": Field(.choice(["start", "end"]), "Set this boundary to the playhead.")])
        case .sample:
            return .init("Sample the current segment. List decoded frames with index, time and selection. New batches start fully selected.",
                         ["offset": index, "limit": Field(.integer(1, 200), "Maximum entries to return. Default 100.")])
        case .select:
            return .init("Replace the fusion selection by zero-based sample indices. An empty list clears the selection.",
                         ["indices": Field(.list(.integer(0, nil), 0...2001), "Indices from sample_frames.")], required: ["indices"])
        case .fusion:
            return .init("Change any fusion settings. Alpha mode enables either solid subjects or traditional transparent blending.", [
                "mode": Field(.choice(["lighten", "darken", "alpha"]), "Blend mode."),
                "differenceThreshold": Field(byte, "RGB change threshold for ordinary blending."),
                "lightenBrightnessThreshold": Field(byte, "Minimum brightness in lighten mode."),
                "darkenBrightnessThreshold": Field(byte, "Maximum brightness in darken mode."),
                "alphaPercent": Field(percent, "Blend strength for traditional alpha."),
                "solidSubjects": Field(.boolean, "Use solid subject extraction in alpha mode."),
                "solidThreshold": Field(byte, "Motion threshold for solid subjects."),
                "solidOpacity": Field(percent, "Opacity of solid subjects."),
                "region": Field(.list(.number(0, 1), 4...4), "Normalized [left, top, right, bottom], origin at top left."),
                "repairRadius": Field(.integer(0, 12), "Outline repair radius at preview scale.")
            ])
        case .exposure:
            return .init("Choose a subject exposure preset or set three monotone output levels.", [
                "preset": Field(.choice(["linear", "standard_s"]), "Named exposure curve."),
                "curve": Field(.list(byte, 3...3), "Output levels for shadows, midtones and highlights, in ascending order.")
            ])
        case .background:
            return .init("Use an automatic background, the current playhead, or a specific time (including outside the segment).", [
                "mode": Field(.choice(["auto", "current", "time"]), "Background reference source."), "time": time
            ], required: ["mode"])
        case .reset:
            return .init("Restore all fusion parameters, subject curve, ROI and automatic background. Keep blend mode and selection.")
        case .preview:
            return .init("Return an inline JPEG. frame uses an index, a time, or the playhead. contact_sheet shows a page in time order. composite uses selected frames.", [
                "kind": Field(.choice(["frame", "contact_sheet", "composite"]), "Image to return."), "time": time, "index": index,
                "offset": index, "limit": Field(.integer(1, 16), "Contact sheet page size. Default 12.")
            ], required: ["kind"])
        case .exportComposite:
            return .init("Export selected frames at video resolution to uncompressed .tif/.tiff or lossless .png.",
                         ["path": path, "overwrite": overwrite], required: ["path"])
        case .exportFrames:
            return .init("Export the entire sampling plan as original-resolution PNGs into a new or empty directory. Returns saved names and undecodable times.",
                         ["directory": path], required: ["directory"])
        case .exportSheet:
            return .init("Export all sampled thumbnails with timestamps in one PNG contact sheet.",
                         ["path": path, "overwrite": overwrite], required: ["path"])
        }
    }

    var definition: Tool {
        let spec = spec
        let properties = spec.fields.mapValues { field -> Value in
            var schema = field.type.schema
            schema["description"] = .string(field.description)
            return .object(schema)
        }
        return Tool(name: rawValue, description: spec.description, inputSchema: .object([
            "type": "object", "properties": .object(properties), "required": .array(spec.required.map(Value.string)),
            "additionalProperties": false
        ]), annotations: .init(readOnlyHint: self == .state || self == .preview || self == .sample,
                               destructiveHint: self == .exportComposite || self == .exportSheet, openWorldHint: false))
    }

    func validate(_ args: [String: Value]) throws {
        let spec = spec
        for name in spec.required where args[name] == nil { throw ToolFailure("Missing required argument: \(name)") }
        for (name, value) in args {
            guard let field = spec.fields[name] else { throw ToolFailure("Unknown argument: \(name)") }
            guard field.type.accepts(value) else { throw ToolFailure("Invalid \(name). \(field.description) See tools/list for allowed values.") }
        }
    }
}
