import SwiftUI

struct SubjectExposureEditor: View {
    @ObservedObject var model: SamplerViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("运动主体曝光 S 曲线").font(.headline)
                Spacer()
                Button("预览") { model.generatePreviews() }
                    .disabled(!model.canGeneratePreview)
                Button("完成") { dismiss() }
            }

            ExposureCurveGraph(curve: $model.subjectCurve)
                .frame(height: 155)
            Text("从左到右依次为阴影、中间调和高光。上移圆点提亮，下移压暗。")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                ForEach(SubjectExposureCurve.Point.allCases, id: \.self) { point in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(point.title).font(.caption)
                        TextField(point.title, value: Binding(
                            get: { model.subjectCurve[point] },
                            set: { model.subjectCurve[point] = $0 }
                        ), format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder)
                        .monospacedDigit()
                        .accessibilityLabel("\(point.title)输出亮度")
                    }
                }
            }
            HStack {
                Button("标准 S 曲线") { model.subjectCurve = .standardS }
                Button("还原直线") { model.subjectCurve = .linear }
            }

            Divider()
            HStack {
                Text("背景参考").font(.headline)
                Spacer()
                Text(model.subjectBackgroundTime.map { SamplerViewModel.formatTime($0) } ?? "自动估算")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Text("实心主体和曝光曲线共用这个参考。主体长时间悬停时，可移到一帧空背景，在这里选取。")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button("用当前画面作背景") { model.useCurrentFrameAsBackground() }
                    .disabled(model.duration <= 0)
                Button("恢复自动估算") { model.useAutomaticBackground() }
                    .disabled(model.subjectBackgroundTime == nil)
            }
        }
        .padding(16)
        .frame(width: 350)
        .disabled(model.isGenerating)
    }
}

private struct ExposureCurveGraph: View {
    @Binding var curve: SubjectExposureCurve

    var body: some View {
        GeometryReader { proxy in
            let plot = CGRect(origin: .zero, size: proxy.size).insetBy(dx: 10, dy: 10)
            Canvas { context, _ in
                func position(_ input: Int, _ output: Int) -> CGPoint {
                    CGPoint(x: plot.minX + CGFloat(input) / 255 * plot.width,
                            y: plot.maxY - CGFloat(output) / 255 * plot.height)
                }
                var grid = Path()
                for level in [0, 64, 128, 192, 255] {
                    grid.move(to: position(level, 0))
                    grid.addLine(to: position(level, 255))
                    grid.move(to: position(0, level))
                    grid.addLine(to: position(255, level))
                }
                context.stroke(grid, with: .color(.secondary.opacity(0.22)), lineWidth: 1)

                var diagonal = Path()
                diagonal.move(to: position(0, 0))
                diagonal.addLine(to: position(255, 255))
                context.stroke(diagonal, with: .color(.secondary), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

                var line = Path()
                line.move(to: position(0, 0))
                for (input, output) in curve.lookupTable().enumerated() {
                    line.addLine(to: position(input, Int(output)))
                }
                context.stroke(line, with: .color(.accentColor), lineWidth: 2)
                for point in SubjectExposureCurve.Point.allCases {
                    let p = position(point.rawValue, curve[point])
                    let dot = Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10))
                    context.fill(dot, with: .color(.accentColor))
                    context.stroke(dot, with: .color(.white), lineWidth: 1.5)
                }
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let input = (drag.startLocation.x - plot.minX) / plot.width * 255
                let point = SubjectExposureCurve.Point.allCases.min {
                    abs(CGFloat($0.rawValue) - input) < abs(CGFloat($1.rawValue) - input)
                }!
                let output = (plot.maxY - drag.location.y) / plot.height * 255
                curve[point] = Int(output.rounded())
            })
            .accessibilityHidden(true)
        }
    }
}
