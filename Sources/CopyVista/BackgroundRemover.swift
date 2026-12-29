import CoreImage
import Vision

/// Lifts the main subject out of an image, like "Lift Subject" in Photos. It uses Apple's
/// on-device Vision model (VNGenerateForegroundInstanceMaskRequest), so nothing leaves the Mac.
enum BackgroundRemover {
    /// The image with everything but the subject made transparent, at the same pixel size,
    /// or nil when no subject is found.
    static func remove(_ image: CGImage) -> CGImage? {
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do { try handler.perform([request]) } catch { return nil }
        guard let observation = request.results?.first, !observation.allInstances.isEmpty,
              let buffer = try? observation.generateMaskedImage(ofInstances: observation.allInstances, from: handler,
                                                                croppedToInstancesExtent: false)
        else { return nil }
        let result = CIImage(cvPixelBuffer: buffer)
        return CIContext().createCGImage(result, from: result.extent)
    }
}
