import SwiftUI
import AVFoundation
import Photos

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
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { _ in showOriginal = true }
                                    .onEnded { _ in showOriginal = false }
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

final class CameraZoomModel: NSObject, ObservableObject, AVCapturePhotoCaptureDelegate {
    @Published var zoom: CGFloat = 1.0
    @Published var rawCapturedImage: UIImage?
    @Published var enhancedImage: UIImage?
    @Published var isProcessingAI = false

    let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private var device: AVCaptureDevice?
    private let sessionQueue = DispatchQueue(label: "tembed.camera.queue")

    private var burstTargetCount = 3
    private var burstFrames: [UIImage] = []
    private var isCapturingBurst = false

    override init() {
        super.init()
        configure()
    }

    private func configure() {
        sessionQueue.async {
            self.session.beginConfiguration()
            self.session.sessionPreset = .photo

            guard let cam = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: cam),
                  self.session.canAddInput(input),
                  self.session.canAddOutput(self.photoOutput) else {
                self.session.commitConfiguration()
                return
            }

            self.device = cam
            self.session.addInput(input)
            self.session.addOutput(self.photoOutput)
            self.photoOutput.isHighResolutionCaptureEnabled = true
            self.session.commitConfiguration()
            self.session.startRunning()
        }
    }

    func setZoom(_ factor: CGFloat) {
        let clamped = min(max(factor, 1.0), 50.0)
        DispatchQueue.main.async { self.zoom = clamped }

        sessionQueue.async {
            guard let device = self.device else { return }
            let hwLimit = min(device.activeFormat.videoMaxZoomFactor, clamped)
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = hwLimit
                device.unlockForConfiguration()
            } catch {}
        }
    }

    func focusCenter() {
        sessionQueue.async {
            guard let device = self.device, device.isFocusPointOfInterestSupported else { return }
            do {
                try device.lockForConfiguration()
                device.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5)
                device.focusMode = .autoFocus
                device.unlockForConfiguration()
            } catch {}
        }
    }

    func captureBurst() {
        guard !isCapturingBurst else { return }
        isCapturingBurst = true
        burstFrames.removeAll()

        sessionQueue.async {
            for _ in 0..<self.burstTargetCount {
                let settings = AVCapturePhotoSettings()
                settings.isHighResolutionPhotoEnabled = true
                self.photoOutput.capturePhoto(with: settings, delegate: self)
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
        UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        guard error == nil,
              let data = photo.fileDataRepresentation(),
              var img = UIImage(data: data) else {
            finishIfBurstComplete()
            return
        }

        img = fixOrientation(img)

        if let device = device {
            let hwLimit = min(device.activeFormat.videoMaxZoomFactor, zoom)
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
                    img = UIImage(cgImage: cropped)
                }
            }
        }

        burstFrames.append(img)
        finishIfBurstComplete()
    }

    private func finishIfBurstComplete() {
        guard burstFrames.count >= burstTargetCount || !isCapturingBurst else { return }
        let framesCopy = burstFrames
        let currentZoom = self.zoom
        isCapturingBurst = false

        DispatchQueue.main.async {
            self.rawCapturedImage = framesCopy.first
            self.isProcessingAI = true
        }

        Task {
            let processed = await AIEnhancer.shared.enhance(frames: framesCopy, zoomLevel: currentZoom)
            await MainActor.run {
                self.enhancedImage = processed
                self.isProcessingAI = false
            }
        }
    }

    private func fixOrientation(_ image: UIImage) -> UIImage {
        if image.imageOrientation == .up { return image }
        UIGraphicsBeginImageContextWithOptions(image.size, false, image.scale)
        image.draw(in: CGRect(origin: .zero, size: image.size))
        let normalized = UIGraphicsGetImageFromCurrentImageContext() ?? image
        UIGraphicsEndImageContext()
        return normalized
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
