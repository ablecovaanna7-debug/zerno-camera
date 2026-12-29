import CoreImage
import CoreImage.CIFilterBuiltins
import CoreGraphics

/// Colour or black and white.
enum FilmMode: String, Hashable {
    case color
    case bw
}

/// The look of «Зерно», built from Core Image filters only.
///
/// The order of the steps follows the "grd_r" camera of dazz-retro-camera (MIT, see LICENSE-THIRD-PARTY.md):
/// white balance, highlights and shadows, saturation and contrast, tone curve, sharpening, vignette, grain.
/// Their LUT, pictures and sounds are not used. The numbers aim at a clean compact-camera picture:
/// neutral to slightly warm colour, moderate contrast, whites kept, lifted shadows, light grain.
/// Exposure is not part of the look: the camera itself is biased (−1 EV by default), as in a real camera.
enum Look {
    struct Numbers {
        var saturation: Float = 1.06
        var contrast: Float = 1.02
        var highlights: Float = 0.78      // 1 keeps highlights, lower holds back the whites
        var shadows: Float = 0.25         // 0 keeps shadows, higher lifts them
        var curve: [CGPoint] = [          // half of the grd_r tone curve
            CGPoint(x: 0.0, y: 0.0),
            CGPoint(x: 0.25, y: 0.205),
            CGPoint(x: 0.5, y: 0.5),
            CGPoint(x: 0.75, y: 0.795),
            CGPoint(x: 1.0, y: 1.0)
        ]
        var bwContrast: Float = 1.25
        var bwCurve: [CGPoint] = [
            CGPoint(x: 0.0, y: 0.0),
            CGPoint(x: 0.25, y: 0.16),
            CGPoint(x: 0.5, y: 0.5),
            CGPoint(x: 0.75, y: 0.84),
            CGPoint(x: 1.0, y: 1.0)
        ]
        var sharpness: Float = 0.35
        var vignette: Float = 0.25
        var grain: CGFloat = 0.03
    }

    static let numbers = Numbers()

    /// - Parameters:
    ///   - warmth: −3 (colder) … +3 (warmer)
    ///   - seed: moves the grain, so every frame has its own
    static func apply(_ input: CIImage, mode: FilmMode, warmth: Double, seed: CGFloat) -> CIImage {
        let n = numbers
        let extent = input.extent
        var img = input

        // white balance
        let w = CGFloat(warmth)
        let wb = CIFilter.colorMatrix()
        wb.inputImage = img
        wb.rVector = CIVector(x: 1 + 0.03 * w, y: 0, z: 0, w: 0)
        wb.gVector = CIVector(x: 0, y: 1 + 0.005 * w, z: 0, w: 0)
        wb.bVector = CIVector(x: 0, y: 0, z: 1 - 0.035 * w, w: 0)
        wb.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        wb.biasVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        img = wb.outputImage ?? img

        // keep the whites, open up the shadows
        let hs = CIFilter.highlightShadowAdjust()
        hs.inputImage = img
        hs.highlightAmount = n.highlights
        hs.shadowAmount = n.shadows
        img = hs.outputImage ?? img

        // colour and contrast
        let cc = CIFilter.colorControls()
        cc.inputImage = img
        cc.saturation = mode == .bw ? 0 : n.saturation
        cc.contrast = mode == .bw ? n.bwContrast : n.contrast
        cc.brightness = 0
        img = cc.outputImage ?? img

        // tone curve
        let points = mode == .bw ? n.bwCurve : n.curve
        let tc = CIFilter.toneCurve()
        tc.inputImage = img
        tc.point0 = points[0]
        tc.point1 = points[1]
        tc.point2 = points[2]
        tc.point3 = points[3]
        tc.point4 = points[4]
        img = tc.outputImage ?? img

        // crisp, like a small digital compact
        let sh = CIFilter.sharpenLuminance()
        sh.inputImage = img
        sh.sharpness = n.sharpness
        img = sh.outputImage ?? img

        // a light vignette
        let vg = CIFilter.vignette()
        vg.inputImage = img
        vg.intensity = n.vignette
        vg.radius = 2
        img = vg.outputImage ?? img

        // fine grain: grey noise around zero, added on top
        if let noise = CIFilter.randomGenerator().outputImage {
            let a = n.grain
            let gray = CIFilter.colorMatrix()
            gray.inputImage = noise.transformed(by: CGAffineTransform(translationX: seed * 97, y: seed * 61))
            gray.rVector = CIVector(x: a, y: 0, z: 0, w: 0)
            gray.gVector = CIVector(x: a, y: 0, z: 0, w: 0)
            gray.bVector = CIVector(x: a, y: 0, z: 0, w: 0)
            gray.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
            gray.biasVector = CIVector(x: -a / 2, y: -a / 2, z: -a / 2, w: 0)
            if let g = gray.outputImage?.cropped(to: extent) {
                let add = CIFilter.additionCompositing()
                add.inputImage = g
                add.backgroundImage = img
                img = add.outputImage ?? img
            }
        }

        return img.cropped(to: extent)
    }
}
