// DelamainLiveView: the bundle's principal class (METAL-PORT.md, section 3.9). The `renderer` key picks the Metal renderer
// or the old Core Animation saver, which lives on as a child view and as the fallback when Metal cannot start.
import AppKit
import IOKit.pwr_mgt
import QuartzCore
import ScreenSaver

enum RendererChoice {
    case legacy, metal
    /// Only an explicit `metal` selects Metal; anything else keeps the old saver.
    static func resolve(_ preference: String?) -> RendererChoice { preference == "metal" ? .metal : .legacy }
}

@objc(DelamainLiveView)
final class DelamainLiveView: ScreenSaverView {
    /// Tests replace this to observe the forwarding without the old saver's network feed.
    static var makeLegacy: (NSRect, Bool) -> ScreenSaverView? = { DelamainSaverView(frame: $0, isPreview: $1) }

    private let prefs = Prefs()
    private let diagnostics: Bool, ignoreOcclusion: Bool, serverURL: URL
    private let runtime = CityRuntime.shared
    private static var made = 0
    private let instance: Int = { DelamainLiveView.made += 1; return DelamainLiveView.made }()

    private(set) var legacy: ScreenSaverView?
    private(set) var renderer: CityRenderer?
    private var pinger: Feed?   // one-shot pings when the fallback engages; the old view keeps its own Feed

    private var running = false
    private var displayAwake: IOPMAssertionID = 0
    private var link: AnyObject?
    private var lastLinkTick = 0.0
    private var observers: [NSObjectProtocol] = []

    override init?(frame: NSRect, isPreview: Bool) {
        diagnostics = prefs.bool("diagnostics") ?? false
        ignoreOcclusion = prefs.bool("ignoreOcclusion") ?? false
        serverURL = prefs.string("server").flatMap(URL.init(string:)) ?? URL(string: "http://127.0.0.1:8765")!
        super.init(frame: frame, isPreview: isPreview)
        animationTimeInterval = 1.0 / 30
        wantsLayer = true
        layer?.backgroundColor = CGColor(red: 6.0 / 255, green: 6.0 / 255, blue: 16.0 / 255, alpha: 1)
        switch RendererChoice.resolve(prefs.string("renderer")) {
        case .legacy: useLegacy(because: nil)
        case .metal: beginMetal()
        }
    }

    required init?(coder: NSCoder) { return nil }

    override var hasConfigureSheet: Bool { false }
    override var configureSheet: NSWindow? { nil }

    // ---- choosing the renderer ----------------------------------------------------------------------------------------
    private func beginMetal() {
        guard let resources = Bundle(for: DelamainLiveView.self).resourceURL else { useLegacy(because: "no bundle resources"); return }
        runtime.prepare(resources: resources, sabotage: prefs.bool("testBreakShader") ?? false) { [weak self] failure in
            guard let self else { return }
            if let failure { self.useLegacy(because: failure) } else { self.attachRenderer() }
        }
    }

    private func attachRenderer() {
        guard legacy == nil, renderer == nil, let device = runtime.device, let queue = runtime.queue, let probe = runtime.probe, let root = layer else { return }
        let r = CityRenderer(instance: instance, runtime: runtime, device: device, queue: queue, probe: probe, diagnostics: diagnostics, isPreview: isPreview, scale: backing)
        r.install(in: root)
        renderer = r
        r.resize(bounds.size, scale: backing)
        if diagnostics {
            runtime.useFeed(Feed(base: serverURL, quietSeconds: nil))
            r.onDumpWritten = { [weak self] path, counter in self?.reportDump(path, counter) }
        }
        if running { start(r) }
    }

    private func useLegacy(because reason: String?) {
        if let r = renderer { stopDriving(r); r.uninstall(); renderer = nil }
        if let reason {
            NSLog("DelamainLive: Metal fallback to legacy: %@", reason)
            if diagnostics { ping("renderer=legacy&fallback=\(encoded(reason))") }
        }
        releaseDisplay()
        guard legacy == nil, let child = DelamainLiveView.makeLegacy(bounds, isPreview) else { return }
        child.autoresizingMask = [.width, .height]
        addSubview(child)
        legacy = child
        if running { child.startAnimation() }
    }

    // ---- lifecycle: the same tricks as the old view, section 3.9 ----------------------------------------------------------
    override func startAnimation() {
        super.startAnimation()
        guard !running else { return }
        running = true
        if let legacy { legacy.startAnimation(); return }
        holdDisplay()
        // legacyScreenSaver may never call stopAnimation on macOS 14+, and old instances keep running: stop on the engine's word
        observers.append(DistributedNotificationCenter.default().addObserver(forName: NSNotification.Name("com.apple.screensaver.willstop"), object: nil, queue: .main) { [weak self] _ in
            self?.halt()
        })
        if let r = renderer { start(r) }
    }

    private func start(_ r: CityRenderer) {
        runtime.attach(r)
        guard #available(macOS 14.0, *), link == nil else { return }
        let dl = displayLink(target: self, selector: #selector(linkTick(_:)))
        dl.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)
        dl.add(to: .main, forMode: .common)
        link = dl
    }

    override func stopAnimation() {
        halt()
        super.stopAnimation()
    }

    private func halt() {
        guard running else { return }
        running = false
        legacy?.stopAnimation()
        observers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        observers.removeAll()
        releaseDisplay()
        if let r = renderer { stopDriving(r) }
    }

    private func stopDriving(_ r: CityRenderer) {
        if #available(macOS 14.0, *) { (link as? CADisplayLink)?.invalidate() }
        link = nil
        runtime.detach(r)
        r.note(visible: false, occlusion: "none")
        r.releaseFrameResources()
    }

    private func holdDisplay() {
        guard !isPreview, displayAwake == 0 else { return }
        IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                    "Delamain Live screen saver" as CFString, &displayAwake)
    }

    private func releaseDisplay() {
        if displayAwake != 0 { IOPMAssertionRelease(displayAwake); displayAwake = 0 }
    }

    deinit { if displayAwake != 0 { IOPMAssertionRelease(displayAwake) } }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { halt() }   // the host dropped the view without stopAnimation: do not keep the display awake
        relayout()
    }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); relayout() }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); relayout() }

    private var backing: CGFloat { window?.backingScaleFactor ?? 2 }
    private func relayout() { renderer?.resize(bounds.size, scale: backing) }

    // ---- the frame ---------------------------------------------------------------------------------------------------------
    @available(macOS 14.0, *)
    @objc private func linkTick(_ l: CADisplayLink) {
        lastLinkTick = nowMs()
        step()
    }

    override func animateOneFrame() {
        // the display link drives frames when it runs; the host's timer is the fallback
        if nowMs() - lastLinkTick > 250 { step() }
    }

    private var occlusionText: String {
        guard let w = window else { return "nowin" }
        return w.occlusionState.contains(.visible) ? "vis" : "hid"
    }

    /// nextDrawable on a view the host has hidden can block the main thread for a second (section 3.1).
    private var drawsFrames: Bool {
        guard running, let w = window, bounds.width > 0, bounds.height > 0 else { return false }
        return ignoreOcclusion || w.occlusionState.contains(.visible)
    }

    private func step() {
        guard running, let r = renderer else { return }
        let visible = drawsFrames
        r.note(visible: visible, occlusion: occlusionText)
        let frame = runtime.advance(to: runtime.nowMs())
        runtime.tickFeed()
        if visible { r.draw(frame, wall: Date().timeIntervalSince1970) }
    }

    // ---- diagnostics ---------------------------------------------------------------------------------------------------------
    private func encoded(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }

    private func ping(_ query: String) {
        if pinger == nil { pinger = Feed(base: serverURL, quietSeconds: nil) }
        pinger?.ping("/state?saver=metal&view=\(instance)&" + query)
    }

    private func reportDump(_ path: String, _ counter: UInt32) {
        ping("renderer=metal&frame=written&path=\(encoded(path))&counter=\(counter)")
    }
}
