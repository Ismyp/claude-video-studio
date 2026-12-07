import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import Foundation
import Metal

enum GlideDirection: Sendable {
    case none
    case vollToKlein
    case kleinToVoll
}

/// Eine Instruction für einen exakten Zeitbereich auf der AVVideoComposition.
/// Dieselbe Instruction steuert 1:1 die Live-Vorschau im AVPlayer UND den Hardware-Export.
final class StageInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing: Bool = false
    let containsTweening: Bool
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid

    let cameraTrackID: CMPersistentTrackID
    let contentTrackID: CMPersistentTrackID?
    let staticImageURL: URL?
    let zustand: String              // "voll" | "klein" | "randlos" | "fenster" | "voll_karte"
    let glide: GlideDirection
    let cameraBox: KameraBoxSpec
    let buehne: BuehneSpec
    let backgroundURL: URL?
    let renderSize: CGSize
    let zoom: Double
    let isExport: Bool
    let uebergang: String?           // "licht" | "fokus" | "wisch" | "zoom" | nil
    let uebergangDauer: Double       // Standard 0.38 s
    let kameraPosition: String?      // "links" | "rechts" | nil

    init(
        timeRange: CMTimeRange,
        cameraTrackID: CMPersistentTrackID,
        contentTrackID: CMPersistentTrackID?,
        staticImageURL: URL?,
        zustand: String,
        glide: GlideDirection,
        cameraBox: KameraBoxSpec,
        buehne: BuehneSpec,
        backgroundURL: URL?,
        renderSize: CGSize,
        zoom: Double = 1.0,
        isExport: Bool = false,
        uebergang: String? = nil,
        uebergangDauer: Double = 0.38,
        kameraPosition: String? = nil
    ) {
        self.zoom = zoom
        self.isExport = isExport
        self.uebergang = uebergang
        self.uebergangDauer = max(0.05, uebergangDauer)
        self.kameraPosition = kameraPosition
        self.timeRange = timeRange
        self.cameraTrackID = cameraTrackID
        self.contentTrackID = contentTrackID
        self.staticImageURL = staticImageURL
        self.zustand = zustand
        self.glide = glide
        self.cameraBox = cameraBox
        self.buehne = buehne
        self.backgroundURL = backgroundURL
        self.renderSize = renderSize
        let hasTransition = (uebergang?.isEmpty == false)
        self.containsTweening = (glide != .none) || zustand == "voll_karte" || hasTransition

        var ids: [NSValue] = [NSNumber(value: cameraTrackID)]
        if let cid = contentTrackID {
            ids.append(NSNumber(value: cid))
        }
        self.requiredSourceTrackIDs = ids
        super.init()
    }
}

/// GPU-basierter CoreImage/Metal-Compositor für AVFoundation.
/// Rendert 1080p-Frames auf Apple Silicon in ~1–2 ms direkt in CVPixelBuffer (Zero-Copy).
final class StageCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA],
        kCVPixelBufferMetalCompatibilityKey as String: true
    ]

    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferMetalCompatibilityKey as String: true
    ]

    let supportsHDRSourceFrames: Bool = false
    let supportsWideColorSourceFrames: Bool = false

    private let renderQueue = DispatchQueue(label: "com.claudevideostudio.compositor", qos: .userInteractive)
    private let ciContext: CIContext
    private var imageCache: [URL: CIImage] = [:]
    private var maskCache: [String: CIImage] = [:]
    private var lastContentBySeg: [String: CIImage] = [:]
    private let colorSpace = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()

    override init() {
        if let device = MTLCreateSystemDefaultDevice() {
            self.ciContext = CIContext(mtlDevice: device, options: [
                .workingColorSpace: NSNull(),
                .outputColorSpace: NSNull(),
                .cacheIntermediates: false,
                .useSoftwareRenderer: false
            ])
        } else {
            self.ciContext = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
        }
        super.init()
    }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        renderQueue.async { [weak self] in
            guard let self else {
                request.finishCancelledRequest()
                return
            }
            guard let inst = request.videoCompositionInstruction as? StageInstruction else {
                request.finish(with: NSError(domain: "ClaudeVideoStudio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Ungültige Instruction"]))
                return
            }
            guard let outBuf = request.renderContext.newPixelBuffer() else {
                request.finish(with: NSError(domain: "ClaudeVideoStudio", code: 2, userInfo: [NSLocalizedDescriptionKey: "Kein Output-PixelBuffer"]))
                return
            }

            let canvasRect = CGRect(origin: .zero, size: inst.renderSize)

            let camImage: CIImage? = request.sourceFrame(byTrackID: inst.cameraTrackID).map { CIImage(cvPixelBuffer: $0) }
            let contentImage: CIImage? = {
                if let cid = inst.contentTrackID {
                    let segKey = "\(cid)_\(inst.timeRange.start.value)"
                    if let buf = request.sourceFrame(byTrackID: cid) {
                        let img = CIImage(cvPixelBuffer: buf)
                        if self.lastContentBySeg.count > 8 { self.lastContentBySeg.removeAll() }
                        self.lastContentBySeg[segKey] = img
                        return img
                    }
                    if let fallback = self.lastContentBySeg[segKey] {
                        return fallback
                    }
                }
                if let imgURL = inst.staticImageURL {
                    return self.cachedImage(for: imgURL)
                }
                return nil
            }()

            let composed = self.composeFrame(
                inst: inst,
                time: request.compositionTime,
                camera: camImage,
                content: contentImage,
                canvas: canvasRect
            )

            self.ciContext.render(composed, to: outBuf, bounds: canvasRect, colorSpace: self.colorSpace)
            request.finish(withComposedVideoFrame: outBuf)
        }
    }

    private func cachedImage(for url: URL) -> CIImage? {
        if let img = imageCache[url] { return img }
        guard let img = CIImage(contentsOf: url) else { return nil }
        imageCache[url] = img
        return img
    }

    private func roundedRectMask(size: CGSize, radius: CGFloat) -> CIImage {
        let key = "\(Int(size.width))x\(Int(size.height))_r\(Int(radius.rounded()))"
        if let cached = maskCache[key] { return cached }
        let gen = CIFilter.roundedRectangleGenerator()
        gen.extent = CGRect(origin: .zero, size: size)
        gen.radius = Float(max(0, min(radius, min(size.width, size.height) * 0.5)))
        gen.color = CIColor.white
        let img = gen.outputImage ?? CIImage(color: .white).cropped(to: CGRect(origin: .zero, size: size))
        if maskCache.count > 64 { maskCache.removeAll() }
        maskCache[key] = img
        return img
    }

    private func fitImage(_ img: CIImage, into target: CGRect, fill: Bool) -> CIImage {
        let ext = img.extent
        guard ext.width > 0, ext.height > 0 else { return CIImage(color: .black).cropped(to: target) }
        let sx = target.width / ext.width
        let sy = target.height / ext.height
        let s = fill ? max(sx, sy) : min(sx, sy)

        let normalized = img.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
        let scaled: CIImage
        if abs(s - 1.0) > 0.002 {
            let lanczos = CIFilter.lanczosScaleTransform()
            lanczos.inputImage = normalized
            lanczos.scale = Float(s)
            lanczos.aspectRatio = 1.0
            scaled = lanczos.outputImage ?? normalized.transformed(by: CGAffineTransform(scaleX: s, y: s))
        } else {
            scaled = normalized
        }

        let scaledW = ext.width * s
        let scaledH = ext.height * s
        let tx = target.origin.x + (target.width - scaledW) * 0.5
        let ty = target.origin.y + (target.height - scaledH) * 0.5
        return scaled
            .transformed(by: CGAffineTransform(translationX: tx, y: ty))
            .cropped(to: target)
    }

    private func cropCamera(_ cam: CIImage, topLeftCrop: RectSpec, targetRect: CGRect, mirrored: Bool) -> CIImage {
        let ext = cam.extent
        let scaleX = ext.width / 3840.0
        let scaleY = ext.height / 2160.0
        let cw = min(ext.width, CGFloat(topLeftCrop.w) * scaleX)
        let ch = min(ext.height, CGFloat(topLeftCrop.h) * scaleY)
        let cx = max(0, min(ext.width - cw, CGFloat(topLeftCrop.x) * scaleX))
        let cyTop = max(0, min(ext.height - ch, CGFloat(topLeftCrop.y) * scaleY))
        let cyCI = ext.height - cyTop - ch

        var cropped = cam.cropped(to: CGRect(x: ext.origin.x + cx, y: ext.origin.y + cyCI, width: cw, height: ch))
        if mirrored {
            cropped = cropped.transformed(by: CGAffineTransform(scaleX: -1, y: 1)
                .translatedBy(x: -(cropped.extent.origin.x * 2 + cropped.extent.width), y: 0))
        }
        return fitImage(cropped, into: targetRect, fill: true)
    }

    private func applyRoundedMaskAndShadow(image: CIImage, targetRect: CGRect, radius: CGFloat, shadowOpacity: CGFloat = 0.32) -> (shadow: CIImage, masked: CIImage) {
        let localMask = roundedRectMask(size: targetRect.size, radius: radius)
        let positionedMask = localMask.transformed(by: CGAffineTransform(translationX: targetRect.origin.x, y: targetRect.origin.y))

        let clear = CIImage(color: .clear).cropped(to: targetRect)
        let blend = CIFilter.blendWithMask()
        blend.inputImage = image
        blend.backgroundImage = clear
        blend.maskImage = positionedMask
        let masked = blend.outputImage ?? image

        let shadowColor = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: shadowOpacity)).cropped(to: targetRect)
        let sBlend = CIFilter.blendWithMask()
        sBlend.inputImage = shadowColor
        sBlend.backgroundImage = clear
        sBlend.maskImage = positionedMask
        let shadow = (sBlend.outputImage ?? clear)
            .applyingGaussianBlur(sigma: 14)
            .transformed(by: CGAffineTransform(translationX: 0, y: -8))

        return (shadow, masked)
    }

    /// Schlichter neutraler Standard-Hintergrund für Bildschirm-Fenster (kein Gradient-Editor).
    private func composeStageBackground(inst: StageInstruction, content: CIImage?, canvas: CGRect, withWindowFrame: Bool) -> CIImage {
        let neutralDark = CIImage(color: CIColor(red: 0.09, green: 0.10, blue: 0.13, alpha: 1)).cropped(to: canvas)

        guard let content else {
            if let bgURL = inst.backgroundURL, let hg = cachedImage(for: bgURL) {
                return fitImage(hg, into: canvas, fill: true)
            }
            return neutralDark
        }

        if !withWindowFrame {
            return fitImage(content, into: canvas, fill: false).composited(over: neutralDark)
        }

        let baseBg: CIImage
        if let bgURL = inst.backgroundURL, let hg = cachedImage(for: bgURL) {
            baseBg = fitImage(hg, into: canvas, fill: true)
        } else {
            baseBg = neutralDark
        }

        let fr = inst.buehne.fenster_rect
        let fRect = CGRect(x: fr.x, y: canvas.height - fr.y - fr.h, width: fr.w, height: fr.h)
        let fitted = fitImage(content, into: fRect, fill: false)
        let (shadow, masked) = applyRoundedMaskAndShadow(image: fitted, targetRect: fRect, radius: CGFloat(inst.buehne.fenster_radius), shadowOpacity: 0.36)
        return masked.composited(over: shadow.composited(over: baseBg)).cropped(to: canvas)
    }

    private func easeInOutCubic(_ t: Double) -> Double {
        let p = max(0.0, min(1.0, t))
        return p < 0.5 ? 4 * p * p * p : 1 - pow(-2 * p + 2, 3) / 2
    }

    private func easeOutCubic(_ t: Double) -> Double {
        let p = max(0.0, min(1.0, t))
        return 1.0 - pow(1.0 - p, 3.0)
    }

    private func resolvedCameraBoxRect(inst: StageInstruction, canvas: CGRect) -> CGRect {
        let box = inst.cameraBox.ziel
        let isDefaultRight = (box.x + box.w * 0.5) > Double(canvas.width) * 0.5
        let mirroredX = max(0.0, Double(canvas.width) - box.x - box.w)
        let xPos: Double
        switch inst.kameraPosition?.lowercased() {
        case "links":
            xPos = isDefaultRight ? mirroredX : box.x
        case "rechts":
            xPos = isDefaultRight ? box.x : mirroredX
        default:
            xPos = box.x
        }
        return CGRect(x: xPos, y: canvas.height - box.y - box.h, width: box.w, height: box.h)
    }

    private func activeTransition(inst: StageInstruction, time: CMTime) -> (kind: String, t: Double)? {
        guard let raw = inst.uebergang?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else { return nil }
        let dur = max(0.05, inst.uebergangDauer)
        let elapsed = CMTimeGetSeconds(CMTimeSubtract(time, inst.timeRange.start))
        guard elapsed >= 0, elapsed < dur else { return nil }
        return (raw, max(0.0, min(1.0, elapsed / dur)))
    }

    /// 4 native CoreImage/Metal-GPU-Übergänge – 1:1 identisch in Live-Vorschau und Export.
    private func applyTransition(to image: CIImage, kind: String, t: Double, canvas: CGRect) -> CIImage {
        let darkBg = CIImage(color: CIColor(red: 0.05, green: 0.06, blue: 0.08, alpha: 1)).cropped(to: canvas)
        switch kind {
        case "licht":
            let peak: Double
            if t <= 0.35 {
                peak = sin((t / 0.35) * .pi * 0.5)
            } else {
                let inv = 1.0 - (t - 0.35) / 0.65
                peak = inv * inv * (3.0 - 2.0 * inv)
            }
            guard peak > 0.002 else { return image }

            let rad = CIFilter.radialGradient()
            rad.center = CGPoint(x: canvas.width * (0.72 - 0.28 * t), y: canvas.height * (0.64 - 0.10 * t))
            rad.radius0 = Float(canvas.width * 0.08)
            rad.radius1 = Float(canvas.width * 0.78)
            rad.color0 = CIColor(red: 1.0, green: 0.78, blue: 0.40, alpha: CGFloat(0.45 * peak))
            rad.color1 = CIColor(red: 0.96, green: 0.56, blue: 0.18, alpha: 0.0)
            let leak = (rad.outputImage ?? CIImage(color: .clear)).cropped(to: canvas)

            let screen = CIFilter.screenBlendMode()
            screen.inputImage = leak
            screen.backgroundImage = image
            return (screen.outputImage ?? image).cropped(to: canvas)

        case "fokus":
            let ease = easeOutCubic(t)
            let sigma = 14.0 * (1.0 - ease)
            let scale = CGFloat(1.0 + 0.04 * (1.0 - ease))
            let blurred: CIImage = sigma > 0.05
                ? image.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: canvas)
                : image
            let cx = canvas.midX, cy = canvas.midY
            return blurred
                .transformed(by: CGAffineTransform(translationX: -cx, y: -cy))
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .transformed(by: CGAffineTransform(translationX: cx, y: cy))
                .cropped(to: canvas)

        case "wisch":
            let ease = easeOutCubic(t)
            let dx = CGFloat(110.0 * (1.0 - ease))
            let alphaVal = CGFloat(0.18 + 0.82 * ease)
            let shifted = image.transformed(by: CGAffineTransform(translationX: dx, y: 0))
            let alphaFilter = CIFilter.colorMatrix()
            alphaFilter.inputImage = shifted
            alphaFilter.aVector = CIVector(x: 0, y: 0, z: 0, w: alphaVal)
            return (alphaFilter.outputImage ?? shifted).composited(over: darkBg).cropped(to: canvas)

        case "zoom":
            let ease = easeOutCubic(t)
            let scale = CGFloat(0.94 + 0.06 * ease)
            let alphaVal = CGFloat(0.22 + 0.78 * ease)
            let cx = canvas.midX, cy = canvas.midY
            let zoomed = image
                .transformed(by: CGAffineTransform(translationX: -cx, y: -cy))
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .transformed(by: CGAffineTransform(translationX: cx, y: cy))
            let alphaFilter = CIFilter.colorMatrix()
            alphaFilter.inputImage = zoomed
            alphaFilter.aVector = CIVector(x: 0, y: 0, z: 0, w: alphaVal)
            return (alphaFilter.outputImage ?? zoomed).composited(over: darkBg).cropped(to: canvas)

        default:
            return image
        }
    }

    private func composeFrame(inst: StageInstruction, time: CMTime, camera: CIImage?, content: CIImage?, canvas: CGRect) -> CIImage {
        let black = CIImage(color: .black).cropped(to: canvas)
        let trans = activeTransition(inst: inst, time: time)

        // 1. Gleiten VOLLBILD <-> KLEIN
        if inst.glide != .none, let camera {
            let elapsed = CMTimeGetSeconds(CMTimeSubtract(time, inst.timeRange.start))
            let total = max(0.001, CMTimeGetSeconds(inst.timeRange.duration))
            let rawP = easeInOutCubic(elapsed / total)
            let p = (inst.glide == .vollToKlein) ? rawP : (1.0 - rawP)

            var stage = composeStageBackground(inst: inst, content: content, canvas: canvas, withWindowFrame: !inst.buehne.k_szene_ganz)
            if let tr = trans, (tr.kind == "wisch" || tr.kind == "zoom"), content != nil {
                stage = applyTransition(to: stage, kind: tr.kind, t: tr.t, canvas: canvas)
            }

            let boxCI = resolvedCameraBoxRect(inst: inst, canvas: canvas)
            let curRect = CGRect(
                x: (1 - p) * canvas.origin.x + p * boxCI.origin.x,
                y: (1 - p) * canvas.origin.y + p * boxCI.origin.y,
                width: (1 - p) * canvas.width + p * boxCI.width,
                height: (1 - p) * canvas.height + p * boxCI.height
            )
            let qa = inst.cameraBox.quelle_ausschnitt
            let curCrop = RectSpec(
                x: (1 - p) * 0.0 + p * qa.x,
                y: (1 - p) * 0.0 + p * qa.y,
                w: (1 - p) * 3840.0 + p * qa.w,
                h: (1 - p) * 2160.0 + p * qa.h
            )
            let camLayer = cropCamera(camera, topLeftCrop: curCrop, targetRect: curRect, mirrored: inst.cameraBox.gespiegelt)
            let (shadow, masked) = applyRoundedMaskAndShadow(image: camLayer, targetRect: curRect, radius: CGFloat(p * inst.cameraBox.radius), shadowOpacity: CGFloat(0.32 * p))
            let composed = masked.composited(over: shadow.composited(over: stage)).cropped(to: canvas)
            if let tr = trans, (tr.kind == "licht" || tr.kind == "fokus") {
                return applyTransition(to: composed, kind: tr.kind, t: tr.t, canvas: canvas)
            }
            return composed
        }

        // 2. Normale Zustände
        var result: CIImage
        var transitionAppliedToContent = false

        switch inst.zustand {
        case "voll":
            guard let camera else { return black }
            let full = fitImage(camera, into: canvas, fill: true)
            if abs(inst.zoom - 1.0) < 0.001 {
                result = full
            } else {
                let z = CGFloat(inst.zoom)
                let cx = canvas.midX, cy = canvas.midY
                result = full
                    .transformed(by: CGAffineTransform(translationX: -cx, y: -cy))
                    .transformed(by: CGAffineTransform(scaleX: z, y: z))
                    .transformed(by: CGAffineTransform(translationX: cx, y: cy))
                    .cropped(to: canvas)
            }

        case "voll_karte":
            guard let camera else { return black }
            let full = fitImage(camera, into: canvas, fill: true)
            if let content {
                let srcAspect = max(0.5, min(2.4, content.extent.width / max(1.0, content.extent.height)))
                let kw: CGFloat = srcAspect < 1.3 ? 620 : 660
                let kh: CGFloat = min(780, max(371, round(kw / srcAspect)))
                let kx: CGFloat = canvas.width - kw - 44
                let kyTop: CGFloat = srcAspect < 1.3 ? round((canvas.height - kh) / 2.0) : 80
                let elapsed = CMTimeGetSeconds(CMTimeSubtract(time, inst.timeRange.start))
                let p = CGFloat(easeInOutCubic(min(1.0, max(0.0, elapsed / 0.28))))
                let ziel = CGRect(x: kx + (1 - p) * 70, y: canvas.height - kyTop - kh, width: kw, height: kh)
                let card = fitImage(content, into: ziel, fill: true)
                let (shadow, masked) = applyRoundedMaskAndShadow(image: card, targetRect: ziel, radius: 22, shadowOpacity: 0.42)
                let alpha = CIFilter.colorMatrix()
                alpha.inputImage = masked.composited(over: shadow)
                alpha.aVector = CIVector(x: 0, y: 0, z: 0, w: p)
                let layer = (alpha.outputImage ?? masked)
                result = layer.composited(over: full).cropped(to: canvas)
            } else {
                result = full
            }

        case "randlos":
            if let content {
                result = fitImage(content, into: canvas, fill: false).composited(over: black)
            } else {
                result = black
            }

        case "fenster":
            result = composeStageBackground(inst: inst, content: content, canvas: canvas, withWindowFrame: true)

        default: // "klein" (Bild-im-Bild: Inhalt + kleine Kamera-Box)
            var stage = composeStageBackground(inst: inst, content: content, canvas: canvas, withWindowFrame: !inst.buehne.k_szene_ganz)
            if let tr = trans, (tr.kind == "wisch" || tr.kind == "zoom"), content != nil {
                stage = applyTransition(to: stage, kind: tr.kind, t: tr.t, canvas: canvas)
                transitionAppliedToContent = true
            }
            if let camera {
                let boxRect = resolvedCameraBoxRect(inst: inst, canvas: canvas)
                let camCropped = cropCamera(camera, topLeftCrop: inst.cameraBox.quelle_ausschnitt, targetRect: boxRect, mirrored: inst.cameraBox.gespiegelt)
                let (shadow, masked) = applyRoundedMaskAndShadow(image: camCropped, targetRect: boxRect, radius: CGFloat(inst.cameraBox.radius), shadowOpacity: 0.34)
                result = masked.composited(over: shadow.composited(over: stage)).cropped(to: canvas)
            } else {
                result = stage
            }
        }

        if let tr = trans, !transitionAppliedToContent {
            result = applyTransition(to: result, kind: tr.kind, t: tr.t, canvas: canvas)
        }
        return result
    }
}
