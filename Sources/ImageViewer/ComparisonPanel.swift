import AppKit
import ViewerCore

final class ComparisonPanel: NSPanel {
    private let left = ImageCanvas()
    private let right = ImageCanvas()
    private let loads = OperationQueue()
    private weak var lastAdjusted: ImageCanvas?

    init(parent: NSWindow, first: URL, second: URL, edits: [URL: [ImageEdit]]) {
        let size = NSSize(width: min(1200, max(680, parent.frame.width - 40)),
                          height: min(850, max(340, parent.frame.height - 100)))
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable],
                   backing: .buffered, defer: false)
        title = "Porovnání obrázků"
        isReleasedWhenClosed = false
        minSize = NSSize(width: 600, height: 320)
        loads.maxConcurrentOperationCount = 2
        let columns = NSStackView()
        columns.distribution = .fillEqually
        columns.spacing = 1
        for (url, canvas) in [(first, left), (second, right)] {
            canvas.message = "Načítání…"
            canvas.setFit(true, remember: false)
            canvas.viewportChanged = { [weak self] source in
                guard let self else { return }
                self.lastAdjusted = source
                (source === self.left ? self.right : self.left).matchViewport(of: source)
            }
            let name = NSTextField(labelWithString: url.lastPathComponent)
            name.lineBreakMode = .byTruncatingMiddle
            name.toolTip = url.path
            let column = NSStackView(views: [name, canvas])
            column.orientation = .vertical
            column.alignment = .centerX
            columns.addArrangedSubview(column)
            column.heightAnchor.constraint(equalTo: columns.heightAnchor).isActive = true
            canvas.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
            name.widthAnchor.constraint(lessThanOrEqualTo: column.widthAnchor).isActive = true
            load(url, edits: edits[url] ?? [], into: canvas)
        }
        let close = NSButton(title: "Hotovo", target: self, action: #selector(dismiss))
        close.keyEquivalent = "\u{1b}"
        let controls = NSStackView(views: [
            NSButton(title: "−", target: self, action: #selector(zoomOut)),
            NSButton(title: "+", target: self, action: #selector(zoomIn)),
            NSButton(title: "Přizpůsobit", target: self, action: #selector(fit)), close
        ])
        guard let contentView else { return }
        for view in [columns, controls] { view.translatesAutoresizingMaskIntoConstraints = false; contentView.addSubview(view) }
        NSLayoutConstraint.activate([
            columns.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            columns.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            columns.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            columns.bottomAnchor.constraint(equalTo: controls.topAnchor, constant: -8),
            controls.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            controls.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8)
        ])
    }

    private func load(_ url: URL, edits: [ImageEdit], into canvas: ImageCanvas) {
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak canvas, weak operation] in
            guard operation?.isCancelled == false else { return }
            let result = Result { () throws -> EditableImage in
                let source = try LoadedImage(url: url, maxPixelSize: 6000)
                var image = EditableImage(bitmap: source.bitmap, size: source.size)
                for edit in edits {
                    guard operation?.isCancelled == false, let next = image.applying(edit, maxPixelSize: 6000)
                    else { throw CocoaError(.fileReadCorruptFile) }
                    image = next
                }
                return image
            }
            DispatchQueue.main.async { [weak self, weak canvas] in
                guard let self, let canvas else { return }
                switch result {
                case .success(let image):
                    canvas.image = NSImage(cgImage: image.bitmap, size: image.size)
                    if let source = self.lastAdjusted, source !== canvas { canvas.matchViewport(of: source) }
                case .failure(let error):
                    canvas.message = "Obrázek nelze zobrazit"
                    canvas.toolTip = error.localizedDescription
                }
            }
        }
        loads.addOperation(operation)
    }

    private var activeCanvas: ImageCanvas { lastAdjusted ?? (left.image != nil ? left : right) }
    @objc private func zoomIn() { activeCanvas.zoom(by: 1.25) }
    @objc private func zoomOut() { activeCanvas.zoom(by: 0.8) }
    @objc private func fit() { activeCanvas.setFit(true, remember: false) }
    @objc private func dismiss() {
        loads.cancelAllOperations()
        sheetParent?.endSheet(self)
    }
}
