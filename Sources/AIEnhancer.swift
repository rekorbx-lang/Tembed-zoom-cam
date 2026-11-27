import UIKit
import CoreImage
import CoreImage.CIFilterBuiltins

final class AIEnhancer {
    static let shared = AIEnhancer()
    private let context = CIContext(options: [.useSoftwareRenderer: false])

    // Опционально: укажи endpoint и ключ облачного апскейлера (например, Replicate / Fal.ai / HuggingFace)
    // Если оставить пустым "", работает многокадровое подавление шимов и GPU-реконструкция.
    private let cloudEndpointURL = ""
    private let cloudAPIKey = ""

    func enhance(frames: [UIImage], zoomLevel: CGFloat) async -> UIImage {
        guard let primary = frames.first else { return UIImage() }

        let cleanedLocal = await Task.detached(priority: .userInitiated) {
            let stacked = self.stackBurstFrames(frames)
            return self.deShimAndReconstruct(image: stacked, zoomLevel: zoomLevel)
        }.value

        if !cloudEndpointURL.isEmpty,
           let cloudImg = await runCloudUpscale(image: cleanedLocal) {
            return cloudImg
        }

        return cleanedLocal
    }

    // Склейка серии кадров убирает случайные полосы/шимы и сенсорный шум
    private func stackBurstFrames(_ frames: [UIImage]) -> UIImage {
        guard frames.count > 1, let baseCG = frames[0].cgImage else {
            return frames[0]
        }

        let baseCI = CIImage(cgImage: baseCG)
        let extent = baseCI.extent
        let weight = 1.0 / Double(frames.count)

        var accumCI = baseCI.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: CGFloat(weight), y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: CGFloat(weight), z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, y: CGFloat(weight), w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
        ])

        for frame in frames.dropFirst() {
            guard let cg = frame.cgImage else { continue }
            let layer = CIImage(cgImage: cg)
                .transformed(by: CGAffineTransform(
                    scaleX: extent.width / CGFloat(cg.width),
                    y: extent.height / CGFloat(cg.height)
                ))
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: CGFloat(weight), y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: CGFloat(weight), z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, y: CGFloat(weight), w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0)
                ])

            if let addFilter = CIFilter(name: "CIAdditionCompositing") {
                addFilter.setValue(layer, forKey: kCIInputImageKey)
                addFilter.setValue(accumCI, forKey: kCIInputBackgroundImageKey)
                if let out = addFilter.outputImage {
                    accumCI = out
                }
            }
        }

        guard let outCG = context.createCGImage(accumCI, from: extent) else {
            return frames[0]
        }
        return UIImage(cgImage: outCG, scale: frames[0].scale, orientation: frames[0].imageOrientation)
    }

    // Подавление шимов/полос + плавный апскейл + контролируемая резкость
    private func deShimAndReconstruct(image: UIImage, zoomLevel: CGFloat) -> UIImage {
        guard let cgImage = image.cgImage else { return image }
        var ci = CIImage(cgImage: cgImage)
        let zoomRatio = min(max((zoomLevel - 1.0) / 49.0, 0.0), 1.0)

        // 1. Медианный фильтр гасит резкие шимы, битые пиксели и полосы без размазывания границ как у обычного blur
        if let median = CIFilter(name: "CIMedianFilter") {
            median.setValue(ci, forKey: kCIInputImageKey)
            if let out = median.outputImage {
                // Подмешиваем медианный слой сильнее на высоком зуме, чтобы не съесть мелкие детали
                let blendAmount = 0.25 + (0.45 * zoomRatio)
                ci = blend(foreground: out, background: ci, alpha: blendAmount)
            }
        }

        // 2. Подавление шума и мерцания
        if let denoise = CIFilter(name: "CINoiseReduction") {
            denoise.setValue(ci, forKey: kCIInputImageKey)
            denoise.setValue(0.03 + (0.07 * zoomRatio), forKey: "inputNoiseLevel")
            denoise.setValue(0.35, forKey: "inputSharpness")
            if let out = denoise.outputImage { ci = out }
        }

        // 3. Апскейл через Lanczos до 2048px
        let maxSide = max(ci.extent.width, ci.extent.height)
        if maxSide > 0, maxSide < 2048 {
            let scale = 2048.0 / maxSide
            let lanczos = CIFilter.lanczosScaleTransform()
            lanczos.inputImage = ci
            lanczos.scale = Float(scale)
            lanczos.aspectRatio = 1.0
            if let out = lanczos.outputImage { ci = out }
        }

        // 4. Мягкая резкость без усиления шимов (низкий radius и умеренный sharpness)
        let sharpen = CIFilter.sharpenLuminance()
        sharpen.inputImage = ci
        sharpen.sharpness = Float(0.35 + (0.45 * zoomRatio))
        sharpen.radius = 1.1
        if let out = sharpen.outputImage { ci = out }

        // 5. Выравнивание теней и светов
        if let hs = CIFilter(name: "CIHighlightShadowAdjust") {
            hs.setValue(ci, forKey: kCIInputImageKey)
            hs.setValue(0.2, forKey: "inputShadowAmount")
            hs.setValue(0.85, forKey: "inputHighlightAmount")
            if let out = hs.outputImage { ci = out }
        }

        guard let outCG = context.createCGImage(ci, from: ci.extent) else {
            return image
        }
        return UIImage(cgImage: outCG, scale: image.scale, orientation: image.imageOrientation)
    }

    private func blend(foreground: CIImage, background: CIImage, alpha: CGFloat) -> CIImage {
        let clampedAlpha = min(max(alpha, 0.0), 1.0)
        let alphaFilter = CIFilter.colorMatrix()
        alphaFilter.inputImage = foreground
        alphaFilter.aVector = CIVector(x: 0, y: 0, z: 0, w: clampedAlpha)
        let fgWithAlpha = alphaFilter.outputImage ?? foreground

        let over = CIFilter.sourceOverCompositing()
        over.inputImage = fgWithAlpha
        over.backgroundImage = background
        return over.outputImage ?? background
    }

    private func runCloudUpscale(image: UIImage) async -> UIImage? {
        guard let url = URL(string: cloudEndpointURL),
              let jpegData = image.jpegData(compressionQuality: 0.9) else {
            return nil
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 35
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        if !cloudAPIKey.isEmpty {
            request.setValue("Bearer \(cloudAPIKey)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = jpegData

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let result = UIImage(data: data) {
                return result
            }
        } catch {
            return nil
        }
        return nil
    }
}
