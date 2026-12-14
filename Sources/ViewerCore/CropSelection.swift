import Foundation

/// A selection in full-resolution, top-left pixel coordinates.
public enum CropSelection {
    public enum Aspect: Int, CaseIterable {
        case free, square, fourThree, sixteenNine

        fileprivate var units: CGSize? {
            switch self {
            case .free: return nil
            case .square: return CGSize(width: 1, height: 1)
            case .fourThree: return CGSize(width: 4, height: 3)
            case .sixteenNine: return CGSize(width: 16, height: 9)
            }
        }
    }

    public static func rect(from start: CGPoint, to end: CGPoint, within size: CGSize, aspect: Aspect) -> CGRect {
        func clamp(_ point: CGPoint) -> CGPoint {
            CGPoint(x: min(size.width, max(0, point.x.rounded())), y: min(size.height, max(0, point.y.rounded())))
        }
        let start = clamp(start), end = clamp(end)
        var width = abs(end.x - start.x), height = abs(end.y - start.y)
        if let units = aspect.units {
            let count = floor(min(width / units.width, height / units.height))
            width = count * units.width
            height = count * units.height
        }
        return CGRect(x: end.x < start.x ? start.x - width : start.x,
                      y: end.y < start.y ? start.y - height : start.y, width: width, height: height)
    }

    public static func moved(_ rect: CGRect, by delta: CGPoint, within size: CGSize) -> CGRect {
        CGRect(x: min(size.width - rect.width, max(0, rect.minX + delta.x.rounded())),
               y: min(size.height - rect.height, max(0, rect.minY + delta.y.rounded())), width: rect.width, height: rect.height)
    }

    public static func pixels(for normalized: CGRect, in size: CGSize) -> CGRect {
        // Undo floating-point noise from normalizing a pixel-aligned edge.
        func edge(_ fraction: CGFloat, _ length: CGFloat) -> CGFloat {
            let value = fraction * length
            return abs(value - value.rounded()) < 1e-8 ? value.rounded() : value
        }
        let x = floor(edge(normalized.minX, size.width)), y = floor(edge(normalized.minY, size.height))
        return CGRect(x: x, y: y, width: ceil(edge(normalized.maxX, size.width)) - x,
                      height: ceil(edge(normalized.maxY, size.height)) - y).intersection(CGRect(origin: .zero, size: size))
    }
}
