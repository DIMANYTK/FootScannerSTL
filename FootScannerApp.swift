import SwiftUI
import UIKit

@main
struct FootScannerApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct ContentView: View {
    @StateObject private var scanner = FusionScanner()
    @State private var countdown = 0
    @State private var duration = 5.0
    @State private var maxDistanceMm = 450.0
    @State private var timer: Timer?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image = scanner.previewImage {
                GeometryReader { geo in
                    Image(uiImage: image)
                        .resizable().scaledToFit()
                        .frame(width: geo.size.height, height: geo.size.width)
                        .rotationEffect(.degrees(90))
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                }
            }
            VStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("FootScanner").font(.headline)
                        Spacer()
                        Text("BETA · НЕ ПРОТЕСТИРОВАНО").font(.caption2.weight(.bold)).foregroundStyle(.orange)
                    }
                    HStack {
                        Text("Макс. глубина")
                        Spacer()
                        Text("\(Int(maxDistanceMm)) мм").monospacedDigit()
                    }
                    Slider(value: $maxDistanceMm, in: 150...500, step: 10)
                        .onChange(of: maxDistanceMm) { scanner.setPreviewDistance($0) }
                    HStack {
                        Text("Накопление")
                        Spacer()
                        Text("\(Int(duration)) с").monospacedDigit()
                    }
                    Slider(value: $duration, in: 3...12, step: 1)
                    if let resolution = scanner.resolution {
                        Text("TrueDepth \(resolution) · StandardCyborgFusion")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .padding().background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                .disabled(scanner.busy || countdown > 0)
                Spacer()
                if countdown > 0 {
                    Text("\(countdown)").font(.system(size: 84, weight: .bold)).foregroundStyle(.yellow)
                } else if scanner.busy {
                    VStack(spacing: 10) {
                        ProgressView(value: scanner.progress).tint(.green)
                        Text(scanner.status).font(.headline)
                        Text("Объединено: \(scanner.accepted) · отклонено: \(scanner.rejected)")
                            .font(.caption).monospacedDigit()
                    }
                    .padding().background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                } else {
                    Text(scanner.status).font(.callout).multilineTextAlignment(.center)
                        .padding(12).background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 12))
                }
                Spacer()
                HStack(spacing: 12) {
                    if countdown > 0 {
                        Button("Отменить", action: cancelCountdown).buttonStyle(.borderedProminent).tint(.gray)
                    } else {
                        Button { startCountdown() } label: { Label("Таймер 5 с", systemImage: "timer") }
                            .buttonStyle(.borderedProminent).tint(.orange)
                        Button { capture() } label: { Label("Сканировать", systemImage: "camera.metering.center.weighted") }
                            .buttonStyle(.borderedProminent).tint(.blue)
                    }
                }
                .controlSize(.large).disabled(!scanner.ready || scanner.busy)
            }
            .padding()
        }
        .preferredColorScheme(.dark)
        .onAppear { scanner.start() }
        .onDisappear { cancelCountdown() }
        .sheet(item: Binding(get: { scanner.result }, set: { scanner.result = $0 })) { result in
            CropEditor(scan: result)
        }
    }

    private func startCountdown() {
        cancelCountdown()
        countdown = 5
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            countdown -= 1
            if countdown <= 0 {
                cancelCountdown()
                capture()
            }
        }
    }

    private func cancelCountdown() {
        timer?.invalidate()
        timer = nil
        countdown = 0
    }

    private func capture() {
        scanner.capture(seconds: duration, maxDistanceMm: maxDistanceMm)
    }
}
