import Foundation
import simd

struct ScanBounds {
    let min: SIMD3<Float>
    let max: SIMD3<Float>
    var center: SIMD3<Float> { (min + max) / 2 }
    var span: SIMD3<Float> { max - min }

    init?(_ points: [SIMD3<Float>]) {
        guard let first = points.first else { return nil }
        var lo = first, hi = first
        for p in points { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        min = lo; max = hi
    }
}

struct PlantarScan: Identifiable {
    let id = UUID()
    let points: [SIMD3<Float>]
    let bounds: ScanBounds
    let submitted: Int
    let accepted: Int
    let rejected: Int

    init?(points: [SIMD3<Float>], submitted: Int, accepted: Int, rejected: Int) {
        guard points.count >= 100, let bounds = ScanBounds(points) else { return nil }
        self.points = points; self.bounds = bounds
        self.submitted = submitted; self.accepted = accepted; self.rejected = rejected
    }

    /// The model's first camera frame is the reference. Upstream camera
    /// orientation matrices may reverse Z for a sensor format. Determine the
    /// single forward direction of the whole scan rather than taking abs(z)
    /// independently, which could mirror invalid geometry into the model.
    static func cameraPointsToPlantar(_ points: [SIMD3<Float>], maxMm: Float) -> [SIMD3<Float>] {
        var positive = 0, negative = 0
        for p in points where p.z.isFinite && abs(p.z) >= 0.045 && abs(p.z) <= (maxMm+10)/1000 {
            if p.z > 0 { positive += 1 } else { negative += 1 }
        }
        let sign: Float = positive >= negative ? 1 : -1
        return points.compactMap { p in
            // Proper rigid rotation: the XZ plane is the camera image plane,
            // and +Y is the distance away from the camera under the foot.
            let q = SIMD3(p.x, sign*p.z, -sign*p.y) * 1000
            guard q.x.isFinite, q.y.isFinite, q.z.isFinite,
                  q.y >= 45, q.y <= maxMm+10, abs(q.x) < 800, abs(q.z) < 800 else { return nil }
            return q
        }
    }
}

/// A tapered, symmetric plantar silhouette. It never warps the actual scan;
/// dimensions are only used to decide which samples to keep.
struct FootMask: Equatable {
    var centerX: Double
    var centerZ: Double
    var width: Double
    var length: Double
    var angle: Double

    // longitudinal coordinate (-1 heel, +1 toe), relative half-width
    private static let profile: [(Double, Double)] = [
        (-1, 0), (-0.94, 0.32), (-0.79, 0.62), (-0.54, 0.72),
        (-0.26, 0.69), (0.05, 0.80), (0.36, 0.99), (0.62, 1.0),
        (0.80, 0.89), (0.94, 0.53), (1, 0)
    ]

    static func initial(_ bounds: ScanBounds) -> Self {
        let xLong = bounds.span.x > bounds.span.z
        let long = xLong ? bounds.span.x : bounds.span.z
        let wide = xLong ? bounds.span.z : bounds.span.x
        return Self(centerX: Double(bounds.center.x), centerZ: Double(bounds.center.z),
                    width: Double(max(20, wide * 1.10)), length: Double(max(40, long * 1.10)),
                    angle: xLong ? 90 : 0)
    }

    func contains(_ point: SIMD3<Float>) -> Bool {
        let x = Double(point.x) - centerX, z = Double(point.z) - centerZ
        let radians = angle * .pi / 180
        let localX = (cos(radians)*x + sin(radians)*z) / max(1, width / 2)
        let localZ = (-sin(radians)*x + cos(radians)*z) / max(1, length / 2)
        guard localZ >= -1, localZ <= 1 else { return false }
        for i in 0..<(Self.profile.count - 1) {
            let a = Self.profile[i], b = Self.profile[i + 1]
            if localZ >= a.0 && localZ <= b.0 {
                let t = (localZ - a.0) / (b.0 - a.0)
                return abs(localX) <= a.1 + (b.1 - a.1) * t
            }
        }
        return false
    }

    func boundary() -> [SIMD2<Float>] {
        let radians = angle * .pi / 180, c = cos(radians), s = sin(radians)
        func vertex(_ station: (Double, Double), _ side: Double) -> SIMD2<Float> {
            let x = station.1 * width / 2 * side, z = station.0 * length / 2
            return SIMD2<Float>(Float(centerX + c*x - s*z), Float(centerZ + s*x + c*z))
        }
        return Self.profile.map { vertex($0, 1) } + Self.profile.reversed().map { vertex($0, -1) }
    }
}

struct CropSettings: Equatable {
    var ceiling: Double
    var maskEnabled = false
    var mask: FootMask

    init(bounds: ScanBounds) {
        ceiling = Double(bounds.max.y) + 1
        mask = .initial(bounds)
    }

    func contains(_ p: SIMD3<Float>) -> Bool {
        Double(p.y) <= ceiling && (!maskEnabled || mask.contains(p))
    }
}

struct SurfaceTriangle {
    let a: Int
    let b: Int
    let c: Int
}

struct SurfaceMesh {
    let vertices: [SIMD3<Float>]
    let triangles: [SurfaceTriangle]
    let spacing: Float

    private struct Cell: Hashable { let x: Int; let z: Int }

    /// Organize the fused surfels into a single measured plantar surface. No
    /// Poisson closure, volume filling, extrapolation or invented hidden geometry.
    /// Vertices retain physical coordinates (mm); the grid only finds neighbors.
    static func build(points: [SIMD3<Float>], crop: CropSettings, spacing: Float) -> Self? {
        guard spacing >= 0.8, spacing <= 3 else { return nil }
        var buckets: [Cell: [SIMD3<Float>]] = [:]
        for p in points where crop.contains(p) {
            let key = Cell(x: Int(floor(p.x / spacing)), z: Int(floor(p.z / spacing)))
            buckets[key, default: []].append(p)
        }

        // Keep the nearest visible layer in each cell. Average only the narrow
        // depth cluster, not a farther chair/table layer at the same XZ position.
        var vertices: [SIMD3<Float>] = []
        var indices: [Cell: Int] = [:]
        let keys = buckets.keys.sorted { $0.z == $1.z ? $0.x < $1.x : $0.z < $1.z }
        for key in keys {
            guard let samples = buckets[key], let front = samples.map(\.y).min() else { continue }
            var sum = SIMD3<Float>.zero
            var n = 0
            for p in samples where p.y <= front + 2.5 { sum += p; n += 1 }
            guard n > 0 else { continue }
            let p = sum / Float(n)
            guard crop.contains(p) else { continue }
            indices[key] = vertices.count
            vertices.append(p)
        }

        let maxEdge = max(4.5, spacing * 3.2)
        let maxJump = max(4.0, spacing * 2.5)
        var triangles: [SurfaceTriangle] = []
        func append(_ ai: Int?, _ bi: Int?, _ ci: Int?) {
            guard let ai, let bi, let ci else { return }
            let a = vertices[ai], b = vertices[bi], c = vertices[ci]
            guard simd_distance(a, b) <= maxEdge, simd_distance(b, c) <= maxEdge,
                  simd_distance(c, a) <= maxEdge,
                  abs(a.y-b.y) <= maxJump, abs(b.y-c.y) <= maxJump, abs(c.y-a.y) <= maxJump,
                  simd_length_squared(simd_cross(b-a, c-a)) > 0.0001 else { return }
            // Winding faces the camera (-Y). Re-evaluate the measured coordinates.
            if simd_cross(b-a, c-a).y > 0 { triangles.append(.init(a: ai, b: ci, c: bi)) }
            else { triangles.append(.init(a: ai, b: bi, c: ci)) }
        }
        // Include quads whose lower-left cell is missing; a 3-corner quad
        // can still form a measured triangle rather than deleting the boundary.
        var quads = Set<Cell>()
        for key in keys {
            quads.insert(key)
            quads.insert(Cell(x: key.x-1, z: key.z))
            quads.insert(Cell(x: key.x, z: key.z-1))
            quads.insert(Cell(x: key.x-1, z: key.z-1))
        }
        for key in quads.sorted(by: { $0.z == $1.z ? $0.x < $1.x : $0.z < $1.z }) {
            let a = indices[key]
            let b = indices[Cell(x: key.x+1, z: key.z)]
            let c = indices[Cell(x: key.x, z: key.z+1)]
            let d = indices[Cell(x: key.x+1, z: key.z+1)]
            if let ai = a, let bi = b, let ci = c, let di = d {
                if simd_distance(vertices[ai], vertices[di]) < simd_distance(vertices[bi], vertices[ci]) {
                    append(a, b, d); append(a, d, c)
                } else { append(a, b, c); append(b, d, c) }
            } else {
                if a == nil { append(b, d, c) }
                else if b == nil { append(a, d, c) }
                else if c == nil { append(a, b, d) }
                else if d == nil { append(a, b, c) }
            }
        }
        guard !triangles.isEmpty else { return nil }

        // Remove isolated tiny fragments while retaining separate substantial toe
        // regions. Never automatically keep only the largest connected component.
        var parent = Array(vertices.indices)
        func root(_ index: Int) -> Int {
            var i = index
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        for t in triangles { let a = root(t.a), b = root(t.b), c = root(t.c); parent[b] = a; parent[c] = a }
        var counts: [Int: Int] = [:]
        for t in triangles { counts[root(t.a), default: 0] += 1 }
        triangles = triangles.filter { counts[root($0.a), default: 0] >= 8 }
        guard !triangles.isEmpty else { return nil }
        return Self(vertices: vertices, triangles: triangles, spacing: spacing)
    }

    func exportSTL() throws -> URL {
        guard !triangles.isEmpty, triangles.count <= Int(UInt32.max) else { throw ExportError.empty }
        var bytes = Data(repeating: 0, count: 80)
        bytes.reserveCapacity(84 + triangles.count * 50)
        func appendUInt(_ value: UInt32) {
            var le = value.littleEndian
            Swift.withUnsafeBytes(of: &le) { bytes.append(contentsOf: $0) }
        }
        appendUInt(UInt32(triangles.count))
        for t in triangles {
            let a = vertices[t.a], b = vertices[t.b], c = vertices[t.c]
            let n = simd_normalize(simd_cross(b-a, c-a))
            for p in [n, a, b, c] {
                appendUInt(p.x.bitPattern); appendUInt(p.y.bitPattern); appendUInt(p.z.bitPattern)
            }
            bytes.append(contentsOf: [UInt8(0), UInt8(0)])
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HHmm"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("foot_scan_\(formatter.string(from: Date())).stl")
        try bytes.write(to: url, options: .atomic)
        return url
    }

    enum ExportError: LocalizedError {
        case empty
        var errorDescription: String? { "Не удалось построить поверхность. Ослабь обрезку или увеличь шаг сетки." }
    }
}
