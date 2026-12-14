import AppKit
import ViewerCore

final class ImageCanvas: NSView {
    var hasFile: (() -> Bool)?
    var revealFile: (() -> Void)?
    var copyPath: (() -> Void)?
    var trashFile: (() -> Void)?
    override func menu(for event: NSEvent) -> NSMenu? {
        guard image != nil, hasFile?() == true else { return nil }
        let menu = NSMenu()
        for (title, action) in [("Zobrazit ve Finderu", #selector(contextReveal)), ("Kopírovat cestu", #selector(contextCopy)), ("Přesunout do koše…", #selector(contextTrash))] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: ""); item.target = self
        }
        return menu
    }
    @objc private func contextReveal() { revealFile?() }
    @objc private func contextCopy() { copyPath?() }
    @objc private func contextTrash() { trashFile?() }
    var originalImage: NSImage?
    var stopSlideshow: (() -> Bool)?
    private(set) var isComparing = false
    private var displayedImage: NSImage? { isComparing ? originalImage : image }
    func endComparison() { isComparing = false; needsDisplay = true; viewChanged?() }
    override func resignFirstResponder() -> Bool { endComparison(); return super.resignFirstResponder() }
    override func keyUp(with event: NSEvent) {
        if event.charactersIgnoringModifiers?.lowercased() == "b" { endComparison() }
        else { super.keyUp(with: event) }
    }
    var navigate: ((Int) -> Void)?
    var showInfo: (() -> Void)?
    var edit: ((ImageEdit) -> Void)?
    var viewChanged: (() -> Void)?
    var viewportChanged: ((ImageCanvas) -> Void)?
    var image: NSImage? { didSet { needsDisplay = true } }
    var message = "Otevřete obrázek (⌘O) nebo ho vložte (⌘V)" { didSet { needsDisplay = true } }
    private var scrollTotal: CGFloat = 0
    private var lastNavigation: TimeInterval = 0
    private var lastScroll: TimeInterval = 0
    private var zoomScrollGesture = false
    private let preferences = ViewerPreferences()
    private(set) var fitToScreen = true
    private var manualScale: CGFloat = 1
    private var pan = CGPoint.zero
    private(set) var cropping = false
    private var selection: CGRect?
    private let aspectPicker = NSPopUpButton()
    private var movingSelection: CGRect?
    private var dragStart: CGPoint?
    private var panStart = CGPoint.zero

    var displayScale: CGFloat {
        guard let image = displayedImage, image.size.width > 0, image.size.height > 0 else { return 1 }
        return fitToScreen ? fitScale(for: image) : manualScale
    }

    private func fitScale(for image: NSImage) -> CGFloat {
        min(max(1, bounds.width - 24) / image.size.width, max(1, bounds.height - 24) / image.size.height)
    }

    func matchViewport(of other: ImageCanvas) {
        guard let image, let source = other.image else { return }
        fitToScreen = other.fitToScreen
        manualScale = other.displayScale / other.fitScale(for: source) * fitScale(for: image)
        let rect = other.imageRect
        pan = CGPoint(x: (rect.midX - other.bounds.midX) / rect.width * image.size.width * displayScale,
                      y: (rect.midY - other.bounds.midY) / rect.height * image.size.height * displayScale)
        needsDisplay = true
    }

    private var imageRect: CGRect {
        guard let image = displayedImage else { return .zero }
        let size = CGSize(width: image.size.width * displayScale, height: image.size.height * displayScale)
        let maxX = max(0, (size.width - bounds.width + 24) / 2)
        let maxY = max(0, (size.height - bounds.height + 24) / 2)
        return CGRect(x: bounds.midX - size.width / 2 + min(maxX, max(-maxX, pan.x)),
                      y: bounds.midY - size.height / 2 + min(maxY, max(-maxY, pan.y)), width: size.width, height: size.height)
    }

    func setFit(_ enabled: Bool, remember: Bool = true) {
        fitToScreen = enabled
        if remember { preferences.fitImagesToWindow = enabled }
        manualScale = 1
        pan = .zero
        cancelCrop()
        needsDisplay = true
        viewChanged?()
        viewportChanged?(self)
    }

    func zoom(by factor: CGFloat) {
        guard image != nil else { return }
        manualScale = min(16, max(0.02, displayScale * factor))
        fitToScreen = false
        cancelCrop()
        needsDisplay = true
        viewChanged?()
        viewportChanged?(self)
    }

    func actualSize() { setFit(false, remember: false) }
    func resetViewport() {
        // Restore the explicit checkbox preference; temporary zoom is not saved.
        fitToScreen = preferences.fitImagesToWindow
        manualScale = 1
        pan = .zero
        cancelCrop()
        needsDisplay = true
        viewChanged?()
    }

    func beginCrop() {
        guard image != nil else { return }
        aspectPicker.isHidden = false
        cropping = true
        selection = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    func cancelCrop() {
        aspectPicker.isHidden = true
        movingSelection = nil
        cropping = false
        selection = nil
        dragStart = nil
        needsDisplay = true
    }

    func confirmCrop() {
        guard cropping, let selection, !selection.isEmpty, let size = image?.size else { NSSound.beep(); return }
        let normalized = CGRect(x: selection.minX / size.width, y: selection.minY / size.height,
                                width: selection.width / size.width, height: selection.height / size.height)
        cancelCrop()
        edit?(.crop(normalized))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        cancelCrop()
        needsDisplay = true
        viewChanged?()
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        fitToScreen = preferences.fitImagesToWindow
        wantsLayer = true
        layer?.masksToBounds = true
        aspectPicker.addItems(withTitles: ["Volný výřez", "1∶1", "4∶3", "16∶9"])
        aspectPicker.setAccessibilityLabel("Poměr stran výřezu")
        aspectPicker.target = self
        aspectPicker.action = #selector(changeAspect)
        aspectPicker.isHidden = true
        aspectPicker.translatesAutoresizingMaskIntoConstraints = false
        addSubview(aspectPicker)
        NSLayoutConstraint.activate([aspectPicker.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
                                     aspectPicker.topAnchor.constraint(equalTo: topAnchor, constant: 12)])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var acceptsFirstResponder: Bool { true }
    override var wantsDefaultClipping: Bool { true }
    @objc private func changeAspect() {
        selection = nil
        movingSelection = nil
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    private func pixelPoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - imageRect.minX) / displayScale, y: (imageRect.maxY - point.y) / displayScale)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        guard image != nil, imageRect.contains(point) else { return }
        dragStart = point
        panStart = pan
        if cropping {
            movingSelection = selection.flatMap { $0.contains(pixelPoint(point)) ? $0 : nil }
            if movingSelection == nil { selection = nil }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let point = convert(event.locationInWindow, from: nil)
        if cropping, let size = image?.size {
            let startPixel = pixelPoint(start)
            let endPixel = pixelPoint(point)
            if let movingSelection {
                selection = CropSelection.moved(movingSelection, by: CGPoint(x: endPixel.x - startPixel.x, y: endPixel.y - startPixel.y), within: size)
            } else {
                selection = CropSelection.rect(from: startPixel, to: endPixel, within: size,
                                               aspect: CropSelection.Aspect(rawValue: aspectPicker.indexOfSelectedItem) ?? .free)
            }
        } else if !fitToScreen {
            pan = CGPoint(x: panStart.x + point.x - start.x, y: panStart.y + point.y - start.y)
            // Keep stored pan in the same range as the displayed pan.
            let rect = imageRect
            pan = CGPoint(x: rect.midX - bounds.midX, y: rect.midY - bounds.midY)
            viewportChanged?(self)
        }
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) { dragStart = nil }
    override func magnify(with event: NSEvent) { zoom(by: max(0.1, 1 + event.magnification)) }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        // Clip explicitly as well as at the layer boundary. At manual zoom the
        // image can extend outside its viewport, but never over the status bar.
        NSBezierPath(rect: bounds).addClip()
        NSColor(calibratedWhite: 0.075, alpha: 1).setFill()
        bounds.fill()
        guard let image = displayedImage else {
            let title = NSAttributedString(string: message, attributes: [
                .font: NSFont.systemFont(ofSize: 21, weight: .medium), .foregroundColor: NSColor.white
            ])
            let subtitle = NSAttributedString(string: "⌘O otevřít  ·  ← → procházet  ·  F celá obrazovka  ·  I informace", attributes: [
                .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.lightGray
            ])
            title.draw(at: NSPoint(x: max(20, (bounds.width - title.size().width) / 2), y: bounds.midY + 12))
            subtitle.draw(at: NSPoint(x: max(20, (bounds.width - subtitle.size().width) / 2), y: bounds.midY - 22))
            return
        }
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1)
        if isComparing {
            NSAttributedString(string: "Originál · uvolněte B pro návrat", attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white, .backgroundColor: NSColor.black]).draw(at: CGPoint(x: 16, y: bounds.height - 32))
        }
        if cropping {
            if let selection, !selection.isEmpty {
                let drawn = CGRect(x: imageRect.minX + selection.minX * displayScale, y: imageRect.maxY - selection.maxY * displayScale,
                                   width: selection.width * displayScale, height: selection.height * displayScale)
                let shade = NSBezierPath(rect: bounds)
                shade.append(NSBezierPath(rect: drawn))
                shade.windingRule = .evenOdd
                NSColor.black.withAlphaComponent(0.55).setFill()
                shade.fill()
                NSColor.white.setStroke()
                let border = NSBezierPath(rect: drawn)
                border.lineWidth = 1.5
                border.stroke()
            }
            let dimensions = selection.map { "\(Int($0.width)) × \(Int($0.height)) px · " } ?? ""
            let hint = NSAttributedString(string: dimensions + "Tažením vyberte nebo posuňte · Enter potvrdit · Esc zrušit", attributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white,
                .backgroundColor: NSColor.black.withAlphaComponent(0.8)
            ])
            hint.draw(at: CGPoint(x: 16, y: 12))
        }
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else {
            super.keyDown(with: event); return
        }
        if event.charactersIgnoringModifiers?.lowercased() == "b", !cropping, originalImage != nil {
            isComparing = true; needsDisplay = true; viewChanged?(); return
        }
        if isComparing { return }
        if cropping {
            if event.keyCode == 53 { cancelCrop() }
            else if event.keyCode == 36 || event.keyCode == 76 { confirmCrop() }
            return
        }
        switch event.keyCode {
        case 123, 126: navigate?(-1)
        case 124, 125: navigate?(1)
        case 53:
            let exiting = stopSlideshow?() ?? false
            if !exiting, window?.styleMask.contains(.fullScreen) == true { window?.toggleFullScreen(nil) }
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "f": window?.toggleFullScreen(nil)
            case "i": showInfo?()
            case "+", "=": zoom(by: 1.25)
            case "-": zoom(by: 0.8)
            case " ": navigate?(1)
            default: super.keyDown(with: event)
            }
        }
    }

    override func scrollWheel(with event: NSEvent) {
        // Latch the gesture so releasing Command cannot turn its remaining events
        // (or momentum) into navigation to another file.
        if event.phase == .began || event.timestamp - lastScroll > 0.3 {
            zoomScrollGesture = false
        }
        if event.modifierFlags.contains(.command) { zoomScrollGesture = true }
        if zoomScrollGesture {
            lastScroll = event.timestamp
            scrollTotal = 0
            guard event.momentumPhase.isEmpty else { return }
            let delta = event.scrollingDeltaY
            if delta != 0 {
                zoom(by: exp(delta * (event.hasPreciseScrollingDeltas ? 0.008 : 0.12)))
            }
            return
        }
        guard event.momentumPhase.isEmpty else { return }
        let now = event.timestamp
        if now - lastScroll > 0.2 || event.phase == .began { scrollTotal = 0 }
        lastScroll = now
        let delta = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) ? event.scrollingDeltaY : event.scrollingDeltaX
        guard delta != 0, now - lastNavigation > 0.22 else { return }
        scrollTotal += delta
        let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 35 : 1
        if abs(scrollTotal) >= threshold {
            navigate?(scrollTotal < 0 ? 1 : -1)
            scrollTotal = 0
            lastNavigation = now
        }
    }

}
