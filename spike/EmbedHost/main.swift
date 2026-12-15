import AppKit
import QuartzCore

// Minimal libmpv host: one window, one CAMetalLayer-backed view, mpv drawing
// into that layer through the "maclayer" Vulkan context.
//
// Usage: EmbedHost [--mpv-option=value ...] file [file ...]
//
// Every "--name=value" argument is passed to mpv before initialisation.
// The host reacts to these script messages (send them over mpv's IPC socket,
// e.g. {"command": ["script-message", "spike-resize", "1280", "720"]}):
//   spike-resize <width> <height>   set the content size in points
//   spike-resize-loop on|off        resize continuously
//   spike-report                    print window and layer geometry
//   spike-quit                      shut down

func emit(_ line: String) {
    fputs(line + "\n", stderr)
}

/// The layer mpv renders into. The Vulkan driver configures pixel format,
/// colour space and EDR metadata from the swapchain; this class only makes
/// sure the EDR flag follows the colour space, and logs every change.
final class ViewLayer: CAMetalLayer {
    private let stateLock = NSLock()
    private var requestedEDR = false

    override init() {
        super.init()
        isOpaque = true
        backgroundColor = CGColor(gray: 0, alpha: 1)
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    private var hasHDRColorspace: Bool {
        guard let colorspace else { return false }
        return CGColorSpaceUsesITUR_2100TF(colorspace)
    }

    override var colorspace: CGColorSpace? {
        didSet {
            applyEDR()
            logState("colorspace")
        }
    }

    override var wantsExtendedDynamicRangeContent: Bool {
        get { super.wantsExtendedDynamicRangeContent }
        set {
            stateLock.lock()
            requestedEDR = newValue
            stateLock.unlock()
            applyEDR()
            logState("edr")
        }
    }

    override var pixelFormat: MTLPixelFormat {
        didSet { logState("pixelFormat") }
    }

    override var edrMetadata: CAEDRMetadata? {
        didSet { logState("edrMetadata") }
    }

    private func applyEDR() {
        stateLock.lock()
        let wanted = requestedEDR || hasHDRColorspace
        stateLock.unlock()
        if super.wantsExtendedDynamicRangeContent != wanted {
            super.wantsExtendedDynamicRangeContent = wanted
        }
    }

    private func logState(_ cause: String) {
        let name = colorspace.flatMap { $0.name as String? } ?? "none"
        let metadata = edrMetadata.map { String(describing: $0) } ?? "none"
        let edr = super.wantsExtendedDynamicRangeContent ? "on" : "off"
        emit("layer-state: pixelFormat=\(pixelFormat.rawValue) colorspace=\(name) "
            + "edr=\(edr) edrMetadata=\(metadata) cause=\(cause)")
    }
}

final class VideoView: NSView {
    let videoLayer = ViewLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func makeBackingLayer() -> CALayer {
        videoLayer
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        // The host sets bounds (through AppKit) and contentsScale, nothing else.
        videoLayer.contentsScale = window?.backingScaleFactor ?? 1
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let options: [(String, String)]
    private let files: [String]
    private var mpv: OpaquePointer?
    private var window: NSWindow!
    private var view: VideoView!
    private var resizeTimer: Timer?
    private var resizePhase = 0.0

    init(options: [(String, String)], files: [String]) {
        self.options = options
        self.files = files
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A test host: small, in the bottom right corner, never activated.
        var frame = NSRect(x: 0, y: 0, width: 640, height: 360)
        if let visible = NSScreen.main?.visibleFrame {
            frame.origin = NSPoint(x: visible.maxX - frame.width, y: visible.minY)
        }
        window = NSWindow(contentRect: frame,
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "EmbedHost"
        window.delegate = self
        window.isReleasedWhenClosed = false
        view = VideoView(frame: frame)
        window.contentView = view
        window.orderFront(nil)

        NotificationCenter.default.addObserver(
            self, selector: #selector(screenChanged),
            name: NSWindow.didChangeScreenNotification, object: window)
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)

        startMpv()
    }

    private func set(_ name: String, _ value: String) {
        let status = mpv_set_option_string(mpv, name, value)
        if status < 0 {
            emit("spike: option \(name)=\(value) failed: \(String(cString: mpv_error_string(status)))")
        }
    }

    private func startMpv() {
        mpv = mpv_create()
        guard mpv != nil else {
            emit("spike: mpv_create failed")
            exit(1)
        }

        set("terminal", "yes")
        set("vo", "gpu-next")
        set("gpu-api", "vulkan")
        set("gpu-context", "maclayer")
        for (name, value) in options {
            set(name, value)
        }
        let layer = Unmanaged.passUnretained(view.videoLayer).toOpaque()
        set("wid", String(Int64(Int(bitPattern: layer))))

        let status = mpv_initialize(mpv)
        guard status >= 0 else {
            emit("spike: mpv_initialize failed: \(String(cString: mpv_error_string(status)))")
            exit(1)
        }
        updateDisplayRate()

        mpv_set_wakeup_callback(mpv, { context in
            let delegate = Unmanaged<AppDelegate>.fromOpaque(context!).takeUnretainedValue()
            DispatchQueue.main.async { delegate.drainEvents() }
        }, Unmanaged.passUnretained(self).toOpaque())

        for (index, file) in files.enumerated() {
            command(["loadfile", file, index == 0 ? "replace" : "append"])
        }
    }

    private func command(_ arguments: [String]) {
        var pointers: [UnsafePointer<CChar>?] = arguments.map { UnsafePointer(strdup($0)) }
        pointers.append(nil)
        mpv_command_async(mpv, 0, &pointers)
        for pointer in pointers {
            free(UnsafeMutablePointer(mutating: pointer))
        }
    }

    private func drainEvents() {
        while let mpv, let event = mpv_wait_event(mpv, 0) {
            switch event.pointee.event_id {
            case MPV_EVENT_NONE:
                return
            case MPV_EVENT_SHUTDOWN:
                shutDown()
                return
            case MPV_EVENT_CLIENT_MESSAGE:
                let message = event.pointee.data.assumingMemoryBound(to: mpv_event_client_message.self).pointee
                let arguments = (0..<Int(message.num_args)).map { String(cString: message.args[$0]!) }
                handle(message: arguments)
            default:
                break
            }
        }
    }

    private func handle(message: [String]) {
        switch message.first {
        case "spike-resize":
            if message.count == 3, let width = Double(message[1]), let height = Double(message[2]) {
                window.setContentSize(NSSize(width: width, height: height))
            }
        case "spike-resize-loop":
            setResizeLoop(message.last == "on")
        case "spike-report":
            let bounds = view.videoLayer.bounds.size
            let drawable = view.videoLayer.drawableSize
            emit("spike-report: window=\(window.windowNumber) content=\(Int(view.bounds.width))x\(Int(view.bounds.height)) "
                + "scale=\(view.videoLayer.contentsScale) "
                + "layerBounds=\(Int(bounds.width))x\(Int(bounds.height)) "
                + "drawableSize=\(Int(drawable.width))x\(Int(drawable.height))")
        case "spike-quit":
            shutDown()
        default:
            break
        }
    }

    private func setResizeLoop(_ enabled: Bool) {
        resizeTimer?.invalidate()
        resizeTimer = nil
        guard enabled else { return }
        resizeTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.resizePhase += 0.05
            let factor = 0.5 + 0.5 * sin(self.resizePhase)
            self.window.setContentSize(NSSize(width: (480 + 800 * factor).rounded(),
                                              height: (270 + 450 * factor).rounded()))
        }
    }

    @objc private func screenChanged() {
        updateDisplayRate()
    }

    private func updateDisplayRate() {
        guard let mpv, let screen = window.screen else { return }
        var rate = Double(screen.maximumFramesPerSecond)
        if let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
           let mode = CGDisplayCopyDisplayMode(id), mode.refreshRate > 0 {
            rate = mode.refreshRate
        }
        mpv_set_property_string(mpv, "display-fps-override", String(rate))
    }

    private func shutDown() {
        guard let handle = mpv else { return }
        mpv = nil
        resizeTimer?.invalidate()
        mpv_set_wakeup_callback(handle, nil, nil)
        // The layer stays alive until this returns.
        mpv_terminate_destroy(handle)
        NSApp.terminate(nil)
    }

    func windowWillClose(_ notification: Notification) {
        shutDown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

var options: [(String, String)] = []
var files: [String] = []
for argument in CommandLine.arguments.dropFirst() {
    if argument.hasPrefix("--") {
        let body = argument.dropFirst(2)
        if let separator = body.firstIndex(of: "=") {
            options.append((String(body[..<separator]), String(body[body.index(after: separator)...])))
        } else if body.hasPrefix("no-") {
            options.append((String(body.dropFirst(3)), "no"))
        } else {
            options.append((String(body), "yes"))
        }
    } else {
        files.append(argument)
    }
}
guard !files.isEmpty else {
    emit("usage: EmbedHost [--mpv-option=value ...] file [file ...]")
    exit(2)
}

let application = NSApplication.shared
let delegate = AppDelegate(options: options, files: files)
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
