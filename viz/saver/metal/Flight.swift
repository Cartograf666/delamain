// Taxi routes (METAL-PORT.md, sections 1.6 and 3.7; slice S5): flight.js line for line. One tangent-continuous cubic
// in the city's 2:1 ground metric, planned on departure; frames only sample it. Includes the page's climb and approach
// arcs and `z` in `sample` (52b1022, section 4.4). Double arithmetic in the page's order, `jsHypot` for `Math.hypot`.
// PORTED_FROM viz/assets/gl/flight.js sha256:c5930110c0b03f6f17a739ef7bc7ec2fbf4ad6447626506f54c6b71e4e1bdf7e
import Foundation

/// `Math.min` / `Math.max`: a NaN operand gives NaN (Swift.min/max would return the other operand).
@inline(__always) func jsMin(_ a: Double, _ b: Double) -> Double { a.isNaN || b.isNaN ? .nan : (b < a ? b : a) }
@inline(__always) func jsMax(_ a: Double, _ b: Double) -> Double { a.isNaN || b.isNaN ? .nan : (b > a ? b : a) }
/// `x || fallback` for a number: 0 and NaN are falsy.
@inline(__always) func jsOr(_ x: Double, _ fallback: Double) -> Double { x == 0 || x.isNaN ? fallback : x }

struct FlightSample { var t: Double, s: Double }

/// flight.js `plan`'s result. `climb` / `approach` are arc lengths, 0 when no arc fits.
final class FlightRoute {
    var points: [SIMD2<Double>], samples: [FlightSample], length: Double, altitude: Double, cost: Double
    var from = 0.0, to = 0.0, climb = 0.0, approach = 0.0, duration = 0.0, initialVelocity = 0.0
    init(points: [SIMD2<Double>], samples: [FlightSample], length: Double, altitude: Double, cost: Double) {
        self.points = points; self.samples = samples; self.length = length; self.altitude = altitude; self.cost = cost
    }
}

/// flight.js `sampleFlight`'s result: x, y on the ground, z the height, heading in the metric.
struct FlightPoint { var x, y, z, heading: Double }

enum Flight {
    static let clearance = 4.0, arcs = [0.5, 0.38, 0.28, 0.2, 0.13], arcMax = 170.0, arcMin = 14.0

    static func metric(_ p: SIMD2<Double>) -> SIMD2<Double> { SIMD2(p.x, p.y * 2) }
    static func distance(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { jsHypot(a.x - b.x, a.y - b.y) }
    static func settle(_ t: Double) -> Double { let t = jsMax(0, jsMin(1, t)); return t * t * t * (10 + t * (-15 + 6 * t)) }

    static func cubic(_ p: [SIMD2<Double>], _ t: Double) -> SIMD2<Double> {
        let u = 1 - t, a = p[0], b = p[1], c = p[2], d = p[3]
        return SIMD2(u * u * u * a.x + 3 * u * u * t * b.x + 3 * u * t * t * c.x + t * t * t * d.x,
                     u * u * u * a.y + 3 * u * u * t * b.y + 3 * u * t * t * c.y + t * t * t * d.y)
    }

    static func contains(_ p: SIMD2<Double>, _ polygon: [SIMD2<Double>]) -> Bool {
        var inside = false, j = polygon.count - 1
        for i in 0..<polygon.count {
            let a = polygon[i], b = polygon[j]
            if (a.y > p.y) != (b.y > p.y) && p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }

    static func edgeDistance(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let t = jsMax(0, jsMin(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / jsOr(dx * dx + dy * dy, 1)))
        return jsHypot(p.x - a.x - dx * t, p.y - a.y - dy * t)
    }

    /// `sampleFlight(route, progress)`.
    static func sample(_ route: FlightRoute, _ progress: Double) -> FlightPoint {
        let u = jsMax(0, jsMin(1, progress)), v = jsOr(route.initialVelocity, 0)
        // Zero end velocity/acceleration; preserve departure velocity when rerouted in air.
        let fraction = v * u + (10 - 6 * v) * pow(u, 3) + (-15 + 8 * v) * pow(u, 4) + (6 - 3 * v) * pow(u, 5)
        let s = jsMax(0, jsMin(route.length, fraction * route.length)), L = route.samples
        var lo = 0, hi = L.count - 1
        while hi - lo > 1 { let mid = (lo + hi) >> 1; if L[mid].s < s { lo = mid } else { hi = mid } }
        let t = L[lo].t + (L[hi].t - L[lo].t) * (s - L[lo].s) / jsOr(L[hi].s - L[lo].s, 1)
        let p = cubic(route.points, t), a = route.points[0], b = route.points[1], c = route.points[2], d = route.points[3], q = 1 - t
        let dx = 3 * q * q * (b.x - a.x) + 6 * q * t * (c.x - b.x) + 3 * t * t * (d.x - c.x)
        let dy = 3 * q * q * (b.y - a.y) + 6 * q * t * (c.y - b.y) + 3 * t * t * (d.y - c.y)
        var z = route.altitude
        if route.climb != 0 && s < route.climb { z = route.from + (route.altitude - route.from) * settle(s / route.climb) }
        if route.approach != 0 && route.length - s < route.approach { z = route.to + (route.altitude - route.to) * settle((route.length - s) / route.approach) }
        return FlightPoint(x: p.x, y: p.y / 2, z: z, heading: atan2(dy, dx))
    }
}

/// flight.js `createFlightPlanner(buildings)`: obstacles from roofs and their walls, bucketed on a 64-unit grid.
final class FlightPlanner {
    struct Obstacle { let id: Int, height: Double, polygon: [SIMD2<Double>], bounds: [Double] }
    let cell = 64.0, margin = 12.0
    private(set) var obstacles: [Obstacle] = []
    private var buckets: [SIMD2<Int>: [Int]] = [:]

    init(buildings: [SimBuilding]) {
        func pt(_ a: [Double]) -> SIMD2<Double> { SIMD2(a[0], a[1]) }
        for b in buildings {
            let walls = b.surfaces.filter { $0.kind == "wall" }
            for roof in b.surfaces where roof.kind == "roof" {
                guard let wall = walls.first(where: { w in roof.points.contains { Flight.distance(pt($0), pt(w.points[2])) < 0.03 } }) else { continue }
                let height = wall.points[1][1] - wall.points[2][1]
                let polygon = roof.points.map { Flight.metric(SIMD2($0[0], $0[1] + height)) }
                let xs = polygon.map { $0.x }, ys = polygon.map { $0.y }
                let bounds = [xs.min()! - margin, ys.min()! - margin, xs.max()! + margin, ys.max()! + margin]
                obstacles.append(Obstacle(id: b.id, height: height, polygon: polygon, bounds: bounds))
                for x in Int(floor(bounds[0] / cell))...Int(floor(bounds[2] / cell)) {
                    for y in Int(floor(bounds[1] / cell))...Int(floor(bounds[3] / cell)) { buckets[SIMD2(x, y), default: []].append(obstacles.count - 1) }
                }
            }
        }
    }

    /// `ceiling(p, clearance=margin)`: the tallest obstacle under p (in the metric) or within `clearance` of its edge.
    func ceiling(_ p: SIMD2<Double>, clearance: Double? = nil) -> Double {
        let clearance = clearance ?? margin
        guard p.x.isFinite && p.y.isFinite else { return 0 }   // the page's key is "NaN,NaN": no bucket
        var z = 0.0
        for i in buckets[SIMD2(Int(floor(p.x / cell)), Int(floor(p.y / cell)))] ?? [] {
            let o = obstacles[i]
            if o.height <= z { continue }
            let n = o.polygon.count
            if Flight.contains(p, o.polygon) || (0..<n).contains(where: { Flight.edgeDistance(p, o.polygon[$0], o.polygon[($0 + 1) % n]) <= clearance }) { z = o.height }
        }
        return z
    }

    func canLand(_ p: SIMD2<Double>, _ z: Double) -> Bool { ceiling(Flight.metric(p), clearance: 0) <= z + 0.2 }

    /// `plan(from, to, {height, targetHeight, speed, heading, initialSpeed})`.
    func plan(_ from: SIMD2<Double>, _ to: SIMD2<Double>, height: Double, targetHeight: Double, speed: Double,
              heading: Double? = nil, initialSpeed: Double = 0) -> FlightRoute {
        let a = Flight.metric(from), d = Flight.metric(to), len = jsMax(1, Flight.distance(a, d)), dx = (d.x - a.x) / len, dy = (d.y - a.y) / len
        let baseHeight = jsMax(height, targetHeight) + 24
        // The smaller bend wins unless a taller obstacle makes the other side cheaper.
        var best: FlightRoute?
        for bend in [0.12, -0.12, 0.3, -0.3, 0.55, -0.55, 0] {
            let offset = len * bend
            let b = heading.map { SIMD2(a.x + cos($0) * len / 3, a.y + sin($0) * len / 3) }
                ?? SIMD2(a.x + dx * len / 3 - dy * offset, a.y + dy * len / 3 + dx * offset)
            let c = SIMD2(d.x - dx * len / 3 - dy * offset, d.y - dy * len / 3 + dx * offset), points = [a, b, c, d]
            let count = max(16, Int(ceil((Flight.distance(a, b) + Flight.distance(b, c) + Flight.distance(c, d)) / 4)))
            var samples = [FlightSample(t: 0, s: 0)], prev = Flight.cubic(points, 0), length = 0.0, altitude = jsMax(baseHeight, ceiling(prev) + 18)
            for i in 1...count {
                let t = Double(i) / Double(count), p = Flight.cubic(points, t)
                length += Flight.distance(prev, p); altitude = jsMax(altitude, ceiling(p) + 18); samples.append(FlightSample(t: t, s: length)); prev = p
            }
            let cost = length + (altitude - baseHeight) * 4
            if best == nil || cost < best!.cost { best = FlightRoute(points: points, samples: samples, length: length, altitude: altitude, cost: cost) }
        }
        let r = best!
        // Climb and approach belong to the flight: one arc, not lift, cruise and lift. Each is as long as the buildings under
        // it allow; zero means no arc fits (a taller neighbour at the pad) and the flyer rises or descends in place.
        let heights = r.samples.map { ceiling(Flight.cubic(r.points, $0.t), clearance: Flight.clearance) }
        func fits(_ from: Double, _ to: Double, _ len: Double, up: Bool) -> Bool {
            for (i, q) in r.samples.enumerated() {
                let u = up ? q.s / len : (r.length - q.s) / len
                if !(u >= 1 || from + (to - from) * Flight.settle(u) + 0.2 >= heights[i]) { return false }
            }
            return true
        }
        func arc(_ from: Double, up: Bool) -> Double {
            for k in Flight.arcs { let len = jsMin(r.length * k, Flight.arcMax); if len >= Flight.arcMin && fits(from, r.altitude, len, up: up) { return len } }
            return 0
        }
        r.from = height; r.to = targetHeight; r.climb = arc(height, up: true); r.approach = arc(targetHeight, up: false)
        let vertical = (r.climb != 0 ? r.altitude - height : 0) + (r.approach != 0 ? r.altitude - targetHeight : 0)
        r.duration = jsMax(jsMax(2.4, r.length * 1.5 / speed), vertical * 2 / speed)
        r.initialVelocity = jsMin(1.5, initialSpeed * r.duration / jsMax(1, r.length))
        return r
    }
}
