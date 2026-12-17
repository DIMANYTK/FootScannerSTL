import Foundation
import simd

@main
struct SurfaceTests {
    static func main() throws {
        // A near plantar layer and a farther stray layer (a table/stool).
        var points: [SIMD3<Float>] = []
        for z in -30...30 {
            for x in -18...18 {
                let y: Float = 200 + Float(x) * 0.02 + Float(z) * 0.04
                points.append(SIMD3(Float(x), y, Float(z)))
                points.append(SIMD3(Float(x), y + 20, Float(z)))
            }
        }
        guard let scan = PlantarScan(points: points, submitted: 100, accepted: 80, rejected: 20) else {
            fatalError("Synthetic scan missing")
        }
        var crop = CropSettings(bounds: scan.bounds)
        crop.ceiling = 210
        crop.maskEnabled = true
        crop.mask = FootMask(centerX: 0, centerZ: 0, width: 30, length: 60, angle: 0)
        precondition(crop.contains(SIMD3(0, 200, 0)))
        precondition(!crop.contains(SIMD3(0, 220, 0)))
        precondition(!crop.contains(SIMD3(18, 200, 0)))
        guard let mesh = SurfaceMesh.build(points: scan.points, crop: crop, spacing: 1) else {
            fatalError("No triangles")
        }
        precondition(mesh.triangles.count > 100)
        for t in mesh.triangles {
            let a = mesh.vertices[t.a], b = mesh.vertices[t.b], c = mesh.vertices[t.c]
            precondition(crop.contains(a) && crop.contains(b) && crop.contains(c))
            precondition(simd_cross(b-a, c-a).y <= 0)
            precondition(abs(a.y - (200 + a.x*0.02 + a.z*0.04)) < 0.05)
        }
        let url = try mesh.exportSTL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let data = try Data(contentsOf: url)
        precondition(data.count == 84 + 50*mesh.triangles.count)
        let triangleCount = data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self)) }
        precondition(Int(triangleCount) == mesh.triangles.count)
        var empty = crop; empty.ceiling = 150
        precondition(SurfaceMesh.build(points: scan.points, crop: empty, spacing: 1) == nil)
        var rotated = crop.mask; rotated.angle = 90
        precondition(rotated.contains(SIMD3(20, 200, 0)))
        precondition(!rotated.contains(SIMD3(0, 200, 20)))
        print("Surface geometry, mask, front layer, winding, and binary STL tests passed")
    }
}
