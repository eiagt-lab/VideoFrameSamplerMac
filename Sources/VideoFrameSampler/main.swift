import SwiftUI
import AVKit

struct ContentView: View {
    @StateObject private var model = SamplerViewModel()

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            HStack(spacing: 0) {
                leftPane
                Divider()
                rightPane
            }
            Divider()
            Text(model.status)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
        }
        .onOpenURL { model.openFile($0) }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Button("导入视频") {
                model.openVideo()
            }
            .keyboardShortcut("o", modifiers: [.command])

            if let url = model.videoURL {
                Text(url.lastPathComponent)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else {
                Text("Video Frame Sampler")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("生成预览") {
                model.generatePreviews()
            }
            .disabled(!model.canGeneratePreview)

            Button("导出抽帧") {
                model.exportFrames()
            }
            .disabled(model.videoURL == nil || model.isGenerating)

            Menu {
                Button("TIFF（未压缩）") { model.exportComposite(format: .tiff) }
                Button("PNG（无损压缩）") { model.exportComposite(format: .png) }
            } label: {
                Text("导出融合图")
            } primaryAction: {
                model.exportComposite()
            }
            .fixedSize()
            .help("按视频原始分辨率导出未压缩 TIFF。点箭头可选 PNG。")
            .disabled(model.selectedPreviewCount == 0 || model.isGenerating)

            Button("导出拼图") {
                model.exportContactSheet()
            }
            .disabled(model.previews.isEmpty || model.isGenerating)
        }
        .padding(12)
    }

    private var leftPane: some View {
        VStack(spacing: 14) {
            playerView
            controls
        }
        .frame(minWidth: 520, idealWidth: 620, maxWidth: 760, maxHeight: .infinity)
        .padding(16)
    }

    private var playerView: some View {
        Group {
            if let player = model.player {
                VideoPlayer(player: player)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(nsColor: .windowBackgroundColor))
                    .overlay {
                        VStack(spacing: 10) {
                            Image(systemName: "film")
                                .font(.system(size: 48))
                                .foregroundStyle(.secondary)
                            Text("导入视频后在这里预览")
                                .foregroundStyle(.secondary)
                        }
                    }
            }
        }
        .frame(minHeight: 180, idealHeight: 360, maxHeight: 360)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("当前时间")
                    .frame(width: 72, alignment: .leading)
                Slider(
                    value: Binding(
                        get: { model.currentTime },
                        set: { model.seek(to: $0) }
                    ),
                    in: 0...max(model.duration, 0.001)
                )
                Text(SamplerViewModel.formatTime(model.currentTime))
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 82, alignment: .trailing)
            }

            HStack {
                Text("起点")
                    .frame(width: 72, alignment: .leading)
                Slider(value: Binding(
                    get: { model.startTime },
                    set: {
                        model.startTime = min($0, model.endTime)
                        model.seek(to: model.startTime)
                    }
                ), in: 0...max(model.duration, 0.001))
                Text(SamplerViewModel.formatTime(model.startTime))
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 82, alignment: .trailing)
                Button("设为当前") { model.markStart() }
            }
            .disabled(model.isGenerating)

            HStack {
                Text("终点")
                    .frame(width: 72, alignment: .leading)
                Slider(value: Binding(
                    get: { model.endTime },
                    set: {
                        model.endTime = max($0, model.startTime)
                        model.seek(to: model.endTime)
                    }
                ), in: 0...max(model.duration, 0.001))
                Text(SamplerViewModel.formatTime(model.endTime))
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 82, alignment: .trailing)
                Button("设为当前") { model.markEnd() }
            }
            .disabled(model.isGenerating)

            HStack(spacing: 12) {
                Text("抽帧间隔")
                    .frame(width: 72, alignment: .leading)
                TextField("秒", text: $model.intervalText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                Text("秒")
                    .foregroundStyle(.secondary)

                Text("预计 \(model.estimatedCount) 张")
                    .foregroundStyle(.secondary)

                if model.isGenerating {
                    ProgressView()
                        .scaleEffect(0.8)
                }

                Spacer()
            }
            .disabled(model.isGenerating)

            fusionControls
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var fusionControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Text("融合方式")
                    .frame(width: 72, alignment: .leading)
                Picker("融合方式", selection: $model.blendMode) {
                    ForEach(CompositeBlendMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            if model.blendMode == .alpha {
                HStack(spacing: 12) {
                    Toggle("实心主体", isOn: $model.solidSubjects)
                    if model.solidSubjects {
                        Button("范围与轮廓…") { model.showingSolidOptions = true }
                            .popover(isPresented: $model.showingSolidOptions) { SolidSubjectEditor(model: model) }
                    }
                }
            } else {
                Text("黑背景优先用亮部保留，浅背景深色主体用暗部保留。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            parameterRow(
                model.usesSolidSubjects ? "主体阈值" : "变化阈值",
                value: model.usesSolidSubjects ? $model.solidThreshold : $model.differenceThreshold,
                range: 0...255,
                unit: "/ 255",
                help: model.usesSolidSubjects ? "降低阈值可纳入对比度低的细节，升高可过滤摇动的草叶。" : "与第一张勾选帧的颜色差至少达到该值才参与融合。"
            )

            if model.blendMode != .alpha {
                parameterRow(
                    "亮度阈值",
                    value: brightnessThresholdBinding,
                    range: 0...255,
                    unit: "/ 255",
                    help: model.blendMode == .darken
                        ? "仅融合亮度不高于该值的像素。调低可只保留更暗的内容。"
                        : "仅融合亮度不低于该值的像素。调高可只保留更亮的内容。"
                )
            }

            parameterRow(
                model.usesSolidSubjects ? "不透明度" : "叠加强度",
                value: model.usesSolidSubjects ? $model.solidOpacity : $model.alphaPercent,
                range: 0...100,
                unit: "%",
                help: model.usesSolidSubjects ? "100% 时，识别出的机身内部使用对应原帧的颜色。" : "每次叠加使用的新帧比例，整帧叠加默认 45%。"
            )
            .disabled(model.blendMode != .alpha)

            HStack(spacing: 12) {
                Text("主体曝光")
                    .frame(width: 72, alignment: .leading)
                Button("编辑 S 曲线…") { model.showingSubjectCurve = true }
                    .popover(isPresented: $model.showingSubjectCurve) {
                        SubjectExposureEditor(model: model)
                    }
                Text(model.subjectCurve == .linear ? "原始曝光" : "曲线已调整")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(alignment: .top, spacing: 12) {
                Text(fusionHint + " 调整后点击“生成预览”。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button("恢复默认") {
                    model.resetCompositeSettings()
                }
                .controlSize(.small)
                .help("恢复全部融合参数的默认值，保留当前融合方式。")
            }
        }
        .disabled(model.isGenerating)
    }

    private var brightnessThresholdBinding: Binding<Int> {
        Binding(
            get: {
                model.blendMode == .darken ? model.darkenBrightnessThreshold : model.lightenBrightnessThreshold
            },
            set: {
                if model.blendMode == .darken {
                    model.darkenBrightnessThreshold = $0
                } else {
                    model.lightenBrightnessThreshold = $0
                }
            }
        )
    }

    private var fusionHint: String {
        switch model.blendMode {
        case .lighten:
            return "变化阈值越大，过滤越多；仅融合亮度 ≥ 阈值的像素。"
        case .darken:
            return "变化阈值越大，过滤越多；仅融合亮度 ≤ 阈值的像素。"
        case .alpha:
            return model.solidSubjects ? "用原帧保留各位置的主体。可框选飞行范围，减少树叶和车辆干扰。" : "每次按设定强度叠入新帧，强度越大，新帧越明显。"
        }
    }

    private func parameterRow(
        _ title: String,
        value: Binding<Int>,
        range: ClosedRange<Int>,
        unit: String,
        help: String
    ) -> some View {
        let boundedValue = Binding<Int>(
            get: { value.wrappedValue },
            set: { value.wrappedValue = min(max($0, range.lowerBound), range.upperBound) }
        )

        return HStack(spacing: 12) {
            Text(title)
                .frame(width: 72, alignment: .leading)
            Slider(
                value: Binding(
                    get: { Double(boundedValue.wrappedValue) },
                    set: { boundedValue.wrappedValue = Int($0.rounded()) }
                ),
                in: Double(range.lowerBound)...Double(range.upperBound),
                step: 1
            )
            .accessibilityLabel(title)
            TextField(title, value: boundedValue, format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 52)
                .accessibilityLabel(title + "数值")
            Text(unit)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 32, alignment: .leading)
        }
        .help(help)
    }

    private var compositePlaceholder: String {
        if model.previews.isEmpty {
            return "点击“生成预览”抽取当前片段的缩略图并查看融合图。"
        }
        if model.selectedPreviewCount == 0 {
            return "请至少勾选一张缩略图用于融合。"
        }
        return "点击“生成预览”查看当前勾选帧的融合图。"
    }

    private func thumbnail(_ preview: FramePreview) -> some View {
        let time = SamplerViewModel.formatTime(preview.time)
        return VStack(alignment: .leading, spacing: 6) {
            Image(decorative: preview.image, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity)
                .frame(height: 118)
                .background(Color.black.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .opacity(preview.isIncludedInComposite ? 1 : 0.55)
                .overlay(alignment: .topTrailing) {
                    Toggle("将 \(time) 的抽帧用于融合", isOn: Binding(
                        get: { preview.isIncludedInComposite },
                        set: { model.setIncludedInComposite($0, for: preview.id) }
                    ))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .controlSize(.large)
                    .fixedSize()
                    .padding(4)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
                    .padding(5)
                    .help("勾选此帧以加入融合图")
                    .disabled(model.isGenerating)
                }

            Text("t = \(time)")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(8)
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var rightPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("融合预览")
                    .font(.headline)
                Spacer()
            }

            if let compositeImage = model.compositeImage {
                Image(decorative: compositeImage, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .frame(height: 270)
                    .background(Color.black.opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
                    .foregroundStyle(.secondary.opacity(0.35))
                    .frame(height: 270)
                    .overlay {
                        Text(compositePlaceholder)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding()
                    }
            }

            HStack {
                Text("抽帧缩略图")
                    .font(.headline)
                Spacer()
                Text("已选 \(model.selectedPreviewCount) / \(model.previews.count) 张")
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 8)

            if model.previews.isEmpty {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
                    .foregroundStyle(.secondary.opacity(0.35))
                    .overlay {
                        Text("按固定时间间隔抽取的单帧会显示在这里。")
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding()
                    }
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 12)], spacing: 12) {
                        ForEach(model.previews) { preview in
                            thumbnail(preview)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(16)
        .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
    }
}

@main
struct VideoFrameSamplerApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .frame(minWidth: 1050, minHeight: 720)
        }
        .windowStyle(.titleBar)
        .commands {
            CommandMenu("AI 接入") {
                Button("复制 Codex 接入命令") {
                    let quoted = "'" + mcpExecutable.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
                    copy("codex mcp add video-frame-sampler -- " + quoted)
                }
                Button("复制 MCP 客户端配置（JSON）") {
                    let config = ["mcpServers": ["video-frame-sampler": ["command": mcpExecutable.path]]]
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
                    if let data = try? encoder.encode(config) { copy(String(decoding: data, as: UTF8.self)) }
                }
            }
        }
    }

    private var mcpExecutable: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/video-frame-sampler-mcp")
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
