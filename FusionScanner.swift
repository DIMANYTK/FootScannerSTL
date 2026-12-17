import AVFoundation
import Combine
import Metal
import StandardCyborgFusion
import UIKit
import simd

/// Only one view of the sole is captured. Fusion registers small rigid movements
/// to the first camera frame, not additional viewpoints. No facial APIs are used.
final class FusionScanner: NSObject, ObservableObject, AVCaptureDataOutputSynchronizerDelegate, SCReconstructionManagerDelegate {
    @Published var previewImage: UIImage?
    @Published var ready = false
    @Published var busy = false
    @Published var progress = 0.0
    @Published var status = "Направь TrueDepth на подошву и закрепи телефон."
    @Published var accepted = 0
    @Published var rejected = 0
    @Published var resolution: String?
    @Published var result: PlantarScan?

    private let session = AVCaptureSession()
    private let video = AVCaptureVideoDataOutput()
    private let depth = AVCaptureDepthDataOutput()
    private let queue = DispatchQueue(label: "footscanner.capture", qos: .userInitiated)
    private let processing = DispatchQueue(label: "footscanner.processing", qos: .userInitiated)
    private var synchronizer: AVCaptureDataOutputSynchronizer?
    private var engine: SCReconstructionManager?
    private var didConfigure = false
    // Queue-confined capture state. Published values are set on the main queue.
    private var previewMax: Float = 0.45
    private var captureMax: Float = 0.45
    private var scanID: UUID?
    private var startedAt = 0.0
    private var scanDuration = 5.0
    private var submitted = 0
    private var lastPreviewAt = 0.0
    private var lastProgressAt = 0.0
    private var finishing = false

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: queue.async { self.configure() }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                if granted { self.queue.async { self.configure() } }
                else { self.fail("Разреши доступ к камере в настройках iOS.") }
            }
        default: fail("Разреши доступ к камере в настройках iOS.")
        }
    }

    private func configure() {
        guard !didConfigure else { return }
        guard let device = AVCaptureDevice.default(.builtInTrueDepthCamera, for: .video, position: .front),
              let input = try? AVCaptureDeviceInput(device: device),
              let gpu = MTLCreateSystemDefaultDevice(), let commands = gpu.makeCommandQueue() else {
            fail("TrueDepth или Metal недоступны на этом устройстве.")
            return
        }

        session.beginConfiguration()
        // Let AVFoundation choose a compatible video format, then choose its
        // highest supported depth resolution; color is only for the fusion input.
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        guard session.canAddInput(input) else {
            session.commitConfiguration(); fail("Не удалось подключить TrueDepth."); return
        }
        session.addInput(input)
        guard session.canAddOutput(video), session.canAddOutput(depth) else {
            session.commitConfiguration(); fail("Не удалось подключить синхронные потоки."); return
        }
        session.addOutput(video)
        session.addOutput(depth)
        video.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
        video.alwaysDiscardsLateVideoFrames = true
        depth.alwaysDiscardsLateDepthData = true
        // Use unfiltered depth (NaN for holes). The fusion engine handles noise.
        depth.isFilteringEnabled = false
        depth.connection(with: .depthData)?.isEnabled = true

        let formats = device.activeFormat.supportedDepthDataFormats
        let floatFormats = formats.filter {
            CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_DepthFloat32
            || CMFormatDescriptionGetMediaSubType($0.formatDescription) == kCVPixelFormatType_DepthFloat16
        }
        let best = floatFormats.max { a, b in
            let ad = CMVideoFormatDescriptionGetDimensions(a.formatDescription)
            let bd = CMVideoFormatDescriptionGetDimensions(b.formatDescription)
            let aa = Int(ad.width) * Int(ad.height), ba = Int(bd.width) * Int(bd.height)
            if aa != ba { return aa < ba }
            return CMFormatDescriptionGetMediaSubType(a.formatDescription) == kCVPixelFormatType_DepthFloat16
                && CMFormatDescriptionGetMediaSubType(b.formatDescription) == kCVPixelFormatType_DepthFloat32
        }
        guard let format = best else {
            session.commitConfiguration(); fail("Нет совместимого формата TrueDepth."); return
        }
        do {
            try device.lockForConfiguration()
            device.activeDepthDataFormat = format
            device.unlockForConfiguration()
        } catch {
            session.commitConfiguration(); fail("Не удалось настроить TrueDepth: \(error.localizedDescription)"); return
        }
        let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        let sync = AVCaptureDataOutputSynchronizer(dataOutputs: [video, depth])
        sync.setDelegate(self, queue: queue)
        synchronizer = sync
        session.commitConfiguration()

        let manager = SCReconstructionManager(device: gpu, commandQueue: commands, maxThreadCount: 2)
        manager.delegate = self
        engine = manager
        do {
            try device.lockForConfiguration()
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            device.isSubjectAreaChangeMonitoringEnabled = false
            device.unlockForConfiguration()
        } catch { /* Depth capture still works without mutable focus settings. */ }
        didConfigure = true
        session.startRunning()
        DispatchQueue.main.async {
            self.resolution = "\(dimensions.width)×\(dimensions.height)"
            self.ready = self.session.isRunning
            self.status = self.ready ? "Зафиксируй стопу и не перемещай телефон." : "Камера не запустилась."
        }
    }

    func setPreviewDistance(_ mm: Double) {
        queue.async { self.previewMax = Float(mm / 1000) }
    }

    func capture(seconds: Double, maxDistanceMm: Double) {
        guard ready, !busy else { return }
        busy = true
        progress = 0
        accepted = 0
        rejected = 0
        result = nil
        status = "Накопление кадров с одного ракурса…"
        UIApplication.shared.isIdleTimerDisabled = true
        queue.async {
            guard let manager = self.engine, self.scanID == nil, !self.finishing else {
                self.fail("Движок не готов. Попробуй ещё раз."); return
            }
            let id = UUID()
            self.scanID = id
            self.submitted = 0
            self.scanDuration = max(3, min(12, seconds))
            self.captureMax = Float(maxDistanceMm / 1000)
            self.previewMax = self.captureMax
            self.startedAt = ProcessInfo.processInfo.systemUptime
            self.lastProgressAt = 0
            manager.maxDepth = self.captureMax
            // End at a real deadline even if synchronized frames stop arriving.
            self.queue.asyncAfter(deadline: .now() + self.scanDuration) {
                guard self.scanID == id else { return }
                self.finish()
            }
        }
    }

    func dataOutputSynchronizer(_ synchronizer: AVCaptureDataOutputSynchronizer,
                                didOutput collection: AVCaptureSynchronizedDataCollection) {
        guard let d = collection.synchronizedData(for: depth) as? AVCaptureSynchronizedDepthData,
              let v = collection.synchronizedData(for: video) as? AVCaptureSynchronizedSampleBufferData,
              !d.depthDataWasDropped, !v.sampleBufferWasDropped,
              let color = CMSampleBufferGetImageBuffer(v.sampleBuffer),
              let calibration = d.depthData.cameraCalibrationData else { return }
        let frame = d.depthData.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32)
        let map = frame.depthDataMap
        let now = ProcessInfo.processInfo.systemUptime
        if scanID != nil, !finishing {
            if now - startedAt >= scanDuration { finish(); return }
            // Clip before ICP, so invalid/near/far pixels cannot pull tracking.
            // The input buffer is a separate copy; never mutate capture-owned data.
            if let clipped = Self.clippedDepth(map, minDepth: 0.05, maxDepth: captureMax) {
                engine?.accumulate(depthBuffer: clipped, colorBuffer: color, calibrationData: calibration)
                submitted += 1
            }
            if now - lastProgressAt > 0.15 {
                lastProgressAt = now
                let fraction = min(0.99, (now - startedAt) / scanDuration)
                DispatchQueue.main.async { if self.busy { self.progress = fraction } }
            }
        }
        // A cheap depth-only preview, independent of the model/reconstruction queue.
        if now - lastPreviewAt > 0.12 {
            lastPreviewAt = now
            if let preview = Self.makePreview(map, maxDepth: previewMax) {
                DispatchQueue.main.async { self.previewImage = preview }
            }
        }
    }

    private func finish() {
        guard scanID != nil, !finishing, let manager = engine else { return }
        finishing = true
        scanID = nil
        let inputCount = submitted, maxMm = captureMax * 1000
        DispatchQueue.main.async { self.progress = 1; self.status = "Очистка облака точек…" }
        manager.finalize {
            let stats = manager.currentStatistics
            let cloud = manager.buildPointCloud()  // safe copy only after finalize
            let accepted = Int(stats.succeededCount)
            let rejected = Int(stats.lostTrackingCount + stats.droppedFrameCount)
            self.accepted = accepted
            self.rejected = rejected
            // Reset only after the final, copied point cloud has been obtained.
            manager.reset()
            self.processing.async {
                let points = Self.extractPoints(cloud, maxMm: maxMm)
                let scan = PlantarScan(points: points, submitted: inputCount, accepted: accepted, rejected: rejected)
                self.queue.async { self.finishing = false }
                DispatchQueue.main.async {
                    UIApplication.shared.isIdleTimerDisabled = false
                    self.busy = false
                    guard let scan, accepted >= 3 else {
                        self.status = "Недостаточно совместимых кадров. Зафиксируй стопу и повтори сканирование."
                        return
                    }
                    self.status = "Скан готов: \(scan.points.count) точек."
                    self.result = scan
                }
            }
        }
    }

    func reconstructionManager(_ manager: SCReconstructionManager,
                               didProcessWith metadata: SCAssimilatedFrameMetadata,
                               statistics: SCReconstructionManagerStatistics) {
        guard busy else { return }
        accepted = Int(statistics.succeededCount)
        rejected = Int(statistics.lostTrackingCount + statistics.droppedFrameCount)
        if metadata.result == .failed {
            // Keep a useful partial scan if the engine loses tracking. The editor
            // explicitly reports the actual frame count; a one-frame scan is refused.
            queue.async { self.finish() }
        }
    }

    func reconstructionManager(_ manager: SCReconstructionManager, didEncounterAPIError error: Error) {
        queue.async { self.finish() }
        DispatchQueue.main.async { self.status = "Ошибка Fusion: \(error.localizedDescription)" }
    }

    private func fail(_ message: String) {
        DispatchQueue.main.async {
            self.status = message
            self.busy = false
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private static func clippedDepth(_ source: CVPixelBuffer, minDepth: Float, maxDepth: Float) -> CVPixelBuffer? {
        let width = CVPixelBufferGetWidth(source), height = CVPixelBufferGetHeight(source)
        // The upstream SDK indexes rows as width * sizeof(Float), so do not feed
        // a CoreVideo buffer whose row stride may include hardware padding.
        let rowBytes = width * MemoryLayout<Float>.stride
        guard let packed = malloc(rowBytes * height) else { return nil }
        CVPixelBufferLockBaseAddress(source, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard let src = CVPixelBufferGetBaseAddress(source) else { free(packed); return nil }
        let rs = CVPixelBufferGetBytesPerRow(source)
        for y in 0..<height {
            let s = src.advanced(by: y * rs).assumingMemoryBound(to: Float.self)
            let d = packed.advanced(by: y * rowBytes).assumingMemoryBound(to: Float.self)
            for x in 0..<width {
                let value = s[x]
                d[x] = value.isFinite && value >= minDepth && value <= maxDepth ? value : .nan
            }
        }
        var buffer: CVPixelBuffer?
        let code = CVPixelBufferCreateWithBytes(kCFAllocatorDefault, width, height,
            kCVPixelFormatType_DepthFloat32, packed, rowBytes,
            { _, base in if let base { free(UnsafeMutableRawPointer(mutating: base)) } },
            nil, nil, &buffer)
        if code != kCVReturnSuccess { free(packed); return nil }
        return buffer
    }

    private static func makePreview(_ buffer: CVPixelBuffer, maxDepth: Float) -> UIImage? {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var pixels = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let row = base.advanced(by: y * stride).assumingMemoryBound(to: Float.self)
            for x in 0..<w {
                let z = row[x]
                if z.isFinite, z >= 0.05, z <= maxDepth {
                    let value = (1 - (z - 0.05) / max(0.01, maxDepth - 0.05)) * 220 + 35
                    pixels[y*w+x] = UInt8(clamping: Int(value))
                }
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8,
                                  bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: 0), provider: provider,
                                  decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: image)
    }

    private static func extractPoints(_ cloud: SCPointCloud, maxMm: Float) -> [SIMD3<Float>] {
        let count = cloud.pointCount, stride = SCPointCloud.pointStride(), offset = SCPointCloud.positionOffset()
        let data: Data = cloud.pointsData
        guard count > 0, stride >= offset + 12, data.count / stride >= count else { return [] }
        var result: [SIMD3<Float>] = []
        result.reserveCapacity(count)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for i in 0..<count {
                let at = i * stride + offset
                let x = raw.loadUnaligned(fromByteOffset: at, as: Float.self)
                let y = raw.loadUnaligned(fromByteOffset: at + 4, as: Float.self)
                let z = raw.loadUnaligned(fromByteOffset: at + 8, as: Float.self)
                // Fusion's first-frame camera coordinates: +Z faces the camera.
                // Rotate them into XZ (sole plane), +Y away from the floor/camera.
                let p = SIMD3<Float>(x, -z, y) * 1000
                if p.x.isFinite && p.y.isFinite && p.z.isFinite && p.y >= 45 && p.y <= maxMm + 10
                    && abs(p.x) < 800 && abs(p.z) < 800 { result.append(p) }
            }
        }
        return result
    }
}
