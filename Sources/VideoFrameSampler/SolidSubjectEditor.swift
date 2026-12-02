import SwiftUI

struct SolidSubjectEditor: View {
    @ObservedObject var model: SamplerViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("主体活动范围").font(.headline)
                Spacer()
                Button("整幅画面") { model.solidOptions.region = SolidSubjectOptions.fullFrame }
                Button("完成") { dismiss() }
            }
            if let frame = model.previews.first {
                Image(decorative: frame.image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .overlay { selectionOverlay }
                    .frame(maxHeight: 260)
                    .accessibilityLabel("拖动以框选主体活动范围")
                Text("在图上拖出包含整段飞行轨迹的矩形。框外使用第一张勾选帧。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                boundary("左", \.minX)
                boundary("右", \.maxX)
                boundary("上", \.minY)
                boundary("下", \.maxY)
            }
            Divider()
            HStack {
                Text("轮廓修补")
                Slider(value: Binding(get: { Double(model.solidOptions.repairRadius) },
                                      set: { model.solidOptions.repairRadius = Int($0.rounded()) }),
                       in: 0...12, step: 1)
                Text("\(model.solidOptions.repairRadius)").monospacedDigit().frame(width: 22)
            }
            Text("调大可补足机身内的小孔。相邻位置的桨尖接触时，调小有助于分开细节。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 480)
    }

    private var selectionOverlay: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let region = model.solidOptions.region
            let box = CGRect(x: region.minX * size.width, y: region.minY * size.height,
                             width: region.width * size.width, height: region.height * size.height)
            ZStack {
                Path { p in p.addRect(CGRect(origin: .zero, size: size)); p.addRect(box) }
                    .fill(.black.opacity(0.45), style: FillStyle(eoFill: true))
                Path { $0.addRect(box.insetBy(dx: 1, dy: 1)) }.stroke(.white, lineWidth: 2)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3).onChanged { drag in
                func unit(_ point: CGPoint) -> CGPoint {
                    CGPoint(x: min(1, max(0, point.x / size.width)), y: min(1, max(0, point.y / size.height)))
                }
                let start = unit(drag.startLocation), end = unit(drag.location)
                let selection = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y).standardized
                if selection.width >= 0.01, selection.height >= 0.01 { model.solidOptions.region = selection }
            })
        }
    }

    private func boundary(_ title: String, _ edge: KeyPath<CGRect, CGFloat>) -> some View {
        let value = Binding<Int>(
            get: { Int((model.solidOptions.region[keyPath: edge] * 100).rounded()) },
            set: { percent in
                let old = model.solidOptions.region
                var left = old.minX, right = old.maxX, top = old.minY, bottom = old.maxY
                let n = min(1, max(0, CGFloat(percent) / 100))
                switch edge {
                case \.minX: left = min(n, right - 0.01)
                case \.maxX: right = max(n, left + 0.01)
                case \.minY: top = min(n, bottom - 0.01)
                default: bottom = max(n, top + 0.01)
                }
                model.solidOptions.region = CGRect(x: left, y: top, width: right - left, height: bottom - top)
            })
        return HStack(spacing: 3) {
            Text(title)
            TextField(title, value: value, format: .number.grouping(.never)).textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.trailing).monospacedDigit()
                .accessibilityLabel(title + "边界百分比")
            Text("%").foregroundStyle(.secondary)
        }
    }
}
