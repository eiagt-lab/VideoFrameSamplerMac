import Foundation

struct SubjectExposureCurve: Equatable {
    enum Point: Int, CaseIterable {
        case shadows = 64, midtones = 128, highlights = 192

        var title: String {
            switch self {
            case .shadows: return "阴影"
            case .midtones: return "中间调"
            case .highlights: return "高光"
            }
        }
    }

    static let linear = Self()
    static let standardS = Self(shadows: 44, midtones: 128, highlights: 212)
    private var shadows = Point.shadows.rawValue
    private var midtones = Point.midtones.rawValue
    private var highlights = Point.highlights.rawValue

    static func custom(shadows: Int, midtones: Int, highlights: Int) -> Self? {
        guard shadows >= 0, shadows <= midtones, midtones <= highlights, highlights <= 255 else { return nil }
        return Self(shadows: shadows, midtones: midtones, highlights: highlights)
    }

    subscript(point: Point) -> Int {
        get {
            switch point {
            case .shadows: return shadows
            case .midtones: return midtones
            case .highlights: return highlights
            }
        }
        set {
            switch point {
            case .shadows: shadows = min(max(newValue, 0), midtones)
            case .midtones: midtones = min(max(newValue, shadows), highlights)
            case .highlights: highlights = min(max(newValue, midtones), 255)
            }
        }
    }

    // Monotone cubic Hermite interpolation through the three controls and the
    // black and white endpoints. Flat spans have zero tangent at both ends.
    func lookupTable() -> [UInt8] {
        let x = [0] + Point.allCases.map(\.rawValue) + [255]
        let y = [0, shadows, midtones, highlights, 255].map(Double.init)
        let slopes = (0..<4).map { (y[$0 + 1] - y[$0]) / Double(x[$0 + 1] - x[$0]) }
        var tangents = [slopes[0]]
        for i in 1..<4 {
            let a = slopes[i - 1], b = slopes[i]
            tangents.append(a == 0 || b == 0 ? 0 : 2 * a * b / (a + b))
        }
        tangents.append(slopes[3])

        var table = [UInt8](repeating: 0, count: 256)
        for i in slopes.indices {
            let width = Double(x[i + 1] - x[i])
            for input in x[i]...x[i + 1] {
                let t = Double(input - x[i]) / width
                let u = 1 - t
                let output = u * u * (1 + 2 * t) * y[i] + t * t * (3 - 2 * t) * y[i + 1]
                    + width * t * u * (u * tangents[i] - t * tangents[i + 1])
                table[input] = UInt8(clamping: Int(output.rounded()))
            }
        }
        return table
    }
}
