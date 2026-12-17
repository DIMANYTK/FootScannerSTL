import SwiftUI
import UIKit
import simd

private enum Projection: String, CaseIterable {
    case side = "Сбоку YZ"
    case sole = "Подошва XZ"
}

struct CropEditor: View {
    let scan: PlantarScan
    @Environment(\.dismiss) private var dismiss
    @State private var crop: CropSettings
    @State private var projection: Projection = .side
    @State private var spacing: Double = 1.5
    @State private var prepared: SurfaceMesh?
    @State private var preparing = false
    @State private var message: String?
    @State private var share: STLShare?

    init(scan: PlantarScan) {
        self.scan = scan
        _crop = State(initialValue: CropSettings(bounds: scan.bounds))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("\(scan.points.count) точек").font(.headline)
                        Spacer()
                        Text("\(scan.accepted) / \(scan.submitted) кадров").font(.caption.monospacedDigit())
                    }
                    if scan.accepted < 15 {
                        Text("Мало объединённых кадров. Перед использованием проверь форму и размеры; лучше переснять при неподвижной стопе.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    Picker("Проекция", selection: $projection) {
                        ForEach(Projection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)

                    OrthographicScanView(scan: scan, crop: crop, mesh: prepared, projection: projection)
                        .frame(height: 285)
                        .background(Color(red: 0.075, green: 0.085, blue: 0.10), in: RoundedRectangle(cornerRadius: 14))
                    if projection == .side {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Отсекать выше линии Y").font(.headline)
                            Text("Оставь подошву ниже зелёной линии. Всё выше будет удалено.")
                                .font(.caption).foregroundStyle(.secondary)
                            parameter("Высота Y", value: $crop.ceiling,
                                      range: Double(scan.bounds.min.y)...max(Double(scan.bounds.min.y)+1, Double(scan.bounds.max.y)+1),
                                      step: 0.5, suffix: "мм")
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle("Контурная обрезка", isOn: $crop.maskEnabled).tint(.green)
                                .font(.headline)
                            if crop.maskEnabled {
                                Text("Регулируй маску; всё за зелёным контуром будет удалено.")
                                    .font(.caption).foregroundStyle(.secondary)
                                parameter("Ширина", value: $crop.mask.width,
                                          range: 20...max(400, Double(max(scan.bounds.span.x, scan.bounds.span.z))*1.15), suffix: "мм")
                                parameter("Длина", value: $crop.mask.length,
                                          range: 40...max(500, Double(max(scan.bounds.span.x, scan.bounds.span.z))*1.15), suffix: "мм")
                                parameter("Положение X", value: $crop.mask.centerX,
                                          range: (Double(scan.bounds.min.x)-10)...(Double(scan.bounds.max.x)+10), suffix: "мм")
                                parameter("Положение Z", value: $crop.mask.centerZ,
                                          range: (Double(scan.bounds.min.z)-10)...(Double(scan.bounds.max.z)+10), suffix: "мм")
                                parameter("Поворот", value: $crop.mask.angle, range: -180...180, suffix: "°")
                            }
                        }
                    }
                    HStack {
                        Button("Сбросить обрезку") { crop = CropSettings(bounds: scan.bounds) }
                            .font(.callout)
                        Spacer()
                        Text("Оригинал сохранён до выхода").font(.caption2).foregroundStyle(.secondary)
                    }
                    Divider()
                    HStack {
                        Text("Шаг сетки").font(.subheadline)
                        Spacer()
                        Picker("Шаг сетки", selection: $spacing) {
                            Text("1.0 мм").tag(1.0)
                            Text("1.5 мм").tag(1.5)
                            Text("2.0 мм").tag(2.0)
                        }.pickerStyle(.segmented).frame(maxWidth: 240)
                    }
                    Text("Меньший шаг сохраняет больше деталей, но может оставить отверстия. Сетка содержит только измеренную поверхность, не замыкая стопу искусственно.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let message { Text(message).font(.caption).foregroundStyle(.orange) }
                    if let prepared {
                        Text("\(prepared.triangles.count) треугольников · предпросмотр сетки")
                            .font(.subheadline).foregroundStyle(.green)
                        Button { export(prepared) } label: {
                            Label("Экспорт STL", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                        }.buttonStyle(.borderedProminent).tint(.blue).controlSize(.large)
                    } else {
                        Button { prepare() } label: {
                            HStack {
                                if preparing { ProgressView().tint(.white) }
                                Text(preparing ? "Построение…" : "Построить сетку")
                            }.frame(maxWidth: .infinity)
                        }.buttonStyle(.borderedProminent).controlSize(.large).disabled(preparing)
                    }
                }.padding()
            }
            .navigationTitle("Обрезка скана")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
            .disabled(preparing)
            .onChange(of: crop) { _ in invalidateMesh() }
            .onChange(of: spacing) { _ in invalidateMesh() }
            .sheet(item: $share) { item in STLShareSheet(url: item.url) }
        }
    }

    private func parameter(_ name: String, value: Binding<Double>, range: ClosedRange<Double>,
                           step: Double = 1, suffix: String) -> some View {
        VStack(spacing: 2) {
            HStack {
                Text(name).font(.caption)
                Spacer()
                Text(String(format: step < 1 ? "%.1f %@" : "%.0f %@", value.wrappedValue, suffix))
                    .font(.caption.monospacedDigit())
            }
            Slider(value: value, in: range, step: step).tint(.green)
        }
    }

    private func invalidateMesh() { prepared = nil; message = nil }

    private func prepare() {
        let settings = crop, step = Float(spacing), points = scan.points
        preparing = true; message = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let mesh = SurfaceMesh.build(points: points, crop: settings, spacing: step)
            DispatchQueue.main.async {
                preparing = false
                prepared = mesh
                if mesh == nil { message = "Нет связной поверхности. Ослабь обрезку или выбери более крупный шаг." }
            }
        }
    }

    private func export(_ mesh: SurfaceMesh) {
        do { share = STLShare(url: try mesh.exportSTL()) }
        catch { message = error.localizedDescription }
    }
}

private struct OrthographicScanView: View {
    let scan: PlantarScan
    let crop: CropSettings
    let mesh: SurfaceMesh?
    let projection: Projection

    var body: some View {
        Canvas { context, size in
            let b = scan.bounds
            let sole = projection == .sole
            // Same fitted transform for scan, clipping guide and output mesh.
            let horizontal = sole ? b.span.x : b.span.z
            let vertical = sole ? b.span.z : b.span.y
            let scale = min(max(1, size.width-38) / CGFloat(max(1, horizontal)),
                            max(1, size.height-38) / CGFloat(max(1, vertical)))
            let uCenter = sole ? b.center.x : b.center.z
            let vCenter = sole ? b.center.z : b.center.y
            func project(_ u: Float, _ v: Float) -> CGPoint {
                CGPoint(x: size.width/2 + CGFloat(u-uCenter)*scale,
                        y: size.height/2 - CGFloat(v-vCenter)*scale)
            }
            func projected(_ p: SIMD3<Float>) -> CGPoint { sole ? project(p.x, p.z) : project(p.z, p.y) }

            var grid = Path()
            let gridStep = 10 * scale
            if gridStep >= 12 {
                var x: CGFloat = (size.width / 2).truncatingRemainder(dividingBy: gridStep)
                while x < size.width { grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: size.height)); x += gridStep }
                var y: CGFloat = (size.height / 2).truncatingRemainder(dividingBy: gridStep)
                while y < size.height { grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y)); y += gridStep }
            }
            context.stroke(grid, with: .color(.white.opacity(0.055)), lineWidth: 0.5)

            var kept = Path(), removed = Path()
            let sampleStride = max(1, scan.points.count / 24_000)
            for i in Swift.stride(from: 0, to: scan.points.count, by: sampleStride) {
                let p = scan.points[i], q = projected(p)
                let rect = CGRect(x: q.x-0.8, y: q.y-0.8, width: 1.6, height: 1.6)
                if crop.contains(p) { kept.addRect(rect) } else { removed.addRect(rect) }
            }
            context.fill(removed, with: .color(.orange.opacity(0.23)))
            context.fill(kept, with: .color(.white.opacity(mesh == nil ? 0.72 : 0.20)))
            if let mesh {
                // Render the actual triangulation, not an interpolated preview.
                var faces = Path()
                for t in mesh.triangles {
                    faces.move(to: projected(mesh.vertices[t.a])); faces.addLine(to: projected(mesh.vertices[t.b]))
                    faces.addLine(to: projected(mesh.vertices[t.c])); faces.closeSubpath()
                }
                context.fill(faces, with: .color(.cyan.opacity(0.48)))
                context.stroke(faces, with: .color(.white.opacity(0.18)), lineWidth: 0.25)
            }

            if sole, crop.maskEnabled {
                let contour = crop.mask.boundary()
                var outline = Path()
                if let p = contour.first { outline.move(to: project(p.x, p.y)) }
                for p in contour.dropFirst() { outline.addLine(to: project(p.x, p.y)) }
                outline.closeSubpath()
                context.stroke(outline, with: .color(.green), style: StrokeStyle(lineWidth: 2, dash: [7, 3]))
            } else if !sole {
                let y = project(uCenter, Float(crop.ceiling)).y
                var cut = Path(); cut.move(to: CGPoint(x: 8, y: y)); cut.addLine(to: CGPoint(x: size.width-8, y: y))
                context.stroke(cut, with: .color(.green), style: StrokeStyle(lineWidth: 2, dash: [7, 3]))
                context.draw(Text("Y ≤ \(Int(crop.ceiling)) мм").font(.caption2).foregroundColor(.green),
                             at: CGPoint(x: size.width-12, y: min(size.height-15, max(14, y+13))), anchor: .trailing)
            }
            context.draw(Text(sole ? "X →" : "Z →").font(.caption2).foregroundColor(.gray),
                         at: CGPoint(x: size.width-10, y: size.height-10), anchor: .bottomTrailing)
            context.draw(Text(sole ? "Z ↑" : "Y ↑").font(.caption2).foregroundColor(.gray),
                         at: CGPoint(x: 9, y: 9), anchor: .topLeading)
        }
        .accessibilityLabel(projection == .side ? "Ортографический вид сбоку" : "Ортографический вид подошвы")
    }
}

private struct STLShare: Identifiable { let id = UUID(); let url: URL }
private struct STLShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
