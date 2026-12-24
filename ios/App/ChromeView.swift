import MetalKit
import SwiftUI

/// The living metal on a main screen. It only moves while that screen is really showing,
/// because drawing in the background isn't allowed and would waste battery.
struct LiveChrome: View {
    enum Place { case pc, uploads, phones, receiving }
    let place: Place
    var busy = false
    /// Goes up by one for every photo that arrived. Each one falls in as a drop.
    var drops = 0
    /// The photo whose colours the metal takes on.
    var photo: String?

    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visible = false
    @State private var colours: [SIMD4<Float>]?

    var body: some View {
        ChromeView(shape: shape, running: visible && isShowing && phase == .active,
                   speed: reduceMotion ? 0.08 : (busy ? 1.7 : 0.8), drops: reduceMotion ? 0 : drops, colours: colours)
            .onAppear { visible = true }
            .onDisappear { visible = false }
            .accessibilityHidden(true)
            .allowsHitTesting(false)
            .task(id: photo) {
                guard let photo else { colours = nil; return }
                if let image = await PhotoLibrary.smallImage(photo), !Task.isCancelled { colours = PhotoColours.stops(image) }
            }
    }

    private var shape: Float {
        switch place {
        case .pc: 0
        case .uploads: 1
        case .phones, .receiving: 2
        }
    }

    private var isShowing: Bool {
        if place == .receiving { return model.receiving }
        guard model.picking == nil, !model.receiving else { return false }
        switch place {
        case .pc: return model.tab == .folders
        case .uploads: return model.tab == .uploads
        default: return model.tab == .phones
        }
    }
}

enum PhotoColours {
    /// Eight colours from the bottom of the photo to the top, made richer because averages come out dull.
    static func stops(_ image: UIImage) -> [SIMD4<Float>]? {
        guard let picture = image.cgImage else { return nil }
        var pixels = [UInt8](repeating: 0, count: 8 * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 8, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(picture, in: CGRect(x: 0, y: 0, width: 1, height: 8))
            return true
        }
        guard drawn else { return nil }
        let depth: [Float] = [0.12, 0.45, 0.85, 1.15, 1.1, 0.9, 0.5, 0.18]
        return (0..<8).map { i in
            let at = (7 - i) * 4 // The first row in memory is the top of the photo.
            let c = SIMD3(Float(pixels[at]), Float(pixels[at + 1]), Float(pixels[at + 2])) / 255
            let grey = SIMD3(repeating: (c.x + c.y + c.z) / 3)
            let rich = (grey + (c - grey) * 1.7) * (0.55 / max(grey.x, 0.3)) * depth[i]
            return SIMD4(rich.clamped(lowerBound: SIMD3(repeating: 0), upperBound: SIMD3(repeating: 1)), 1)
        }
    }
}

private struct ChromeView: UIViewRepresentable {
    let shape: Float
    let running: Bool
    let speed: Float
    let drops: Int
    let colours: [SIMD4<Float>]?

    func makeCoordinator() -> ChromeRenderer { ChromeRenderer(shape: shape, drops: drops) }

    func makeUIView(context: Context) -> ChromeMetalView {
        let view = ChromeMetalView(frame: .zero, device: context.coordinator.device)
        view.autoResizeDrawable = false
        view.enableSetNeedsDisplay = false
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.backgroundColor = .black
        view.isPaused = true // The renderer's own display link decides when to draw.
        view.delegate = context.coordinator
        context.coordinator.attach(view)
        return view
    }

    func updateUIView(_ view: ChromeMetalView, context: Context) {
        let renderer = context.coordinator
        renderer.speed = speed
        renderer.colours = colours
        renderer.arrived(drops)
        renderer.running = running
    }

    static func dismantleUIView(_ view: ChromeMetalView, coordinator: ChromeRenderer) { coordinator.stop() }
}

/// Starts at twice the point size, which looks the same as full resolution here and keeps the iPhone cool.
private final class ChromeMetalView: MTKView {
    var sharpness: CGFloat = 2 { didSet { setNeedsLayout() } }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = CGSize(width: (bounds.width * sharpness).rounded(), height: (bounds.height * sharpness).rounded())
        if size.width > 0, size.height > 0, size != drawableSize { drawableSize = size }
    }
}

@MainActor
private final class ChromeRenderer: NSObject, MTKViewDelegate {
    let device = MTLCreateSystemDefaultDevice()
    var speed: Float = 1
    var colours: [SIMD4<Float>]?
    var running = false {
        didSet {
            guard running != oldValue else { return }
            lastFrame = nil
            link?.isPaused = !running
        }
    }

    private weak var view: ChromeMetalView?
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval?
    private var frameTime: CFTimeInterval = 0
    private var fastest: Float = 0
    /// How long the graphics chip needs for a frame, smoothed.
    private var cost: Double = 0
    private var framesMeasured = 0
    private let shape: Float
    private let queue: MTLCommandQueue?
    private let pipeline: MTLRenderPipelineState?
    private var phase: Float = 0
    private var pace: Float = 1
    private var tint: Float = 0
    private var stops = [SIMD4<Float>](repeating: SIMD4(0.5, 0.5, 0.5, 1), count: 8)
    private var seenDrops: Int
    private var waitingDrops = 0
    /// 1 means no drop is falling.
    private var drop: Float = 1

    init(shape: Float, drops: Int) {
        self.shape = shape
        seenDrops = drops
        queue = device?.makeCommandQueue()
        let library = device?.makeDefaultLibrary()
        let description = MTLRenderPipelineDescriptor()
        description.vertexFunction = library?.makeFunction(name: "chromeCorner")
        description.fragmentFunction = library?.makeFunction(name: "chromeColour")
        description.colorAttachments[0].pixelFormat = .bgra8Unorm
        // Without it the screen simply stays black there, and everything still works.
        pipeline = description.vertexFunction == nil ? nil : try? device?.makeRenderPipelineState(descriptor: description)
        super.init()
    }

    func arrived(_ count: Int) {
        // Small photos can arrive faster than drops fall, so at most two wait their turn.
        if count > seenDrops { waitingDrops = min(2, waitingDrops + count - seenDrops) }
        seenDrops = count
    }

    func attach(_ view: ChromeMetalView) {
        self.view = view
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.isPaused = true
        link.add(to: .main, forMode: .common) // Keeps moving while the list scrolls.
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        // As fast as the screen goes. A hot iPhone gets 60, which still looks smooth.
        let hot = ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        let rate: Float = hot ? 60 : 120
        if rate != fastest {
            fastest = rate
            link.preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: rate, preferred: rate)
        }
        // Moves by when the frame will be seen, not by when it is drawn, so the motion stays even.
        frameTime = link.targetTimestamp
        keepUp(link.targetTimestamp - link.timestamp)
        view?.draw()
    }

    /// Draws a little less finely when a frame takes too long for this screen. Smooth motion matters more here.
    private func keepUp(_ interval: CFTimeInterval) {
        guard framesMeasured >= 20, let view else { return }
        framesMeasured = 0
        if cost > interval * 0.6, view.sharpness > 1.25 { view.sharpness -= 0.25 }
    }

    private func measured(_ seconds: Double) {
        cost = cost == 0 ? seconds : cost * 0.9 + seconds * 0.1
        framesMeasured += 1
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let step = Float(max(0, min(frameTime - (lastFrame ?? frameTime), 0.1)))
        lastFrame = frameTime

        pace += (speed - pace) * min(1, step * 2)
        phase += step * pace
        tint += ((colours == nil ? 0 : 1) - tint) * min(1, step * 1.5)
        if let colours, colours.count == 8 {
            let share = tint < 0.02 ? 1 : min(1, step * 1.5)
            for i in 0..<8 { stops[i] += (colours[i] - stops[i]) * share }
        }
        if drop < 1 { drop = min(1, drop + step / 1.1) }
        if drop >= 1, waitingDrops > 0 { waitingDrops -= 1; drop = 0 }

        guard let pipeline, let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
              let buffer = queue?.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        // Same order as Scene in Chrome.metal.
        let scene = [SIMD4(Float(view.drawableSize.width), Float(view.drawableSize.height), phase, shape), SIMD4(drop, tint, 0, 0)] + stops
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(scene, length: MemoryLayout<SIMD4<Float>>.stride * scene.count, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        buffer.present(drawable)
        buffer.addCompletedHandler { [weak self] done in
            let seconds = done.gpuEndTime - done.gpuStartTime
            Task { @MainActor in self?.measured(seconds) }
        }
        buffer.commit()
    }
}
