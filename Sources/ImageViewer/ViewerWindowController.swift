import AppKit
import ViewerCore

final class ViewerWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    private struct ClipboardImage {
        static let name = "Obrázek ze schránky"
        let original: LoadedImage
        var edits: [ImageEdit] = []
        var savedEdits: [ImageEdit]?
        var isUnsaved: Bool { savedEdits != edits }
    }

    private let canvas = ImageCanvas()
    private let gallery = GalleryView()
    private let galleryButton = NSButton(title: "Galerie", target: nil, action: nil)
    private var galleryVisible = false
    private var detailControls: [NSControl] = []
    private let infoScroll = NSScrollView()
    private let infoPanel = NSView()
    private let copyExifButton = NSButton(title: "Kopírovat EXIF jako JSON", target: nil, action: nil)
    private var currentMetadata: LoadedImage?
    private let infoText = NSTextView()
    private let status = NSTextField(labelWithString: "Otevřete obrázek (⌘O) nebo ho vložte ze schránky (⌘V)")
    private let previous = NSButton()
    private let next = NSButton()
    private let fitCheckbox = NSButton(checkboxWithTitle: "Přizpůsobit oknu", target: nil, action: nil)
    private let zoomLabel = NSTextField(labelWithString: "100 %")
    private let imageDetails = NSTextField(labelWithString: "")
    private var currentSize: CGSize?
    private let queue = OperationQueue()
    private let quickQueue = OperationQueue()
    private let preloadQueue = OperationQueue()
    private let folderQueue = OperationQueue()
    private var folderGeneration = UUID()
    private var scanningFolder = false
    private var folderReadWarning: String?
    private var refiningImage = false
    private let cache = NSCache<NSURL, LoadedImage>()
    // allFiles retains the entire open set in gallery order; files drives both the grid and navigation.
    private var allFiles: [URL] = []
    private var directory: URL?
    private var collectionID = UUID()
    private var sortOperation: Operation?
    private var files: [URL] = []
    private let search = NSSearchField()
    private let orderPicker = NSPopUpButton()
    private let compareButton = NSButton(title: "Porovnat dvě fotky", target: nil, action: nil)
    private let galleryTools = NSStackView()
    private var index = 0
    private var generation = UUID()
    private var infoVisible = false
    private let preferences = ViewerPreferences()
    private var edits: [URL: [ImageEdit]] = [:]
    private var loadingImage = false
    private var exporting = false
    private var savedEdits: [URL: [ImageEdit]] = [:]
    private var clipboardImage: ClipboardImage?
    private var pasteGeneration = UUID()
    private var leavePromptVisible = false
    private var closingApproved = false
    private var slideTimer: Timer?
    private var slideshowEnteredFullscreen = false
    private let gallerySize = NSSlider(value: 200, minValue: 130, maxValue: 340, target: nil, action: nil)
    private let selectionToggle = NSButton(checkboxWithTitle: "Výběr více", target: nil, action: nil)
    private let selectAllButton = NSButton(title: "Vybrat vše", target: nil, action: nil)
    private let batchButton = NSButton(title: "Operace…", target: nil, action: nil)
    private var trashHistory: [(collection: UUID, original: URL, trashed: URL, edits: [ImageEdit], saved: [ImageEdit]?)] = []

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        infoVisible = preferences.showImageInformation
        window.title = "Image Viewer"
        window.minSize = NSSize(width: 800, height: 420)
        window.collectionBehavior = [.fullScreenPrimary]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .userInitiated
        quickQueue.maxConcurrentOperationCount = 1
        quickQueue.qualityOfService = .userInitiated
        preloadQueue.maxConcurrentOperationCount = 1
        preloadQueue.qualityOfService = .utility
        folderQueue.maxConcurrentOperationCount = 1
        folderQueue.qualityOfService = .utility
        cache.totalCostLimit = 192 * 1024 * 1024
        let dropView = FileDropView()
        dropView.registerForDraggedTypes([.fileURL])
        dropView.openFiles = { [weak self] in self?.open($0) }
        window.contentView = dropView
        buildContent()
        canvas.navigate = { [weak self] in self?.navigate($0) }
        canvas.showInfo = { [weak self] in self?.toggleInfo() }
        canvas.hasFile = { [weak self] in self?.actionURLs.isEmpty == false }
        canvas.edit = { [weak self] in self?.performEdit($0) }
        canvas.viewChanged = { [weak self] in self?.updateViewControls() }
        gallery.selectImage = { [weak self] selected in
            guard let self, self.files.indices.contains(selected) else { return }
            self.index = selected
            self.setGalleryVisible(false)
            self.displayCurrent()
        }
        canvas.revealFile = { [weak self] in self?.revealInFinder() }
        canvas.copyPath = { [weak self] in self?.copyFilePath() }
        canvas.trashFile = { [weak self] in self?.trashCurrent() }
        canvas.stopSlideshow = { [weak self] in
            let exits = self?.slideshowEnteredFullscreen == true && self?.window?.styleMask.contains(.fullScreen) == true
            self?.stopSlideshow()
            return exits
        }
        gallery.selectionChanged = { [weak self] in self?.updateGallerySelection() }
        gallery.contextAction = { [weak self] action in
            switch action {
            case "finder": self?.revealInFinder()
            case "path": self?.copyFilePath()
            case "export": self?.exportSelected()
            case "selectAll": self?.selectAllGallery()
            default: break
            }
        }
        gallery.closeGallery = { [weak self] in self?.toggleGallery() }
        window.makeFirstResponder(canvas)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func button(_ symbol: String, label: String, action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label)!, target: self, action: action)
        button.bezelStyle = .texturedRounded
        button.toolTip = label
        button.setAccessibilityLabel(label)
        return button
    }

    private func buildContent() {
        guard let content = window?.contentView else { return }
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        let open = button("folder", label: "Otevřít obrázky nebo složku (⌘O)", action: #selector(chooseFile))
        previous.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Předchozí obrázek")
        previous.target = self; previous.action = #selector(goPrevious); previous.bezelStyle = .texturedRounded
        previous.toolTip = "Předchozí obrázek (←)"
        next.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Další obrázek")
        next.target = self; next.action = #selector(goNext); next.bezelStyle = .texturedRounded
        next.toolTip = "Další obrázek (→)"
        let info = button("info.circle", label: "Informace a EXIF (I)", action: #selector(toggleInfo))
        let fullscreen = button("arrow.up.left.and.arrow.down.right", label: "Celá obrazovka (F)", action: #selector(fullscreen))
        let zoomOut = button("minus.magnifyingglass", label: "Oddálit (−)", action: #selector(ViewerWindowController.zoomOut))
        let zoomIn = button("plus.magnifyingglass", label: "Přiblížit (+)", action: #selector(ViewerWindowController.zoomIn))
        galleryButton.target = self
        galleryButton.action = #selector(toggleGallery)
        galleryButton.bezelStyle = .texturedRounded
        galleryButton.setButtonType(.pushOnPushOff)
        galleryButton.toolTip = "Náhledy všech obrázků ve složce (⌘G)"
        detailControls = [zoomOut, zoomIn, fitCheckbox, info]
        fitCheckbox.target = self
        fitCheckbox.action = #selector(changeFit)
        fitCheckbox.toolTip = "Zobrazit celý obrázek podle velikosti okna; vypnutím přejdete na 100 %."
        zoomLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        zoomLabel.alignment = .right
        zoomLabel.widthAnchor.constraint(equalToConstant: 48).isActive = true
        imageDetails.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        imageDetails.textColor = .secondaryLabelColor
        imageDetails.setContentCompressionResistancePriority(.required, for: .horizontal)
        imageDetails.setAccessibilityLabel("Rozměry obrázku a typ souboru")
        gallerySize.target = self; gallerySize.action = #selector(changeGallerySize)
        gallerySize.setAccessibilityLabel("Velikost náhledů")
        gallerySize.toolTip = "Velikost náhledů galerie"
        gallerySize.doubleValue = preferences.galleryThumbnailSize
        gallerySize.widthAnchor.constraint(equalToConstant: 90).isActive = true
        selectionToggle.target = self; selectionToggle.action = #selector(changeSelectionMode)
        selectAllButton.target = self; selectAllButton.action = #selector(selectAllGallery)
        batchButton.toolTip = "Změna rozměrů, rotace a formátu vybraných obrázků"
        batchButton.target = self; batchButton.action = #selector(exportSelected)
        for control in [gallerySize, selectionToggle, selectAllButton, batchButton] { control.isHidden = true }
        let spacer = NSView()
        let bar = NSStackView(views: [open, galleryButton, previous, next, status, spacer, gallerySize, selectionToggle, selectAllButton, batchButton, imageDetails, zoomOut, zoomLabel, zoomIn, fitCheckbox, info, fullscreen])
        bar.orientation = .horizontal
        bar.spacing = 8
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingMiddle
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        infoText.isEditable = false
        infoText.isSelectable = true
        infoText.font = .systemFont(ofSize: 12)
        infoText.textContainerInset = NSSize(width: 14, height: 16)
        infoText.autoresizingMask = [.width]
        infoText.isVerticallyResizable = true
        infoText.isHorizontallyResizable = false
        infoText.textContainer?.widthTracksTextView = true
        infoText.string = "Informace se zobrazí po otevření obrázku."
        infoScroll.documentView = infoText
        infoScroll.hasVerticalScroller = true
        copyExifButton.target = self
        copyExifButton.action = #selector(copyExifJSON)
        copyExifButton.bezelStyle = .rounded
        copyExifButton.toolTip = "Zkopírovat EXIF a všechna dostupná metadata původního souboru jako JSON (⌘⇧C)"
        copyExifButton.isEnabled = false
        for view in [copyExifButton, infoScroll] {
            view.translatesAutoresizingMaskIntoConstraints = false
            infoPanel.addSubview(view)
        }
        let copyButtonTrailing = copyExifButton.trailingAnchor.constraint(lessThanOrEqualTo: infoPanel.trailingAnchor, constant: -12)
        copyButtonTrailing.priority = .defaultHigh
        copyExifButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            copyExifButton.topAnchor.constraint(equalTo: infoPanel.topAnchor, constant: 12),
            copyExifButton.leadingAnchor.constraint(equalTo: infoPanel.leadingAnchor, constant: 12),
            copyButtonTrailing,
            infoScroll.topAnchor.constraint(equalTo: copyExifButton.bottomAnchor, constant: 8),
            infoScroll.leadingAnchor.constraint(equalTo: infoPanel.leadingAnchor),
            infoScroll.trailingAnchor.constraint(equalTo: infoPanel.trailingAnchor),
            infoScroll.bottomAnchor.constraint(equalTo: infoPanel.bottomAnchor)
        ])
        infoPanel.isHidden = !infoVisible
        gallery.isHidden = true
        search.placeholderString = "Hledat podle názvu"
        search.setAccessibilityLabel("Hledat podle názvu")
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(changeFilter)
        orderPicker.addItems(withTitles: ["Název (A–Z)", "Pořízení (nejnovější)", "Velikost (největší)"])
        orderPicker.setAccessibilityLabel("Řadit obrázky")
        orderPicker.target = self
        orderPicker.action = #selector(changeOrder)
        compareButton.target = self
        compareButton.action = #selector(compareSelected)
        for control in [search, orderPicker, compareButton] { galleryTools.addArrangedSubview(control) }
        galleryTools.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        galleryTools.isHidden = true
        for view in [canvas, infoPanel, gallery, galleryTools, bar] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        infoWidth = infoPanel.widthAnchor.constraint(equalToConstant: infoVisible ? 310 : 0)
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor), bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor), bar.heightAnchor.constraint(equalToConstant: 46),
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor), canvas.topAnchor.constraint(equalTo: content.topAnchor),
            canvas.bottomAnchor.constraint(equalTo: bar.topAnchor), canvas.trailingAnchor.constraint(equalTo: infoPanel.leadingAnchor),
            gallery.leadingAnchor.constraint(equalTo: content.leadingAnchor), gallery.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            galleryTools.leadingAnchor.constraint(equalTo: content.leadingAnchor), galleryTools.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            galleryTools.topAnchor.constraint(equalTo: content.topAnchor), galleryTools.heightAnchor.constraint(equalToConstant: 40),
            gallery.topAnchor.constraint(equalTo: galleryTools.bottomAnchor), gallery.bottomAnchor.constraint(equalTo: bar.topAnchor),
            infoPanel.trailingAnchor.constraint(equalTo: content.trailingAnchor), infoPanel.topAnchor.constraint(equalTo: content.topAnchor),
            infoPanel.bottomAnchor.constraint(equalTo: bar.topAnchor), infoWidth!
        ])
        updateButtons()
        updateViewControls()
    }
    private var infoWidth: NSLayoutConstraint?

    @objc func toggleGallery() {
        guard !files.isEmpty, !exporting else { return }
        setGalleryVisible(!galleryVisible)
    }

    private func setGalleryVisible(_ visible: Bool) {
        if visible { stopSlideshow() }
        galleryTools.isHidden = !visible
        galleryVisible = visible
        galleryButton.state = visible ? .on : .off
        previous.isHidden = visible; next.isHidden = visible
        gallery.isHidden = !visible
        canvas.isHidden = visible
        infoPanel.isHidden = visible || !infoVisible
        infoWidth?.constant = !visible && infoVisible ? 310 : 0
        imageDetails.isHidden = visible
        zoomLabel.isHidden = visible
        for control in detailControls { control.isHidden = visible }
        for control in [gallerySize, selectionToggle, selectAllButton, batchButton] { control.isHidden = !visible }
        updateButtons()
        if visible {
            canvas.cancelCrop()
            gallery.setThumbnailSize(gallerySize.doubleValue)
            gallery.show(files: files, currentIndex: index)
            gallery.setSelectionMode(selectionToggle.state == .on)
            gallery.focus()
            updateGallerySelection()
        } else {
            gallery.suspend()
            window?.makeFirstResponder(canvas)
            if files.indices.contains(index) {
                status.stringValue = "\(index + 1) / \(files.count)  ·  \(files[index].lastPathComponent)"
                if edits[files[index]]?.isEmpty == false { status.stringValue += "  ·  upraveno" }
            }
        }
    }

    @objc func saveAs() { presentSavePanel { _ in } }

    private func presentSavePanel(requireConfirmedCrop: Bool = true, completion: @escaping (Bool) -> Void) {
        let source = files.indices.contains(index) ? files[index] : nil
        let pasted = clipboardImage
        guard !exporting, (!requireConfirmedCrop || canvas.image != nil && !canvas.cropping),
              source != nil || pasted != nil, let window, window.attachedSheet == nil else { completion(false); return }
        stopSlideshow()
        let history = currentEdits
        let panel = NSSavePanel()
        panel.title = "Uložit aktuální podobu obrázku"
        panel.prompt = "Uložit"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowsOtherFileTypes = false
        panel.directoryURL = source?.deletingLastPathComponent()
        panel.nameFieldStringValue = source.map { $0.deletingPathExtension().lastPathComponent + "-upraveno.png" }
            ?? ClipboardImage.name + ".png"
        let options = ExportOptionsView(panel: panel)
        panel.accessoryView = options
        panel.beginSheetModal(for: window) { [weak self] response in
            panel.orderOut(nil)
            guard let self, response == .OK, let destination = panel.url else { completion(false); return }
            let format = options.format
            let settings = options.settings
            self.exporting = true
            let progress = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 90),
                                   styleMask: [.titled], backing: .buffered, defer: false)
            progress.title = "Ukládání obrázku"
            let spinner = NSProgressIndicator(frame: NSRect(x: 24, y: 30, width: 24, height: 24))
            spinner.style = .spinning
            spinner.startAnimation(nil)
            let label = NSTextField(labelWithString: "Ukládám upravený obrázek…")
            label.frame = NSRect(x: 64, y: 32, width: 280, height: 20)
            progress.contentView?.addSubview(spinner)
            progress.contentView?.addSubview(label)
            DispatchQueue.main.async { window.beginSheet(progress) }
            self.cancelPreviewWork()
            let previewQueue = self.queue
            let fastQueue = self.quickQueue, neighborQueue = self.preloadQueue
            // Independent of the preview queue, whose operations are cancelled on navigation.
            DispatchQueue.global(qos: .userInitiated).async {
                // Finish any in-flight preload before a possible source replacement,
                // so it cannot restore an obsolete bitmap to the preview cache.
                previewQueue.waitUntilAllOperationsAreFinished()
                fastQueue.waitUntilAllOperationsAreFinished()
                neighborQueue.waitUntilAllOperationsAreFinished()
                let result = Result {
                    if let source {
                        try ImageExporter.write(source: source, edits: history, to: destination, format: format, settings: settings)
                    } else if let pasted {
                        try ImageExporter.write(image: pasted.original, edits: history, to: destination, format: format, settings: settings)
                    }
                }
                DispatchQueue.main.async {
                    window.endSheet(progress)
                    progress.orderOut(nil)
                    self.exporting = false
                    self.updateViewControls()
                    switch result {
                    case .success:
                        if let source {
                            if self.edits[source] == history { self.savedEdits[source] = history }
                            self.didExport(source: source, destination: destination)
                        } else {
                            self.clipboardImage?.savedEdits = history
                            self.status.stringValue = "\(ClipboardImage.name)  ·  Uloženo: \(destination.lastPathComponent)"
                            self.status.toolTip = destination.path
                        }
                        DispatchQueue.main.async { completion(true) }
                    case .failure(let error):
                        let alert = NSAlert()
                        alert.messageText = "Obrázek se nepodařilo uložit"
                        alert.informativeText = error.localizedDescription
                        alert.alertStyle = .warning
                        DispatchQueue.main.async { alert.beginSheetModal(for: window) }
                        completion(false)
                    }
                }
            }
        }
    }

    private func didExport(source: URL, destination: URL) {
        gallery.invalidateThumbnails()
        let destinationPath = ImageFolder.canonicalURL(destination)
        // Invalidate edited previews if an existing file was explicitly replaced.
        for url in allFiles where ImageFolder.canonicalURL(url) == destinationPath {
            cache.removeObject(forKey: url as NSURL)
            edits[url] = nil
            savedEdits[url] = nil
        }
        guard files.indices.contains(index) else { return }
        let current = files[index]
        refreshCollection()
        if ImageFolder.canonicalURL(current) == destinationPath {
            // Reload the saved file without applying the same edits a second time.
            displayCurrent()
        } else if current == source {
            status.stringValue = "\(index + 1) / \(files.count)  ·  \(current.lastPathComponent)  ·  Uloženo: \(destination.lastPathComponent)"
            status.toolTip = destination.path
        }
    }

    @objc func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ImageFolder.supportedTypes
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            let urls = panel.urls
            panel.orderOut(nil)
            guard response == .OK else { return }
            DispatchQueue.main.async { self?.open(urls) }
        }
    }

    func open(_ urls: [URL]) {
        let local = urls.filter(\.isFileURL)
        guard !local.isEmpty else { return }
        pasteGeneration = UUID()
        prepareToLeave { [weak self] allowed in
            if allowed { self?.openConfirmed(local) }
        }
    }

    @objc func pasteImage() {
        if galleryVisible, let editor = search.currentEditor() as? NSTextView {
            editor.paste(nil)
            return
        }
        guard !exporting, !leavePromptVisible, window?.attachedSheet == nil else { return }
        let token = UUID()
        pasteGeneration = token
        let pasteboard = NSPasteboard.general
        let preferred: [NSPasteboard.PasteboardType] = [.png, NSPasteboard.PasteboardType("public.jpeg"), .tiff]
        let supported = Set(ImageFolder.supportedTypes.map { NSPasteboard.PasteboardType($0.identifier) })
        let available = pasteboard.types ?? []
        let imageTypes = preferred.filter { available.contains($0) }
            + available.filter { supported.contains($0) && !preferred.contains($0) }
        let candidates = imageTypes.compactMap { pasteboard.data(forType: $0) }
        guard !candidates.isEmpty else {
            report("Ve schránce není obrázek", "Zkopírujte obrázek nebo pořiďte snímek obrazovky do schránky a zkuste to znovu.")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var image: LoadedImage?
            for data in candidates {
                image = try? LoadedImage(clipboardData: data)
                if image != nil { break }
            }
            let decodedImage = image
            DispatchQueue.main.async {
                guard let self, self.pasteGeneration == token, self.window?.isVisible == true else { return }
                guard let decodedImage else {
                    self.report("Obrázek se nepodařilo vložit", "Data ve schránce jsou poškozená nebo mají nepodporovaný formát.")
                    return
                }
                self.prepareToLeave { [weak self] allowed in
                    guard let self, allowed, self.pasteGeneration == token else { return }
                    self.clearImageSource()
                    self.clipboardImage = ClipboardImage(original: decodedImage)
                    self.displayCurrent()
                }
            }
        }
    }

    private func clearImageSource() {
        setGalleryVisible(false)
        gallery.invalidateThumbnails()
        cancelPreviewWork()
        folderQueue.cancelAllOperations()
        generation = UUID()
        folderGeneration = UUID()
        pasteGeneration = UUID()
        scanningFolder = false
        cache.removeAllObjects()
        edits.removeAll(); savedEdits.removeAll()
        clipboardImage = nil
        folderReadWarning = nil
        sortOperation?.cancel()
        directory = nil
        collectionID = UUID()
        allFiles.removeAll()
        search.stringValue = ""
        orderPicker.selectItem(at: 0)
        files.removeAll(); index = 0
    }

    private func openConfirmed(_ inputs: [URL], restoredEdits: [ImageEdit] = [], restoredSaved: [ImageEdit]? = nil) {
        clearImageSource()
        let first = ImageFolder.canonicalURL(inputs[0])
        let single = inputs.count == 1
        let isDirectory = single && (try? first.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        let singleFile = single && !isDirectory
        directory = single ? (isDirectory ? first : first.deletingLastPathComponent()) : nil
        scanningFolder = true
        if singleFile {
            // Keep the first preview independent of a potentially slow directory listing.
            if !restoredEdits.isEmpty { edits[first] = restoredEdits }
            savedEdits[first] = restoredSaved
            files = [first]
            allFiles = files
            displayCurrent()
        } else {
            clearDetail(message: "Načítání obrázků…")
            setGalleryVisible(true)
        }
        let folderToken = folderGeneration
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard operation?.isCancelled == false else { return }
            let result = Result { try singleFile ? ImageFolder.images(beside: first) : ImageFolder.selection(inputs) }
            DispatchQueue.main.async { [weak self, operation] in
                guard let self, self.folderGeneration == folderToken, operation?.isCancelled == false else { return }
                self.scanningFolder = false
                switch result {
                case .success(var images):
                    if singleFile && !images.contains(first) { images.append(first); images.sort(by: ImageFolder.namePrecedes) }
                    self.replaceCollection(images)
                case .failure(let error):
                    self.folderReadWarning = error.localizedDescription
                    self.status.toolTip = error.localizedDescription
                    if singleFile { self.infoText.string += "\n\n" + error.localizedDescription }
                    else { self.report("Výběr nelze otevřít", error.localizedDescription) }
                }
                self.updateButtons()
                self.updateGallerySelection()
            }
        }
        folderQueue.addOperation(operation)
    }

    private func replaceCollection(_ urls: [URL], fallbackIndex: Int = 0) {
        sortOperation?.cancel()
        allFiles = urls
        applyFilter(fallbackIndex: fallbackIndex)
        if orderPicker.indexOfSelectedItem != GalleryOrder.name.rawValue { changeOrder() }
    }

    private func refreshCollection() {
        let urls = directory.flatMap { try? ImageFolder.images(in: $0) } ?? allFiles
        replaceCollection(urls)
    }

    @objc private func changeFilter() { applyFilter() }

    private func applyFilter(fallbackIndex: Int = 0) {
        let current = files.indices.contains(index) ? files[index] : nil
        let selected = galleryVisible ? Set(actionURLs) : []
        files = GalleryOrder.matching(search.stringValue, in: allFiles)
        index = current.flatMap { files.firstIndex(of: $0) } ?? min(fallbackIndex, max(0, files.count - 1))
        if files.isEmpty {
            clearDetail(message: allFiles.isEmpty ? "Žádné obrázky" : "Žádné výsledky hledání")
        } else if files[index] != current {
            displayCurrent()
        } else if let current, !galleryVisible {
            status.stringValue = "\(index + 1) / \(files.count)  ·  \(current.lastPathComponent)" + (currentEdits.isEmpty ? "" : "  ·  upraveno")
            if !refiningImage { preloadNeighbors() }
        }
        if galleryVisible {
            gallery.show(files: files, currentIndex: index)
            let remaining = files.indices.filter { selected.contains(files[$0]) }
            if !remaining.isEmpty { gallery.selectImages(at: remaining) }
            updateGallerySelection()
        }
        updateButtons()
    }

    @objc private func changeOrder() {
        sortOperation?.cancel()
        let order = GalleryOrder(rawValue: orderPicker.indexOfSelectedItem) ?? .name
        let urls = allFiles
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let operation, !operation.isCancelled else { return }
            let sorted = order.sorted(urls) { operation.isCancelled }
            DispatchQueue.main.async { [weak self] in
                guard let self, !operation.isCancelled else { return }
                self.allFiles = sorted
                self.applyFilter()
            }
        }
        sortOperation = operation
        folderQueue.addOperation(operation)
    }

    @objc private func compareSelected() {
        let urls = actionURLs
        guard galleryVisible, urls.count == 2, let window, window.attachedSheet == nil else { return }
        let panel = ComparisonPanel(parent: window, first: urls[0], second: urls[1], edits: edits)
        window.beginSheet(panel) { [weak self] _ in self?.gallery.focus() }
    }

    private var desiredPreviewPixels: Int {
        PreviewSizing.pixelLimit(viewport: canvas.bounds.size, backingScale: window?.backingScaleFactor ?? 2,
                                 fitToWindow: canvas.fitToScreen)
    }

    private func cancelPreviewWork() {
        refiningImage = false
        queue.cancelAllOperations()
        quickQueue.cancelAllOperations()
        preloadQueue.cancelAllOperations()
    }

    private func displayCurrent(folderWarning: String? = nil, resetViewport: Bool = true, keepVisible: Bool = false) {
        if let clipboardImage {
            displayClipboardImage(clipboardImage, resetViewport: resetViewport)
            return
        }
        guard files.indices.contains(index) else { return }
        cancelPreviewWork()
        let token = UUID()
        generation = token
        let url = files[index]
        if resetViewport { canvas.resetViewport() }
        let requested = desiredPreviewPixels
        refiningImage = true
        window?.title = url.lastPathComponent
        window?.representedURL = url
        status.stringValue = "\(index + 1) / \(files.count)  ·  \(url.lastPathComponent)"
        status.toolTip = folderWarning ?? url.path
        if !keepVisible {
            canvas.image = nil; canvas.originalImage = nil; canvas.endComparison()
            currentMetadata = nil; currentSize = nil
            copyExifButton.isEnabled = false; copyExifButton.title = "Kopírovat EXIF jako JSON"
            imageDetails.stringValue = ""
            canvas.message = "Načítání…"; infoText.string = "Načítání…"
        }
        loadingImage = canvas.image == nil
        updateButtons()
        if !galleryVisible { window?.makeFirstResponder(canvas) }
        let history = edits[url] ?? []
        let cache = self.cache
        var finalApplied = false

        func present(_ loaded: LoadedImage, _ edited: EditableImage, final: Bool) {
            guard generation == token, final || !finalApplied else { return }
            if final { finalApplied = true; refiningImage = false }
            loadingImage = false
            if let cached = cache.object(forKey: url as NSURL) {
                if cached.decodedPixelSize < loaded.decodedPixelSize {
                    cache.setObject(loaded, forKey: url as NSURL, cost: loaded.cost)
                }
            } else { cache.setObject(loaded, forKey: url as NSURL, cost: loaded.cost) }
            currentMetadata = loaded; copyExifButton.isEnabled = true
            canvas.originalImage = NSImage(cgImage: loaded.bitmap, size: loaded.size)
            canvas.image = NSImage(cgImage: edited.bitmap, size: edited.size)
            currentSize = edited.size
            imageDetails.stringValue = "\(Int(edited.size.width)) × \(Int(edited.size.height)) px · \(loaded.fileType)"
            imageDetails.toolTip = "Aktuální rozměry po úpravách. Typ původního souboru: \(loaded.fileType)."
            let note = history.isEmpty ? "" : "\n\nNáhled obsahuje \(history.count) úprav v paměti. Metadata výše patří původnímu souboru."
            let details = loaded.details + note + ((folderWarning ?? folderReadWarning).map { "\n\n\($0)" } ?? "")
            if infoText.string != details { infoText.string = details }
            if !history.isEmpty && !galleryVisible {
                status.stringValue = "\(index + 1) / \(files.count)  ·  \(url.lastPathComponent)  ·  upraveno"
            }
            updateViewControls()
            if final { preloadNeighbors() }
        }

        func enqueue(on workQueue: OperationQueue, limit: Int, final: Bool) {
            let operation = BlockOperation()
            operation.queuePriority = final ? .high : .veryHigh
            operation.addExecutionBlock { [self, weak operation] in
                guard operation?.isCancelled == false else { return }
                let result = Result { () throws -> (LoadedImage, EditableImage) in
                    let cached = cache.object(forKey: url as NSURL)
                    let loaded: LoadedImage
                    if let cached, !final || cached.satisfies(pixelLimit: limit) { loaded = cached }
                    else { loaded = try LoadedImage(url: url, maxPixelSize: limit, preferEmbeddedThumbnail: !final) }
                    var edited = EditableImage(bitmap: loaded.bitmap, size: loaded.size)
                    for edit in history {
                        guard operation?.isCancelled == false else { throw CocoaError(.userCancelled) }
                        guard let next = autoreleasepool(invoking: { edited.applying(edit, maxPixelSize: limit) }) else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        edited = next
                    }
                    return (loaded, edited)
                }
                guard operation?.isCancelled == false else { return }
                DispatchQueue.main.async { [weak self, operation] in
                    guard let self, self.generation == token, operation?.isCancelled == false else { return }
                    switch result {
                    case .success(let (loaded, edited)): present(loaded, edited, final: final)
                    case .failure(let error):
                        guard final else { return }
                        self.refiningImage = false; self.loadingImage = false
                        if self.canvas.image == nil {
                            self.canvas.message = "Obrázek nelze zobrazit"
                            self.infoText.string = "\(url.lastPathComponent)\n\n\(error.localizedDescription)"
                            if !self.galleryVisible { self.status.stringValue += "  ·  Nelze načíst; pokračujte šipkou" }
                        } else { self.status.toolTip = error.localizedDescription }
                    }
                }
            }
            workQueue.addOperation(operation)
        }

        if let cached = cache.object(forKey: url as NSURL), history.isEmpty {
            present(cached, EditableImage(bitmap: cached.bitmap, size: cached.size), final: cached.satisfies(pixelLimit: requested))
            if finalApplied { return }
        } else if !keepVisible {
            enqueue(on: quickQueue, limit: min(1024, requested), final: false)
        }
        enqueue(on: queue, limit: requested, final: true)
    }

    private func displayClipboardImage(_ pasted: ClipboardImage, resetViewport: Bool) {
        cancelPreviewWork()
        let token = UUID()
        generation = token
        loadingImage = true
        canvas.cancelCrop()
        canvas.endComparison()
        canvas.image = nil
        canvas.message = "Načítání…"
        if resetViewport { canvas.resetViewport() }
        let original = pasted.original
        currentMetadata = original
        currentSize = nil
        imageDetails.stringValue = ""
        infoText.string = original.details
        copyExifButton.title = "Kopírovat EXIF jako JSON"
        copyExifButton.isEnabled = true
        window?.representedURL = nil
        window?.title = ClipboardImage.name
        status.stringValue = ClipboardImage.name + (pasted.isUnsaved ? "  ·  neuloženo" : "")
        status.toolTip = nil
        updateButtons()
        window?.makeFirstResponder(canvas)

        func present(_ image: EditableImage) {
            loadingImage = false
            currentSize = image.size
            canvas.originalImage = NSImage(cgImage: original.bitmap, size: original.size)
            canvas.image = NSImage(cgImage: image.bitmap, size: image.size)
            imageDetails.stringValue = "\(Int(image.size.width)) × \(Int(image.size.height)) px · \(original.fileType)"
            imageDetails.toolTip = "Aktuální rozměry po úpravách. Formát ve schránce: \(original.fileType)."
            updateViewControls()
        }

        let originalImage = EditableImage(bitmap: original.bitmap, size: original.size)
        guard !pasted.edits.isEmpty else { present(originalImage); return }
        let operation = BlockOperation()
        operation.addExecutionBlock { [self, weak operation] in
            guard operation?.isCancelled == false else { return }
            var image = originalImage
                let result = Result {
                for edit in pasted.edits {
                    guard operation?.isCancelled == false else { throw CocoaError(.userCancelled) }
                    guard let edited = autoreleasepool(invoking: { image.applying(edit) }) else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    image = edited
                }
                return image
            }
            DispatchQueue.main.async { [weak self, operation] in
                guard let self, self.generation == token, operation?.isCancelled == false else { return }
                switch result {
                case .success(let image): present(image)
                case .failure(let error):
                    self.loadingImage = false
                    self.canvas.message = "Obrázek nelze zobrazit"
                    self.infoText.string += "\n\n" + error.localizedDescription
                }
            }
        }
        queue.addOperation(operation)
    }

    private func preloadNeighbors() {
        guard !galleryVisible, !exporting else { return }
        let cache = self.cache
        let limit = desiredPreviewPixels
        var positions: [Int] = []
        for step in [1, -1] {
            if let position = ImageFolder.nextIndex(current: index, step: step, count: files.count), position != index, !positions.contains(position) {
                positions.append(position)
            }
        }
        for position in positions {
            let url = files[position]
            if cache.object(forKey: url as NSURL)?.satisfies(pixelLimit: limit) == true { continue }
            let operation = BlockOperation()
            operation.queuePriority = .low
            operation.addExecutionBlock { [weak operation] in
                guard operation?.isCancelled == false else { return }
                let loaded = try? LoadedImage(url: url, maxPixelSize: limit)
                guard operation?.isCancelled == false, let loaded else { return }
                DispatchQueue.main.async { [operation] in
                    guard operation?.isCancelled == false else { return }
                    if let cached = cache.object(forKey: url as NSURL), cached.decodedPixelSize >= loaded.decodedPixelSize { return }
                    cache.setObject(loaded, forKey: url as NSURL, cost: loaded.cost)
                }
            }
            preloadQueue.addOperation(operation)
        }
    }

    private func navigate(_ step: Int) {
        guard !galleryVisible, let target = ImageFolder.nextIndex(current: index, step: step, count: files.count), target != index else { return }
        index = target
        displayCurrent()
    }
    private func updateButtons() {
        previous.isEnabled = !galleryVisible && files.count > 1
        next.isEnabled = !galleryVisible && files.count > 1
        galleryButton.isEnabled = !files.isEmpty
        selectAllButton.isEnabled = !files.isEmpty && !exporting && !scanningFolder
    }
    private func updateViewControls() {
        fitCheckbox.state = canvas.fitToScreen ? .on : .off
        zoomLabel.stringValue = "\(Int((canvas.displayScale * 100).rounded())) %"
        guard clipboardImage == nil, !galleryVisible, !exporting, !refiningImage, !loadingImage, canvas.image != nil,
              let currentMetadata, !currentMetadata.satisfies(pixelLimit: desiredPreviewPixels) else { return }
        let token = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == token, !self.refiningImage, self.canvas.image != nil else { return }
            self.displayCurrent(resetViewport: false, keepVisible: true)
        }
    }

    private var currentEdits: [ImageEdit] {
        if let clipboardImage { return clipboardImage.edits }
        return files.indices.contains(index) ? edits[files[index]] ?? [] : []
    }

    private func replaceCurrentEdits(_ history: [ImageEdit], resetViewport: Bool = false) {
        guard !exporting else { return }
        if clipboardImage != nil { clipboardImage?.edits = history }
        else if files.indices.contains(index) { edits[files[index]] = history }
        else { return }
        displayCurrent(resetViewport: resetViewport)
    }

    private func performEdit(_ edit: ImageEdit) {
        guard !exporting, !canvas.isComparing, canvas.image != nil else { return }
        stopSlideshow()
        canvas.cancelCrop()
        replaceCurrentEdits(currentEdits + [edit])
    }

    @objc func rotateLeft() { performEdit(.rotateLeft) }
    @objc func rotateRight() { performEdit(.rotateRight) }
    @objc func flipHorizontal() { performEdit(.flipHorizontal) }
    @objc func flipVertical() { performEdit(.flipVertical) }
    @objc func beginCrop() { canvas.beginCrop() }
    @objc func resizeImage() {
        guard let size = currentSize, canvas.image != nil, !canvas.cropping, let window else { return }
        let token = generation
        let alert = NSAlert()
        alert.messageText = "Změnit rozměry obrázku"
        alert.informativeText = "Zadejte novou šířku a výšku v pixelech. Změna se použije také při uložení obrázku."
        let confirm = alert.addButton(withTitle: "Změnit rozměry")
        alert.addButton(withTitle: "Zrušit")
        let options = ResizeOptionsView(size: size, confirmButton: confirm)
        alert.accessoryView = options
        alert.beginSheetModal(for: window) { [weak self] response in
            alert.window.orderOut(nil)
            guard let self, self.generation == token, response == .alertFirstButtonReturn,
                  let dimensions = options.dimensions else { return }
            self.performEdit(.resize(width: dimensions.width, height: dimensions.height))
        }
    }
    @objc func confirmCrop() { canvas.confirmCrop() }
    @objc func cancelCrop() { canvas.cancelCrop() }
    @objc func resetEdits() {
        replaceCurrentEdits([], resetViewport: true)
    }
    @objc func undoEdit() {
        guard !currentEdits.isEmpty else { return }
        replaceCurrentEdits(Array(currentEdits.dropLast()))
    }
    @objc func zoomIn() { canvas.zoom(by: 1.25); window?.makeFirstResponder(canvas) }
    @objc func zoomOut() { canvas.zoom(by: 0.8); window?.makeFirstResponder(canvas) }
    @objc func actualSize() { canvas.actualSize(); window?.makeFirstResponder(canvas) }
    @objc private func changeFit() { canvas.setFit(fitCheckbox.state == .on); window?.makeFirstResponder(canvas) }
    @objc func toggleFit() { canvas.setFit(!canvas.fitToScreen); window?.makeFirstResponder(canvas) }

    @objc func copyExifJSON() {
        guard !galleryVisible, let currentMetadata else { return }
        do {
            let json = try currentMetadata.metadataJSON()
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            guard pasteboard.setString(json, forType: .string) else {
                throw NSError(domain: "ImageViewer", code: 4, userInfo: [NSLocalizedDescriptionKey: "Nelze zapsat do schránky."])
            }
            copyExifButton.title = "Zkopírováno ✓"
            let token = generation
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.generation == token else { return }
                self.copyExifButton.title = "Kopírovat EXIF jako JSON"
            }
        } catch {
            guard let window else { return }
            let alert = NSAlert()
            alert.messageText = "Metadata se nepodařilo zkopírovat"
            alert.informativeText = error.localizedDescription
            alert.beginSheetModal(for: window)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(pasteImage) { return !exporting && !leavePromptVisible && window?.attachedSheet == nil }
        if menuItem.action == #selector(toggleGallery) {
            menuItem.state = galleryVisible ? .on : .off
            return !files.isEmpty && !exporting
        }
        if menuItem.action == #selector(revealInFinder) || menuItem.action == #selector(copyFilePath) { return !files.isEmpty }
        if menuItem.action == #selector(exportSelected) { return galleryVisible && !gallery.selectedIndices.isEmpty && !exporting && !scanningFolder }
        if menuItem.action == #selector(trashCurrent) { return !galleryVisible && !exporting && !scanningFolder && !files.isEmpty }
        if menuItem.action == #selector(restoreFromTrash) { return !trashHistory.isEmpty && !exporting }
        if menuItem.action == #selector(startSlideshow) { return files.count > 1 && !exporting }
        if menuItem.action == #selector(stopSlideshow) { return slideTimer != nil }
        if galleryVisible || exporting || canvas.isComparing { return false }
        if menuItem.action == #selector(copyExifJSON) { return currentMetadata != nil }
        if menuItem.action == #selector(resizeImage) {
            return !exporting && currentSize != nil && canvas.image != nil && !canvas.cropping
        }
        if menuItem.action == #selector(saveAs) {
            return !exporting && canvas.image != nil && !canvas.cropping
        }
        if menuItem.action == #selector(toggleFit) {
            menuItem.state = canvas.fitToScreen ? .on : .off
            return true
        }
        if menuItem.action == #selector(undoEdit) || menuItem.action == #selector(resetEdits) {
            return !currentEdits.isEmpty
        }
        if menuItem.action == #selector(confirmCrop) || menuItem.action == #selector(cancelCrop) {
            return canvas.cropping
        }
        return canvas.image != nil
    }
    @objc private func goPrevious() { navigate(-1) }
    @objc private func goNext() { navigate(1) }
    @objc private func fullscreen() { window?.toggleFullScreen(nil) }
    @objc func toggleInfo() {
        infoVisible.toggle()
        preferences.showImageInformation = infoVisible
        infoPanel.isHidden = !infoVisible
        infoWidth?.constant = infoVisible ? 310 : 0
        window?.makeFirstResponder(canvas)
    }
}

extension ViewerWindowController {
    private var unsavedURLs: [URL] {
        edits.keys.filter { !(edits[$0] ?? []).isEmpty && edits[$0] != savedEdits[$0] }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    func prepareToLeave(_ completion: @escaping (Bool) -> Void) {
        stopSlideshow()
        guard !exporting, !leavePromptVisible, let window, window.attachedSheet == nil else { completion(false); return }
        let dirty = unsavedURLs
        let unsavedPaste = clipboardImage?.isUnsaved == true
        guard unsavedPaste || !dirty.isEmpty else { completion(true); return }
        leavePromptVisible = true
        let alert = NSAlert()
        alert.messageText = unsavedPaste ? "Neuložený obrázek ze schránky" : "Neuložené úpravy"
        alert.informativeText = unsavedPaste
            ? "Chcete vložený obrázek uložit před pokračováním?"
            : "Změny obsahuje \(dirty.count) obrázků. Chcete je uložit před pokračováním?\n\n" + dirty.prefix(5).map(\.lastPathComponent).joined(separator: "\n")
        alert.addButton(withTitle: unsavedPaste ? "Uložit…" : "Uložit vše…")
        alert.addButton(withTitle: "Zahodit změny")
        alert.addButton(withTitle: "Zrušit")
        alert.beginSheetModal(for: window) { [self] response in
            alert.window.orderOut(nil)
            leavePromptVisible = false
            if response == .alertFirstButtonReturn {
                DispatchQueue.main.async {
                    if unsavedPaste { self.presentSavePanel(requireConfirmedCrop: false, completion: completion) }
                    else { self.chooseBatchExport(dirty, completion: completion) }
                }
            } else if response == .alertSecondButtonReturn {
                edits.removeAll(); savedEdits.removeAll(); completion(true)
            } else { completion(false) }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        pasteGeneration = UUID()
        if closingApproved { return true }
        prepareToLeave { [weak self] allowed in
            guard let self, allowed else { return }
            self.closingApproved = true
            DispatchQueue.main.async { sender.performClose(nil) }
        }
        return false
    }

    private func report(_ title: String, _ details: String) {
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = title; alert.informativeText = details
        alert.beginSheetModal(for: window)
    }

    private var actionURLs: [URL] {
        if galleryVisible { return gallery.selectedIndices.filter { files.indices.contains($0) }.map { files[$0] } }
        return files.indices.contains(index) ? [files[index]] : []
    }

    @objc func revealInFinder() {
        let urls = actionURLs
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }
    @objc func copyFilePath() {
        let urls = actionURLs
        guard !urls.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(urls.map(\.path).joined(separator: "\n"), forType: .string)
    }

    @objc private func changeGallerySize() {
        preferences.galleryThumbnailSize = gallerySize.doubleValue
        gallery.setThumbnailSize(gallerySize.doubleValue)
    }
    @objc private func changeSelectionMode() {
        gallery.setSelectionMode(selectionToggle.state == .on)
        updateGallerySelection()
    }
    private func updateGallerySelection() {
        guard galleryVisible else { return }
        let count = gallery.selectedIndices.count
        compareButton.isEnabled = count == 2 && !exporting && !scanningFolder
        batchButton.isEnabled = count > 0 && !exporting && !scanningFolder
        if files.isEmpty && !scanningFolder {
            status.stringValue = search.stringValue.isEmpty ? "Žádné obrázky" : "Žádné výsledky hledání"
            return
        }
        status.stringValue = "Galerie · \(files.count) obrázků · vybráno \(count)" + (scanningFolder ? " · načítám složku…" : "")
    }
    @objc func exportSelected() {
        guard !scanningFolder else { return }
        stopSlideshow()
        let urls = actionURLs
        if !urls.isEmpty { chooseBatchExport(urls) { _ in } }
    }

    @discardableResult func selectAllGalleryIfVisible() -> Bool {
        guard galleryVisible, search.currentEditor() == nil, window?.attachedSheet == nil else { return false }
        selectAllGallery()
        return true
    }

    @objc func selectAllGallery() {
        guard galleryVisible, !exporting, !scanningFolder else { return }
        selectionToggle.state = .on
        gallery.setSelectionMode(true)
        gallery.selectAllImages()
        gallery.focus()
    }

    private func chooseBatchExport(_ sources: [URL], completion: @escaping (Bool) -> Void) {
        guard !sources.isEmpty, !exporting, let window, window.attachedSheet == nil else { completion(false); return }
        let dialog = NSAlert()
        dialog.alertStyle = .informational
        dialog.messageText = "Operace s vybranými obrázky"
        dialog.informativeText = "Vybráno \(sources.count) obrázků. Rotace se provede před změnou rozměrů. Výsledky se uloží jako kopie."
        let confirm = dialog.addButton(withTitle: "Provést")
        dialog.addButton(withTitle: "Zrušit")
        let options = ExportOptionsView(batch: true)
        options.validationChanged = { [weak confirm] valid in confirm?.isEnabled = valid }
        dialog.accessoryView = options
        dialog.beginSheetModal(for: window) { [weak self] response in
            dialog.window.orderOut(nil)
            guard let self, response == .alertFirstButtonReturn, options.validResize else { completion(false); return }
            // Continue only once AppKit has detached the options sheet.
            DispatchQueue.main.async {
                let currentDirectory = sources[0].deletingLastPathComponent()
                switch options.destination {
                case .currentFolder:
                    self.runBatch(sources: sources, directory: currentDirectory, options: options, completion: completion)
                case .newSubfolder:
                    let folder = currentDirectory.appendingPathComponent("Image Viewer export-" + UUID().uuidString.prefix(8))
                    self.runBatch(sources: sources, directory: folder, options: options, createDirectory: true, completion: completion)
                case .chosenFolder:
                    let panel = NSOpenPanel()
                    panel.title = "Cílová složka pro upravené kopie"
                    panel.prompt = "Uložit sem"
                    panel.canChooseDirectories = true; panel.canChooseFiles = false
                    panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
                    panel.directoryURL = currentDirectory
                    panel.beginSheetModal(for: window) { response in
                        let destination = panel.url
                        panel.orderOut(nil)
                        guard response == .OK, let destination else { completion(false); return }
                        DispatchQueue.main.async {
                            self.runBatch(sources: sources, directory: destination, options: options, completion: completion)
                        }
                    }
                }
            }
        }
    }

    private func runBatch(sources: [URL], directory: URL, options: ExportOptionsView, createDirectory: Bool = false, completion: @escaping (Bool) -> Void) {
        guard let window else { completion(false); return }
        exporting = true
        let format = options.format, settings = options.settings, resize = options.resizeTo, keepAspect = options.keepAspect
        let histories = edits
        let operations = options.operations, keepOriginalFormat = options.keepOriginalFormat, onlyReduce = options.onlyReduce
        let folder = directory
        let progress = Progress(totalUnitCount: Int64(sources.count))
        let sheet = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 430, height: 130), styleMask: [.titled], backing: .buffered, defer: false)
        sheet.title = "Dávkový export"
        let label = NSTextField(labelWithString: "Připravuji export…")
        label.frame = NSRect(x: 20, y: 80, width: 390, height: 20)
        let bar = NSProgressIndicator(frame: NSRect(x: 20, y: 54, width: 390, height: 16))
        bar.isIndeterminate = false; bar.minValue = 0; bar.maxValue = Double(sources.count)
        let cancel = ActionButton(title: "Zastavit po aktuální fotce") { progress.cancel() }
        cancel.frame = NSRect(x: 170, y: 12, width: 240, height: 30)
        for view in [label, bar, cancel] { sheet.contentView?.addSubview(view) }
        window.beginSheet(sheet)
        let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
            bar.doubleValue = Double(progress.completedUnitCount)
            label.stringValue = "Hotovo \(progress.completedUnitCount) / \(sources.count)"
        }
        RunLoop.main.add(timer, forMode: .common)
        cancelPreviewWork()
        let previewQueue = queue
        let fastQueue = quickQueue, neighborQueue = preloadQueue
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            previewQueue.waitUntilAllOperationsAreFinished()
                fastQueue.waitUntilAllOperationsAreFinished()
                neighborQueue.waitUntilAllOperationsAreFinished()
            let result = Result { try BatchExporter.write(sources: sources, histories: histories, directory: folder, format: format, settings: settings, resize: resize, keepAspect: keepAspect, progress: progress, operations: operations, createDirectory: createDirectory, keepOriginalFormat: keepOriginalFormat, onlyReduce: onlyReduce) }
            DispatchQueue.main.async { [self] in
                timer.invalidate(); window.endSheet(sheet); sheet.orderOut(nil); exporting = false
                updateViewControls()
                var complete = false
                let alert = NSAlert()
                switch result {
                case .success(let batch):
                    for source in batch.saved.keys where edits[source] == histories[source] { savedEdits[source] = histories[source] ?? [] }
                    complete = batch.saved.count == sources.count && !batch.cancelled && batch.failures.isEmpty
                    alert.messageText = batch.cancelled ? "Export zastaven" : "Export dokončen"
                    alert.informativeText = "Uloženo \(batch.saved.count) / \(sources.count) obrázků.\n\(folder.path)" + (batch.failures.isEmpty ? "" : "\n\nChyby:\n" + batch.failures.joined(separator: "\n"))
                case .failure(let error):
                    alert.messageText = "Export selhal"; alert.informativeText = error.localizedDescription
                }
                alert.addButton(withTitle: "Hotovo")
                alert.addButton(withTitle: "Zobrazit ve Finderu")
                gallery.invalidateThumbnails()
                refreshCollection()
                alert.beginSheetModal(for: window) { response in
                    alert.window.orderOut(nil)
                    if response == .alertSecondButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                    completion(complete)
                }
            }
        }
    }

    @objc func startSlideshow() {
        guard files.count > 1, !exporting, let window, window.attachedSheet == nil else { return }
        stopSlideshow()
        let alert = NSAlert()
        alert.messageText = "Prezentace obrázků"
        alert.informativeText = "Interval v sekundách (1–60). Prezentace poběží přes celou obrazovku. Esc ji ukončí."
        let field = NSTextField(string: String(Int(preferences.slideshowInterval)))
        field.frame = NSRect(x: 0, y: 0, width: 180, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Spustit"); alert.addButton(withTitle: "Zrušit")
        alert.beginSheetModal(for: window) { [weak self] response in
            alert.window.orderOut(nil)
            guard let self, response == .alertFirstButtonReturn else { return }
            guard let interval = Double(field.stringValue), interval.isFinite, (1...60).contains(interval) else {
                self.report("Neplatný interval", "Zadejte číslo od 1 do 60 sekund."); return
            }
            self.preferences.slideshowInterval = interval
            self.setGalleryVisible(false)
            self.canvas.cancelCrop()
            self.slideshowEnteredFullscreen = !window.styleMask.contains(.fullScreen)
            if self.slideshowEnteredFullscreen { window.toggleFullScreen(nil) }
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                guard let self, !self.loadingImage, !self.canvas.isComparing, window.attachedSheet == nil else { return }
                self.navigate(1)
            }
            self.slideTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }
    @objc func stopSlideshow() {
        slideTimer?.invalidate(); slideTimer = nil
        if slideshowEnteredFullscreen, window?.styleMask.contains(.fullScreen) == true { window?.toggleFullScreen(nil) }
        slideshowEnteredFullscreen = false
    }
    func windowDidExitFullScreen(_ notification: Notification) {
        slideshowEnteredFullscreen = false; slideTimer?.invalidate(); slideTimer = nil
    }

    @objc func trashCurrent() {
        guard !galleryVisible, !exporting, !scanningFolder, files.indices.contains(index), let window, window.attachedSheet == nil else { return }
        stopSlideshow()
        let source = files[index]
        let alert = NSAlert()
        alert.messageText = "Přesunout obrázek do koše?"
        alert.informativeText = source.lastPathComponent + "\nSoubor lze vrátit příkazem Vrátit poslední obrázek z koše."
        alert.addButton(withTitle: "Do koše"); alert.addButton(withTitle: "Zrušit")
        let token = generation
        alert.beginSheetModal(for: window) { [weak self] response in
            alert.window.orderOut(nil)
            guard let self, response == .alertFirstButtonReturn, self.generation == token else { return }
            do {
                var trashed: NSURL?
                try FileManager.default.trashItem(at: source, resultingItemURL: &trashed)
                if let trashed {
                    self.trashHistory.append((self.collectionID, source, trashed as URL, self.edits[source] ?? [], self.savedEdits[source]))
                }
                self.edits[source] = nil; self.savedEdits[source] = nil
                self.cache.removeObject(forKey: source as NSURL)
                self.gallery.invalidateThumbnails()
                self.replaceCollection(self.allFiles.filter { $0 != source }, fallbackIndex: self.index)
                if self.files.isEmpty { self.setGalleryVisible(true) }
            } catch { self.report("Přesun do koše selhal", error.localizedDescription) }
        }
    }
    @objc func restoreFromTrash() {
        guard !exporting, let last = trashHistory.last, window?.attachedSheet == nil else { return }
        stopSlideshow()
        let sameFolder = collectionID == last.collection || directory == ImageFolder.canonicalURL(last.original.deletingLastPathComponent())
        if sameFolder { restoreLastTrash(switchFolder: false) }
        else {
            prepareToLeave { [weak self] allowed in
                if allowed { self?.restoreLastTrash(switchFolder: true) }
            }
        }
    }
    private func restoreLastTrash(switchFolder: Bool) {
        guard let last = trashHistory.last else { return }
        do {
            try FileManager.default.moveItem(at: last.trashed, to: last.original)
            trashHistory.removeLast()
            gallery.invalidateThumbnails()
            if switchFolder {
                openConfirmed([last.original], restoredEdits: last.edits, restoredSaved: last.saved)
            } else {
                edits[last.original] = last.edits
                savedEdits[last.original] = last.saved
                replaceCollection((allFiles + [last.original]).sorted(by: ImageFolder.namePrecedes))
            }
        } catch { report("Obnovení z koše selhalo", error.localizedDescription) }
    }
    private func clearDetail(message: String) {
        generation = UUID()
        cancelPreviewWork(); loadingImage = false
        canvas.image = nil; canvas.originalImage = nil; canvas.endComparison()
        currentMetadata = nil; currentSize = nil; copyExifButton.isEnabled = false
        imageDetails.stringValue = ""; canvas.message = message
        status.stringValue = message; infoText.string = ""
        window?.title = directory?.lastPathComponent ?? "Image Viewer"
        window?.representedURL = directory
        updateButtons()
    }
}

private final class ActionButton: NSButton {
    private let handler: () -> Void
    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(frame: .zero)
        self.title = title; bezelStyle = .rounded
        target = self; action = #selector(invoke)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func invoke() { handler() }
}
