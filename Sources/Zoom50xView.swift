import SwiftUI
import AVFoundation
import Photos
import UIKit

struct Zoom50xView: View {
    @StateObject private var camera = CameraZoomModel()
    @State private var showOriginal = false
    @State private var savedAlert = false

    private let zoomPresets: [CGFloat] = [1, 2, 5, 15, 30, 50]

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let raw = camera.rawCapturedImage {
                ZStack {
                    if camera.isProcessingAI {
                        Image(uiImage: raw)
                            .resizable()
                            .scaledToFit()
                            .blur(radius: 6)

                        VStack(spacing: 14) {
                            ProgressView()
                                .scaleEffect(1.5)
                                .tint(.yellow)
                            Text("ИИ гасит шимы и тянет детали...")
                                .font(.headline)
                                .foregroundStyle(.white)
                        }
                        .padding(24)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
                    } else if let finalImg = camera.enhancedImage {
                        Image(uiImage: showOriginal ? raw : finalImg)
                            .resizable()
                            .scaledToFit()
                            .onLongPressGesture(
                                minimumDuration: 0.15,
                                pressing: { pressing in
                                    showOriginal = pressing
                                },
                                perform: {}
                            )
                    }
                }

                VStack {
                    HStack {
                        Text(showOriginal ? "ОРИГИНАЛ (ДО ИИ)" : "AI DE-SHIM ZOOM (\(String(format: "%.0fx", camera.zoom)))")
                            .font(.caption.bold())
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(showOriginal ? Color.gray.opacity(0.8) : Color.yellow, in: Capsule())
                            .foregroundStyle(showOriginal ? .white : .black)
                        Spacer()
                    }
                    .padding()

                    Spacer()

                    if !camera.isProcessingAI {
                        Text("Удерживай фото, чтобы сравнить До / После")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.75))
                            .padding(.bottom, 8)

                        HStack(spacing: 16) {
                            Button {
                                camera.reset()
                            } label: {
                                Label("Переснять", systemImage: "arrow.counterclockwise")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .tint(.white)

                            Button {
                                camera.saveToGallery()
                                savedAlert = true
                            } label: {
                                Label("Сохранить", systemImage: "square.and.arrow.down")
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.yellow)
                            .foregroundStyle(.black)
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 30)
                    }
                }
            } else {
                CameraPreview(session: camera.session)
                    .ignoresSafeArea()
                    .onTapGesture {
                        camera.focusCenter()
                    }

                if camera.zoom >= 10 {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.yellow.opacity(0.6), lineWidth: 1.5)
                        .frame(width: 140, height: 140)
                        .allowsHitTesting(false)
                }

                VStack {
                    HStack {
                        Text("TEMBED ZOOM CAM")
                            .font(.caption.bold())
                            .tracking(1.2)
                            .foregroundStyle(.white.opacity(0.8))
                        Spacer()
                        Text(String(format: "%.1fx", camera.zoom))
                            .font(.headline.monospacedDigit())
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.65), in: Capsule())
                            .foregroundStyle(.yellow)
                    }
                    .padding(.horizontal)
                    .padding(.top, 8)

                    Spacer()

                    HStack(spacing: 8) {
                        ForEach(zoomPresets, id: \.self) { preset in
                            Button {
                                camera.setZoom(preset)
                            } label: {
                                Text("\(Int(preset))x")
                                    .font(.caption.bold())
                                    .frame(width: 40, height: 32)
                                    .background(abs(camera.zoom - preset) < 0.5 ? Color.yellow : Color.black.opacity(0.6), in: Circle())
                                    .foregroundStyle(abs(camera.zoom - preset) < 0.5 ? .black : .white)
                            }
                        }
                    }
                    .padding(.bottom, 8)

                    Slider(value: Binding(
                        get: { camera.zoom },
                        set: { camera.setZoom($0) }
                    ), in: 1.0...50.0)
                    .tint(.yellow)
                    .padding(.horizontal, 24)

                    Button {
                        camera.captureBurst()
                    } label: {
                        ZStack {
                            Circle()
                                .stroke(.white, lineWidth: 4)
                                .frame(width: 78, height: 78)
                            Circle()
                                .fill(.white)
                                .frame(width: 64, height: 64)
                        }
                    }
                    .padding(.vertical, 22)
                }
            }
        }
        .alert("Сохранено в Фото", isPresented: $savedAlert) {
            Button("ОК", role: .cancel) {}
        }
    }
}

@MainActor
final class CameraZoomModel: ObservableObject {
    @Published var zoom: CGFloat = 1.0
    @Published var rawCapturedImage: UIImage?
    @Published var enhancedImage: UIImage?
    @Published var isProcessingAI = false

    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let delegateBridge = PhotoCaptureDelegateBridge()
    private var device: AVCaptureDevice?
    private let sessionQueue = DispatchQueue(label: "tembed.camera.queue")

    private let burstTargetCount = 3
    private var burstFrames: [UIImage] = []
    private var isCapturingBurst = false

    init() {
        delegateBridge.onPhotoFinished = { [weak self] data, error in
            Task { @MainActor in
                self?.handlePhotoData(data: data, error: error)
            }
        }
        configure()
    }

    private func configure() {
        let captureSession = session
        let output = photoOutput
        sessionQueue.async {
            captureSession.beginConfiguration()
            captureSession.sessionPreset = .photo

            guard let cam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: cam),
                  captureSession.canAddInput(input),
                  captureSession.canAddOutput(output) else {
                captureSession.commitConfiguration()
                return
            }

            captureSession.addInput(input)
            captureSession.addOutput(output)
            captureSession.commitConfiguration()
            captureSession.startRunning()

            Task { @MainActor in
                self.device = cam
            }
        }
    }

    func setZoom(_ factor: CGFloat) {
        let clamped = min(max(factor, 1.0), 50.0)
        zoom = clamped
        let activeDevice = device

        sessionQueue.async {
            guard let activeDevice else { return }
            let hwLimit = min(activeDevice.activeFormat.videoMaxZoomFactor, clamped)
            do {
                try activeDevice.lockForConfiguration()
                activeDevice.videoZoomFactor = hwLimit
                activeDevice.unlockForConfiguration()
            } catch {}
        }
    }

    func focusCenter() {
        let activeDevice = device
        sessionQueue.async {
            guard let activeDevice, activeDevice.isFocusPointOfInterestSupported else { return }
            do {
                try activeDevice.lockForConfiguration()
                activeDevice.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5)
                activeDevice.focusMode = .autoFocus
                activeDevice.unlockForConfiguration()
            } catch {}
        }
    }

    func captureBurst() {
        guard !isCapturingBurst else { return }
        isCapturingBurst = true
        burstFrames.removeAll()

        let output = photoOutput
        let bridge = delegateBridge
        let count = burstTargetCount

        sessionQueue.async {
            for _ in 0..<count {
                let settings = AVCapturePhotoSettings()
                output.capturePhoto(with: settings, delegate: bridge)
            }
        }
    }

    func reset() {
        rawCapturedImage = nil
        enhancedImage = nil
        isProcessingAI = false
        isCapturingBurst = false
        burstFrames.removeAll()
    }

    func saveToGallery() {
        guard let img = enhancedImage ?? rawCapturedImage else { return }
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: img)
            }
        }
    }

    private func handlePhotoData(data: Data?, error: Error?) {
        defer { finishIfBurstComplete() }

        guard error == nil,
              let data,
              var img = UIImage(data: data) else {
            return
        }

        img = Self.fixOrientation(img)

        if let activeDevice = device {
            let hwLimit = min(activeDevice.activeFormat.videoMaxZoomFactor, zoom)
            if zoom > hwLimit, let cg = img.cgImage {
                let cropScale = zoom / hwLimit
                let w = CGFloat(cg.width) / cropScale
                let h = CGFloat(cg.height) / cropScale
                let rect = CGRect(
                    x: (CGFloat(cg.width) - w) / 2.0,
                    y: (CGFloat(cg.height) - h) / 2.0,
                    width: w,
                    height: h
                )
                if let cropped = cg.cropping(to: rect) {
                    img = UIImage(cgImage: cropped, scale: img.scale, orientation: .up)
                }
            }
        }

        burstFrames.append(img)
    }

    private func finishIfBurstComplete() {
        guard isCapturingBurst, burstFrames.count >= burstTargetCount else { return }
        let framesCopy = burstFrames
        let currentZoom = zoom
        isCapturingBurst = false
        rawCapturedImage = framesCopy.first
        isProcessingAI = true

        Task {
            let processed = await AIEnhancer.shared.enhance(frames: framesCopy, zoomLevel: currentZoom)
            enhancedImage = processed
            isProcessingAI = false
        }
    }

    private static func fixOrientation(_ image: UIImage) -> UIImage {
        if image.imageOrientation == .up { return image }
        let renderer = UIGraphicsImageRenderer(size: image.size)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }
}

private final class PhotoCaptureDelegateBridge: NSObject, AVCapturePhotoCaptureDelegate {
    var onPhotoFinished: ((Data?, Error?) -> Void)?

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        let data = photo.fileDataRepresentation()
        onPhotoFinished?(data, error)
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.videoPreviewLayer.session = session
        view.videoPreviewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var videoPreviewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
