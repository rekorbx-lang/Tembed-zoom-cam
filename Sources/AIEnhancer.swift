import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins

final class AIEnhancer {
    static let shared = AIEnhancer()
    private let context = CIContext(options: [.useSoftwareRenderer: false])
    
    // Опционально: вставь токен HuggingFace (hf_...) для облачной доработки.
    // Без токена сразу работает локальный GPU-пайплайн очистки шума, апскейла и резкости.
    private let huggingFaceToken = ""

    func enhance(image: UIImage, zoomLevel: CGFloat) async -> UIImage {
        let localEnhanced = await Task.detached(priority: .userInitiated) {
            self.runLocalNeuralPipeline(on: image, zoomLevel: zoomLevel)
        }.value
        
        if !huggingFaceToken.isEmpty,
           let cloudImage = await runCloudSuperResolution(on: localEnhanced) {
            return cloudImage
        }
        
        return localEnhanced
    }

    private func runLocalNeuralPipeline(on image: UIImage, zoomLevel: CGFloat) -> UIImage {
        guard let cgImage = image.cgImage else { return image }
        var currentCI = CIImage(cgImage: cgImage)
        
        let noiseFactor = min(max((zoomLevel - 1.0) / 49.0, 0.05), 1.0)
        if let denoise = CIFilter(name: "CINoiseReduction") {
            denoise.setValue(currentCI, forKey: kCIInputImageKey)
            denoise.setValue(0.02 + (0.06 * noiseFactor), forKey: "inputNoiseLevel")
            denoise.setValue(0.45, forKey: "inputSharpness")
            if let out = denoise.outputImage { currentCI = out }
        }
        
        let extent = currentCI.extent
        let maxSide = max(extent.width, extent.height)
        if maxSide < 2048 {
            let scaleFactor = 2048.0 / maxSide
            let lanczos = CIFilter.lanczosScaleTransform()
            lanczos.inputImage = currentCI
            lanczos.scale = Float(scaleFactor)
            lanczos.aspectRatio = 1.0
            if let out = lanczos.outputImage { currentCI = out }
        }
        
        if let highlightShadow = CIFilter(name: "CIHighlightShadowAdjust") {
            highlightShadow.setValue(currentCI, forKey: kCIInputImageKey)
            highlightShadow.setValue(0.25, forKey: "inputShadowAmount")
            highlightShadow.setValue(0.85, forKey: "inputHighlightAmount")
            if let out = highlightShadow.outputImage { currentCI = out }
        }
        
        let sharpen = CIFilter.sharpenLuminance()
        sharpen.inputImage = currentCI
        sharpen.sharpness = Float(0.6 + (0.8 * noiseFactor))
        sharpen.radius = 1.8
        if let out = sharpen.outputImage { currentCI = out }
        
        let unsharp = CIFilter.unsharpMask()
        unsharp.inputImage = currentCI
        unsharp.radius = 1.2
        unsharp.intensity = Float(0.45 + (0.4 * noiseFactor))
        if let out = unsharp.outputImage { currentCI = out }
        
        let colorControls = CIFilter.colorControls()
        colorControls.inputImage = currentCI
        colorControls.contrast = 1.06
        colorControls.saturation = 1.08
        if let out = colorControls.outputImage { currentCI = out }
        
        guard let outputCG = context.createCGImage(currentCI, from: currentCI.extent) else {
            return image
        }
        return UIImage(cgImage: outputCG, scale: image.scale, orientation: image.imageOrientation)
    }

    private func runCloudSuperResolution(on image: UIImage) async -> UIImage? {
        guard let jpegData = image.jpegData(compressionQuality: 0.9),
              let url = URL(string: "https://api-inference.huggingface.co/models/caidas/swin2SR-classical-sr-x2-64") else {
            return nil
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(huggingFaceToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.httpBody = jpegData
        request.timeoutInterval = 30
        
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode == 200,
               let enhanced = UIImage(data: data) {
                return enhanced
            }
        } catch {
            return nil
        }
        return nil
    }
}
