import CoreGraphics
import Foundation

struct RoutePoint: Equatable, Sendable {
    let latitude: Double
    let longitude: Double
    let date: Date
}

/// In-memory geometry for one workout. Never connect across invalid fixes or
/// long gaps, and never infer workout distance from straight lines on the map.
struct RouteTrace: Sendable {
    let segments: [[RoutePoint]]
    let points: [RoutePoint]
    let projected: [CGPoint]
    let bounds: CGRect

    init(points raw: [RoutePoint], interval: DateInterval) {
        let ordered = raw.filter { $0.date >= interval.start && $0.date <= interval.end }
            .sorted { $0.date < $1.date }
        var parts: [[RoutePoint]] = []
        var previous: RoutePoint?
        var split = true
        for point in ordered {
            // A rejected fix still breaks continuity when its timestamp
            // duplicates a valid reading. Only valid fixes claim a timestamp.
            guard (-90...90).contains(point.latitude), (-180...180).contains(point.longitude) else {
                split = true
                continue
            }
            if point.date == previous?.date { continue }
            if let previous, point.date.timeIntervalSince(previous.date) > 120 { split = true }
            if split { parts.append([]) }
            parts[parts.count - 1].append(point)
            previous = point
            split = false
        }
        segments = parts
        points = parts.flatMap { $0 }

        // Local equirectangular projection. Unwrap successive longitudes to
        // avoid drawing a short date-line crossing around the entire world.
        let metersPerDegree = 6_371_008.8 * Double.pi / 180
        let origin = points.first
        let latitude = origin?.latitude ?? 0
        let eastScale = metersPerDegree * cos(latitude * .pi / 180)
        var lastLongitude = origin?.longitude ?? 0
        var east = 0.0
        var positions: [CGPoint] = []
        positions.reserveCapacity(points.count)
        var box = CGRect.zero
        for point in points {
            var delta = point.longitude - lastLongitude
            if delta > 180 { delta -= 360 }
            if delta < -180 { delta += 360 }
            east += delta * eastScale
            lastLongitude = point.longitude
            let position = CGPoint(x: east, y: (latitude - point.latitude) * metersPerDegree)
            positions.append(position)
            box = box.union(CGRect(origin: position, size: .zero))
        }
        projected = positions
        bounds = box
    }

    /// Drop only visually redundant intermediate vertices. The tolerance stays
    /// below one point at 16× on a 500-point canvas. Preserve the original
    /// indices for the cursor, and always retain both ends of each section.
    func drawingIndices() throws -> [[Int]] {
        let tolerance = max(10, bounds.width, bounds.height) / 8192
        var base = 0
        var result: [[Int]] = []
        for segment in segments {
            try Task.checkCancellation()
            let end = base + segment.count - 1
            var kept = [base]
            var last = projected[base]
            for i in (base + 1)..<(end + 1) {
                let point = projected[i]
                if i == end || hypot(point.x - last.x, point.y - last.y) >= tolerance {
                    kept.append(i)
                    last = point
                }
            }
            result.append(kept)
            base = end + 1
        }
        return result
    }

    /// At 1× every fix fits inside the inset. Higher zoom follows the cursor.
    func transform(size: CGSize, zoom: CGFloat, index: Int) -> CGAffineTransform {
        let width = max(size.width - 64, 1), height = max(size.height - 80, 1)
        let scale = min(width / max(10, bounds.width), height / max(10, bounds.height)) * max(1, zoom)
        let center = zoom > 1 && projected.indices.contains(index)
            ? projected[index] : CGPoint(x: bounds.midX, y: bounds.midY)
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                 tx: size.width / 2 - center.x * scale, ty: size.height / 2 - center.y * scale)
    }
}
