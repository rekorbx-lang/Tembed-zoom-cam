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

    private let burstTargetCount = 3
    private var burstFrames: [UIImage] = []
    private var isCapturingBurst = false
    private var activeZoomFactor: CGFloat = 1.0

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
            self.session.commitConfiguration()
            self.session.startRunning()
        }
    }

    func setZoom(_ factor: CGFloat) {
        let clamped = min(max(factor, 1.0), 50.0)
        DispatchQueue.main.async { self.zoom = clamped }

        sessionQueue.async {
            self.activeZoomFactor = clamped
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
        sessionQueue.async {
            guard !self.isCapturingBurst else { return }
            self.isCapturingBurst = true
            self.burstFrames.removeAll()

            for _ in 0..<self.burstTargetCount {
                let settings = AVCapturePhotoSettings()
                self.photoOutput.capturePhoto(with: settings, delegate: self)
            }
        }
    }

    func reset() {
        DispatchQueue.main.async {
            self.rawCapturedImage = nil
            self.enhancedImage = nil
            self.isProcessingAI = false
        }
        sessionQueue.async {
            self.isCapturingBurst = false
            self.burstFrames.removeAll()
        }
    }

    func saveToGallery() {
        guard let img = enhancedImage ?? rawCapturedImage else { return }
        UIImageWriteToSavedPhotosAlbum(img, nil, nil, nil)
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        sessionQueue.async {
            defer { self.finishIfBurstComplete() }

            guard error == nil,
                  let data = photo.fileDataRepresentation(),
                  var img = UIImage(data: data) else {
                return
            }

            img = Self.fixOrientation(img)

            if let device = self.device {
                let hwLimit = min(device.activeFormat.videoMaxZoomFactor, self.activeZoomFactor)
                if self.activeZoomFactor > hwLimit, let cg = img.cgImage {
                    let cropScale = self.activeZoomFactor / hwLimit
                    let w = CGFloat(cg.width) / cropScale
                    let h = CGFloat(cg.height) / cropScale
                    let rect = CGRect(
                        x: (CGFloat(cg.width) - w) / 2.0,
                        y
