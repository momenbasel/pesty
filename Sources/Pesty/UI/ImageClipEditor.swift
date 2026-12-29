import AppKit

@MainActor
final class ImageClipEditorController: NSObject, NSWindowDelegate {
    enum Tool: Int, CaseIterable {
        case blackout = 0
        case pixelate = 1
        case crop = 2
    }

    enum SaveMode: Equatable {
        case replace
        case copy
    }

    struct Result {
        let pngData: Data
        let mode: SaveMode
    }

    private let sourceImage: CGImage
    private let isFileBacked: Bool
    let panel: NSPanel
    private let canvas: ImageEditorCanvasView
    private let toolControl: NSSegmentedControl
    private let undoButton: NSButton
    private let redoButton: NSButton
    private let resetButton: NSButton
    private let copySaveButton: NSButton
    private let saveButton: NSButton
    private let statsLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")

    private var history: ImageEditHistory
    private var activeTool: Tool
    private var result: Result?

    init(image: CGImage, title: String, isFileBacked: Bool = false,
         initialState: ImageEditState = ImageEditState(),
         initialTool: Tool = .blackout) {
        sourceImage = image
        self.isFileBacked = isFileBacked
        history = ImageEditHistory(initialState)
        activeTool = initialTool

        panel = ImageEditorPanel(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 640),
            styleMask: [.titled, .closable, .resizable, .utilityWindow, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        canvas = ImageEditorCanvasView(sourceImage: image, state: initialState, tool: initialTool)
        toolControl = NSSegmentedControl()
        undoButton = NSButton()
        redoButton = NSButton()
        resetButton = NSButton()
        copySaveButton = NSButton()
        saveButton = NSButton()

        super.init()
        configurePanel(title: title)
        buildInterface()
        wireCanvas()
        syncUI()
    }

    func run() -> Result? {
        NSApp.activate(ignoringOtherApps: true)
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(canvas)

        NSApp.runModal(for: panel)
        panel.orderOut(nil)
        return result
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        finish(with: nil)
        return false
    }

    private func configurePanel(title: String) {
        panel.delegate = self
        panel.title = title
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.modalPanel.rawValue + 1)
        panel.minSize = NSSize(width: 780, height: 480)
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        if let editorPanel = panel as? ImageEditorPanel {
            editorPanel.onKeyEquivalent = { [weak self] event in
                self?.handleKeyEquivalent(event) ?? false
            }
        }
    }

    private func buildInterface() {
        let effect = NSVisualEffectView()
        effect.material = .sheet
        effect.blendingMode = .withinWindow
        effect.state = .active
        panel.contentView = effect

        let content = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(content)

        let cancelButton = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancel))
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"

        configureToolControl()
        configureActionButton(undoButton, symbol: "arrow.uturn.backward",
                              tooltip: String(localized: "Undo (⌘Z)"), action: #selector(undo))
        configureActionButton(redoButton, symbol: "arrow.uturn.forward",
                              tooltip: String(localized: "Redo (⇧⌘Z)"), action: #selector(redo))
        configureActionButton(resetButton, symbol: "arrow.counterclockwise",
                              tooltip: String(localized: "Reset Image Edits"), action: #selector(resetEdits))

        let historyButtons = NSStackView(views: [undoButton, redoButton, resetButton])
        historyButtons.orientation = .horizontal
        historyButtons.spacing = 6

        let centerControls = NSStackView(views: [toolControl, historyButtons])
        centerControls.orientation = .horizontal
        centerControls.alignment = .centerY
        centerControls.spacing = 12

        copySaveButton.title = String(localized: "Save as Copy")
        copySaveButton.target = self
        copySaveButton.action = #selector(saveAsCopy)
        copySaveButton.bezelStyle = .rounded
        copySaveButton.toolTip = String(localized: "Save as Copy (⇧⌘↩)")

        saveButton.title = String(localized: "Save")
        saveButton.target = self
        saveButton.action = #selector(saveReplace)
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        saveButton.keyEquivalentModifierMask = [.command]
        saveButton.bezelColor = .controlAccentColor
        saveButton.toolTip = String(localized: "Save (⌘↩)")

        let saveButtons = NSStackView(views: [copySaveButton, saveButton])
        saveButtons.orientation = .horizontal
        saveButtons.spacing = 8

        let leadingSpacer = flexibleSpacer()
        let trailingSpacer = flexibleSpacer()
        let toolbar = NSStackView(views: [cancelButton, leadingSpacer, centerControls, trailingSpacer, saveButtons])
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 10

        canvas.translatesAutoresizingMaskIntoConstraints = false
        canvas.wantsLayer = true
        canvas.layer?.cornerRadius = 10
        canvas.layer?.masksToBounds = true

        statsLabel.font = .systemFont(ofSize: 12.5, weight: .regular)
        statsLabel.textColor = .secondaryLabelColor
        statsLabel.lineBreakMode = .byTruncatingTail
        statsLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        hintLabel.font = .systemFont(ofSize: 12, weight: .regular)
        hintLabel.textColor = .secondaryLabelColor.withAlphaComponent(0.8)
        hintLabel.alignment = .right
        hintLabel.lineBreakMode = .byTruncatingTail
        hintLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let footer = NSStackView(views: [statsLabel, flexibleSpacer(), hintLabel])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 12

        for view in [toolbar, canvas, footer] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }

        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 16),
            content.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -16),
            content.topAnchor.constraint(equalTo: effect.topAnchor, constant: 14),
            content.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -14),

            toolbar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            toolbar.topAnchor.constraint(equalTo: content.topAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 36),

            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            canvas.topAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: 12),
            canvas.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -10),
            canvas.heightAnchor.constraint(greaterThanOrEqualToConstant: 320),

            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 4),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -4),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 18)
        ])

        leadingSpacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 8).isActive = true
        trailingSpacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 8).isActive = true
    }

    private func configureToolControl() {
        toolControl.segmentCount = 3
        toolControl.trackingMode = .selectOne
        toolControl.segmentStyle = .rounded
        toolControl.controlSize = .regular
        toolControl.target = self
        toolControl.action = #selector(toolChanged)

        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        let specs: [(Tool, String, String, String)] = [
            (.blackout, String(localized: "Blackout"), "rectangle.fill", String(localized: "Blackout (1)")),
            (.pixelate, String(localized: "Pixelate"), "squareshape.split.3x3", String(localized: "Pixelate (2)")),
            (.crop, String(localized: "Crop"), "crop", String(localized: "Crop (3)"))
        ]
        for (tool, label, symbol, tooltip) in specs {
            let index = tool.rawValue
            toolControl.setLabel(label, forSegment: index)
            if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
                .withSymbolConfiguration(config) {
                image.isTemplate = true
                toolControl.setImage(image, forSegment: index)
                toolControl.setImageScaling(.scaleProportionallyDown, forSegment: index)
            }
            toolControl.setToolTip(tooltip, forSegment: index)
        }
        toolControl.selectedSegment = activeTool.rawValue
    }

    private func configureActionButton(_ button: NSButton, symbol: String, tooltip: String, action: Selector) {
        button.bezelStyle = .rounded
        button.bezelColor = .controlBackgroundColor
        button.contentTintColor = .labelColor
        button.target = self
        button.action = action
        button.toolTip = tooltip
        button.setAccessibilityLabel(tooltip)
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)?
            .withSymbolConfiguration(config)
        button.image?.isTemplate = true
        button.imagePosition = .imageOnly
        button.widthAnchor.constraint(equalToConstant: 34).isActive = true
        button.heightAnchor.constraint(equalToConstant: 30).isActive = true
    }

    private func flexibleSpacer() -> NSView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return spacer
    }

    private func wireCanvas() {
        canvas.onCommitState = { [weak self] next in
            guard let self else { return }
            self.history.commit(next)
            self.syncUI()
        }
        canvas.onLiveStateChange = { [weak self] live in
            self?.updateStatus(for: live)
        }
        canvas.onSelectionChange = { [weak self] in
            self?.updateHint()
        }
        canvas.onToolShortcut = { [weak self] tool in
            self?.selectTool(tool)
        }
        canvas.onCancel = { [weak self] in
            self?.cancel()
        }
    }

    private func selectTool(_ tool: Tool) {
        guard activeTool != tool else { return }
        activeTool = tool
        toolControl.selectedSegment = tool.rawValue
        canvas.setTool(tool)
        updateHint()
    }

    private func syncUI() {
        canvas.setState(history.current)
        undoButton.isEnabled = history.canUndo
        redoButton.isEnabled = history.canRedo
        resetButton.isEnabled = history.current.hasChanges
        saveButton.isEnabled = history.current.hasChanges
        copySaveButton.isEnabled = history.current.hasChanges
        updateStatus(for: history.current)
        updateHint()
    }

    private func updateStatus(for state: ImageEditState) {
        let fullW = sourceImage.width
        let fullH = sourceImage.height
        let out = state.outputPixelSize(for: CGSize(width: fullW, height: fullH))

        var parts: [String] = []
        if out.width != fullW || out.height != fullH {
            parts.append("\(fullW) × \(fullH) px → \(out.width) × \(out.height) px")
        } else {
            parts.append("\(fullW) × \(fullH) px")
        }

        let count = state.redactions.count
        if count == 1 {
            parts.append(String(localized: "\(count) redaction"))
        } else if count > 1 {
            parts.append(String(localized: "\(count) redactions"))
        }

        if isFileBacked {
            parts.append(String(localized: "Original file stays unchanged"))
        }

        statsLabel.stringValue = parts.joined(separator: "  ·  ")
    }

    private func updateHint() {
        if canvas.selectedRedactionID != nil {
            hintLabel.stringValue = String(localized: "Press ⌫ to remove selection")
            return
        }
        switch activeTool {
        case .blackout:
            hintLabel.stringValue = String(localized: "Drag over areas to cover them")
        case .pixelate:
            hintLabel.stringValue = String(localized: "Drag over areas to pixelate them")
        case .crop:
            hintLabel.stringValue = String(localized: "Drag edges to crop · double-click to reset")
        }
    }

    private func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        if event.keyCode == 53, canvas.cancelActiveDrag() {
            return true
        }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if flags == .command, chars == "z" {
            if history.canUndo { undo() }
            return true
        }
        if flags == [.command, .shift], chars == "z" {
            if history.canRedo { redo() }
            return true
        }
        if flags == .command, event.keyCode == 36 || event.keyCode == 76 {
            if history.current.hasChanges { saveReplace() }
            return true
        }
        if flags == [.command, .shift], event.keyCode == 36 || event.keyCode == 76 {
            if history.current.hasChanges { saveAsCopy() }
            return true
        }
        return false
    }

    @objc private func toolChanged() {
        guard let tool = Tool(rawValue: toolControl.selectedSegment) else { return }
        selectTool(tool)
        panel.makeFirstResponder(canvas)
    }

    @objc private func undo() {
        guard history.undo() else { return }
        canvas.clearSelection()
        syncUI()
    }

    @objc private func redo() {
        guard history.redo() else { return }
        canvas.clearSelection()
        syncUI()
    }

    @objc private func resetEdits() {
        guard history.current.hasChanges else { return }
        history.reset()
        canvas.clearSelection()
        syncUI()
    }

    @objc private func cancel() {
        finish(with: nil)
    }

    @objc private func saveReplace() {
        exportAndFinish(mode: .replace)
    }

    @objc private func saveAsCopy() {
        exportAndFinish(mode: .copy)
    }

    private func exportAndFinish(mode: SaveMode) {
        guard history.current.hasChanges,
              let rendered = ImageRedactor.render(sourceImage, state: history.current),
              let data = ImageRedactor.pngData(from: rendered) else { return }
        finish(with: Result(pngData: data, mode: mode))
    }

    private func finish(with value: Result?) {
        result = value
        panel.orderOut(nil)
        NSApp.stopModal()
    }
}

private final class ImageEditorPanel: NSPanel {
    var onKeyEquivalent: ((NSEvent) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKeyEquivalent?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
private final class ImageEditorCanvasView: NSView {
    private enum DragSession {
        case newRedaction(startNormalized: CGPoint, currentNormalized: CGPoint, moved: Bool)
        case adjustCrop(handle: CropHandle, initialCrop: CGRect, startPoint: CGPoint, currentCrop: CGRect)
        case drawCrop(startNormalized: CGPoint, currentNormalized: CGPoint)
    }

    private static let canvasPadding: CGFloat = 24
    private static let handleHitRadius: CGFloat = 14
    private static let dragThreshold: CGFloat = 4
    private static let deleteBadgeSize: CGFloat = 20

    private let previewSource: CGImage
    private let fullImageSize: CGSize
    private var state: ImageEditState
    private var tool: ImageClipEditorController.Tool
    private var renderedPreview: NSImage?
    private var drag: DragSession?
    private var trackingArea: NSTrackingArea?

    private(set) var selectedRedactionID: UUID?

    var onCommitState: ((ImageEditState) -> Void)?
    var onLiveStateChange: ((ImageEditState) -> Void)?
    var onSelectionChange: (() -> Void)?
    var onToolShortcut: ((ImageClipEditorController.Tool) -> Void)?
    var onCancel: (() -> Void)?

    init(sourceImage: CGImage, state: ImageEditState, tool: ImageClipEditorController.Tool) {
        previewSource = ImageRedactor.previewImage(from: sourceImage, maxSide: 1600)
        fullImageSize = CGSize(width: sourceImage.width, height: sourceImage.height)
        self.state = state
        self.tool = tool
        super.init(frame: .zero)
        rebuildPreview()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    func setState(_ newState: ImageEditState) {
        state = newState
        if let selectedRedactionID, !state.redactions.contains(where: { $0.id == selectedRedactionID }) {
            self.selectedRedactionID = nil
        }
        rebuildPreview()
        needsDisplay = true
    }

    func setTool(_ newTool: ImageClipEditorController.Tool) {
        guard tool != newTool else { return }
        drag = nil
        tool = newTool
        if tool == .crop { clearSelection() }
        rebuildPreview()
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    func clearSelection() {
        guard selectedRedactionID != nil else { return }
        selectedRedactionID = nil
        onSelectionChange?()
        needsDisplay = true
    }

    @discardableResult
    func cancelActiveDrag() -> Bool {
        guard drag != nil else { return false }
        drag = nil
        rebuildPreview()
        onLiveStateChange?(state)
        needsDisplay = true
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    /// Active normalized viewport shown on the canvas: full image in Crop mode,
    /// cropped region in Blackout/Pixelate mode so details are easy to redact.
    private var activeViewport: CGRect {
        tool == .crop ? ImageEditState.fullCrop : state.cropRect
    }

    private var activeCropRect: CGRect {
        switch drag {
        case .adjustCrop(_, _, _, let current):
            return current
        case .drawCrop(let start, let current):
            let rect = ImageRedactor.normalizedRect(from: start, to: current)
            return rect.width >= minimumCropSize.width && rect.height >= minimumCropSize.height
                ? rect : state.cropRect
        default:
            return state.cropRect
        }
    }

    private var minimumCropSize: CGSize {
        let minPixels: CGFloat = 16
        return CGSize(
            width: min(1, minPixels / max(1, fullImageSize.width)),
            height: min(1, minPixels / max(1, fullImageSize.height))
        )
    }

    private var imageFrame: CGRect {
        let inset = bounds.insetBy(dx: Self.canvasPadding, dy: Self.canvasPadding)
        guard inset.width > 1, inset.height > 1 else { return .zero }
        let viewport = activeViewport
        let aspectW = max(1, fullImageSize.width * viewport.width)
        let aspectH = max(1, fullImageSize.height * viewport.height)
        let scale = min(inset.width / aspectW, inset.height / aspectH)
        let drawW = aspectW * scale
        let drawH = aspectH * scale
        return CGRect(
            x: inset.midX - drawW / 2,
            y: inset.midY - drawH / 2,
            width: drawW,
            height: drawH
        )
    }

    private func viewRect(forNormalizedImageRect rect: CGRect) -> CGRect {
        let mapped = ImageRedactor.mapImageToViewport(rect, viewport: activeViewport)
        let frame = imageFrame
        return CGRect(
            x: frame.minX + mapped.minX * frame.width,
            y: frame.minY + mapped.minY * frame.height,
            width: mapped.width * frame.width,
            height: mapped.height * frame.height
        )
    }

    private func normalizedImagePoint(from viewPoint: CGPoint, clamp: Bool = true) -> CGPoint {
        let frame = imageFrame
        guard frame.width > 0, frame.height > 0 else { return .zero }
        var vx = (viewPoint.x - frame.minX) / frame.width
        var vy = (viewPoint.y - frame.minY) / frame.height
        if clamp {
            vx = min(1, max(0, vx))
            vy = min(1, max(0, vy))
        }
        let vp = activeViewport
        return CGPoint(x: vp.minX + vx * vp.width, y: vp.minY + vy * vp.height)
    }

    private func rebuildPreview(livePixelateRect: CGRect? = nil) {
        var previewState = ImageEditState(
            cropRect: activeViewport,
            redactions: state.redactions
        )
        if let livePixelateRect, livePixelateRect.width > 0, livePixelateRect.height > 0 {
            previewState.redactions.append(ImageRedaction(rect: livePixelateRect, style: .pixelate))
        }
        if let cg = ImageRedactor.render(previewSource, state: previewState) {
            renderedPreview = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        drawBackdrop()
        let frame = imageFrame
        guard frame.width > 0, frame.height > 0 else { return }

        drawCheckerboard(in: frame)

        if let renderedPreview {
            renderedPreview.draw(
                in: frame,
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: [.interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)]
            )
        }

        if tool != .crop {
            drawRedactionOverlays(in: frame)
        } else {
            drawCropOverlay(in: frame)
        }
    }

    private func drawBackdrop() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let bg = isDark ? NSColor(white: 0.11, alpha: 1) : NSColor(white: 0.90, alpha: 1)
        bg.setFill()
        bounds.fill()

        let border = isDark ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.12)
        border.setStroke()
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        path.lineWidth = 1
        path.stroke()
    }

    private func drawCheckerboard(in rect: CGRect) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
        NSColor.white.setFill()
        rect.fill()

        NSColor(white: 0.87, alpha: 1).setFill()
        let square: CGFloat = 8
        let cols = Int(ceil(rect.width / square))
        let rows = Int(ceil(rect.height / square))
        for row in 0..<rows {
            for col in 0..<cols where (row + col).isMultiple(of: 2) {
                CGRect(
                    x: rect.minX + CGFloat(col) * square,
                    y: rect.minY + CGFloat(row) * square,
                    width: square,
                    height: square
                ).fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawRedactionOverlays(in frame: CGRect) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: frame).addClip()

        if case let .newRedaction(start, current, true) = drag {
            let draftNorm = ImageRedactor.normalizedRect(from: start, to: current, clampedTo: activeViewport)
            let draftView = viewRect(forNormalizedImageRect: draftNorm)
            if draftView.width >= 1, draftView.height >= 1 {
                if tool == .blackout {
                    NSColor.black.setFill()
                    draftView.fill()
                }
                NSColor.white.withAlphaComponent(0.9).setStroke()
                let outline = NSBezierPath(rect: draftView.insetBy(dx: 0.5, dy: 0.5))
                outline.lineWidth = 1.5
                outline.stroke()
            }
        }

        if let selectedRedactionID,
           let selected = state.redactions.first(where: { $0.id == selectedRedactionID }) {
            let rect = viewRect(forNormalizedImageRect: selected.rect)
            let path = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
            path.lineWidth = 2
            path.setLineDash([5, 3], count: 2, phase: 0)
            NSColor.controlAccentColor.setStroke()
            path.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()

        if let badge = selectedDeleteBadgeRect() {
            let circle = NSBezierPath(ovalIn: badge)
            NSColor.systemRed.setFill()
            circle.fill()
            NSColor.white.setStroke()
            circle.lineWidth = 1.5
            circle.stroke()

            let cross = NSBezierPath()
            let inset: CGFloat = 6
            cross.move(to: CGPoint(x: badge.minX + inset, y: badge.minY + inset))
            cross.line(to: CGPoint(x: badge.maxX - inset, y: badge.maxY - inset))
            cross.move(to: CGPoint(x: badge.maxX - inset, y: badge.minY + inset))
            cross.line(to: CGPoint(x: badge.minX + inset, y: badge.maxY - inset))
            cross.lineWidth = 1.8
            cross.lineCapStyle = .round
            NSColor.white.setStroke()
            cross.stroke()
        }
    }

    private func selectedDeleteBadgeRect() -> CGRect? {
        guard tool != .crop,
              let selectedRedactionID,
              let selected = state.redactions.first(where: { $0.id == selectedRedactionID }) else { return nil }
        let rect = viewRect(forNormalizedImageRect: selected.rect)
        let size = Self.deleteBadgeSize
        let x = min(bounds.maxX - size - 4, max(4, rect.maxX - size / 2))
        let y = min(bounds.maxY - size - 4, max(4, rect.minY - size / 2))
        return CGRect(x: x, y: y, width: size, height: size)
    }

    private func drawCropOverlay(in frame: CGRect) {
        let cropView = viewRect(forNormalizedImageRect: activeCropRect)

        // Dim everything outside the crop rectangle.
        let scrim = NSBezierPath(rect: frame)
        scrim.appendRect(cropView)
        scrim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.58).setFill()
        scrim.fill()

        // Rule-of-thirds grid while dragging or when cropped.
        if drag != nil || state.isCropped {
            let grid = NSBezierPath()
            for step in 1...2 {
                let f = CGFloat(step) / 3.0
                let x = cropView.minX + cropView.width * f
                let y = cropView.minY + cropView.height * f
                grid.move(to: CGPoint(x: x, y: cropView.minY))
                grid.line(to: CGPoint(x: x, y: cropView.maxY))
                grid.move(to: CGPoint(x: cropView.minX, y: y))
                grid.line(to: CGPoint(x: cropView.maxX, y: y))
            }
            NSColor.white.withAlphaComponent(0.40).setStroke()
            grid.lineWidth = 0.75
            grid.stroke()
        }

        // Outer dark halo + crisp white crop frame.
        NSColor.black.withAlphaComponent(0.55).setStroke()
        let shadowBorder = NSBezierPath(rect: cropView.insetBy(dx: -0.5, dy: -0.5))
        shadowBorder.lineWidth = 2.5
        shadowBorder.stroke()

        NSColor.white.setStroke()
        let border = NSBezierPath(rect: cropView)
        border.lineWidth = 1.5
        border.stroke()

        drawCropHandles(around: cropView)
    }

    private func drawCropHandles(around rect: CGRect) {
        let arm = min(18, max(8, min(rect.width, rect.height) * 0.25))
        let edgeBar = min(22, max(10, min(rect.width, rect.height) * 0.22))
        let handles = NSBezierPath()
        handles.lineCapStyle = .round
        handles.lineJoinStyle = .round

        // Four L-shaped corners.
        handles.move(to: CGPoint(x: rect.minX, y: rect.minY + arm))
        handles.line(to: CGPoint(x: rect.minX, y: rect.minY))
        handles.line(to: CGPoint(x: rect.minX + arm, y: rect.minY))

        handles.move(to: CGPoint(x: rect.maxX - arm, y: rect.minY))
        handles.line(to: CGPoint(x: rect.maxX, y: rect.minY))
        handles.line(to: CGPoint(x: rect.maxX, y: rect.minY + arm))

        handles.move(to: CGPoint(x: rect.maxX, y: rect.maxY - arm))
        handles.line(to: CGPoint(x: rect.maxX, y: rect.maxY))
        handles.line(to: CGPoint(x: rect.maxX - arm, y: rect.maxY))

        handles.move(to: CGPoint(x: rect.minX + arm, y: rect.maxY))
        handles.line(to: CGPoint(x: rect.minX, y: rect.maxY))
        handles.line(to: CGPoint(x: rect.minX, y: rect.maxY - arm))

        // Four edge midpoints when the crop box is big enough to keep them distinct.
        if rect.width > arm * 3 {
            handles.move(to: CGPoint(x: rect.midX - edgeBar / 2, y: rect.minY))
            handles.line(to: CGPoint(x: rect.midX + edgeBar / 2, y: rect.minY))
            handles.move(to: CGPoint(x: rect.midX - edgeBar / 2, y: rect.maxY))
            handles.line(to: CGPoint(x: rect.midX + edgeBar / 2, y: rect.maxY))
        }
        if rect.height > arm * 3 {
            handles.move(to: CGPoint(x: rect.minX, y: rect.midY - edgeBar / 2))
            handles.line(to: CGPoint(x: rect.minX, y: rect.midY + edgeBar / 2))
            handles.move(to: CGPoint(x: rect.maxX, y: rect.midY - edgeBar / 2))
            handles.line(to: CGPoint(x: rect.maxX, y: rect.midY + edgeBar / 2))
        }

        NSColor.black.withAlphaComponent(0.55).setStroke()
        handles.lineWidth = 5.5
        handles.stroke()

        NSColor.white.setStroke()
        handles.lineWidth = 3.2
        handles.stroke()
    }

    // MARK: - Pointer interaction

    override func mouseMoved(with event: NSEvent) {
        updateCursor(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        if drag == nil { NSCursor.arrow.set() }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)

        if tool == .crop {
            if event.clickCount == 2, state.isCropped {
                var next = state
                next.cropRect = ImageEditState.fullCrop
                onCommitState?(next)
                return
            }
            if let handle = hitTestCropHandle(at: point) {
                drag = .adjustCrop(handle: handle, initialCrop: state.cropRect,
                                   startPoint: point, currentCrop: state.cropRect)
                if handle == .inside { NSCursor.closedHand.set() }
                needsDisplay = true
                return
            }
            if imageFrame.insetBy(dx: -10, dy: -10).contains(point) {
                let norm = normalizedImagePoint(from: point)
                drag = .drawCrop(startNormalized: norm, currentNormalized: norm)
                needsDisplay = true
            }
            return
        }

        // Delete badge on the currently selected redaction.
        if let badge = selectedDeleteBadgeRect(), badge.insetBy(dx: -4, dy: -4).contains(point) {
            deleteSelectedRedaction()
            return
        }

        guard imageFrame.insetBy(dx: -8, dy: -8).contains(point) else {
            clearSelection()
            return
        }
        let norm = normalizedImagePoint(from: point)
        drag = .newRedaction(startNormalized: norm, currentNormalized: norm, moved: false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let point = convert(event.locationInWindow, from: nil)

        switch drag {
        case let .newRedaction(startNorm, _, moved):
            let currentNorm = normalizedImagePoint(from: point)
            let startView = viewRect(forNormalizedImageRect: CGRect(origin: startNorm, size: .zero)).origin
            let dist = hypot(point.x - startView.x, point.y - startView.y)
            let didMove = moved || dist >= Self.dragThreshold
            self.drag = .newRedaction(startNormalized: startNorm, currentNormalized: currentNorm, moved: didMove)
            if didMove {
                if selectedRedactionID != nil { clearSelection() }
                if tool == .pixelate {
                    let rect = ImageRedactor.normalizedRect(from: startNorm, to: currentNorm, clampedTo: activeViewport)
                    rebuildPreview(livePixelateRect: rect)
                }
                needsDisplay = true
            }

        case let .adjustCrop(handle, initialCrop, startPoint, _):
            let frame = imageFrame
            guard frame.width > 0, frame.height > 0 else { return }
            let delta = CGSize(
                width: (point.x - startPoint.x) / frame.width,
                height: (point.y - startPoint.y) / frame.height
            )
            let updated = ImageRedactor.adjustedCropRect(
                from: initialCrop,
                handle: handle,
                delta: delta,
                minNormalizedSize: minimumCropSize
            )
            self.drag = .adjustCrop(handle: handle, initialCrop: initialCrop,
                                    startPoint: startPoint, currentCrop: updated)
            var live = state
            live.cropRect = updated
            onLiveStateChange?(live)
            needsDisplay = true

        case let .drawCrop(startNorm, _):
            let currentNorm = normalizedImagePoint(from: point)
            self.drag = .drawCrop(startNormalized: startNorm, currentNormalized: currentNorm)
            var live = state
            live.cropRect = activeCropRect
            onLiveStateChange?(live)
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let finished = drag else { return }
        drag = nil

        switch finished {
        case let .newRedaction(startNorm, currentNorm, moved):
            if moved {
                let rect = ImageRedactor.normalizedRect(from: startNorm, to: currentNorm, clampedTo: activeViewport)
                let viewSize = viewRect(forNormalizedImageRect: rect).size
                if viewSize.width >= Self.dragThreshold, viewSize.height >= Self.dragThreshold {
                    let style: ImageRedactionStyle = tool == .pixelate ? .pixelate : .blackout
                    var next = state
                    next.redactions.append(ImageRedaction(rect: rect, style: style))
                    onCommitState?(next)
                } else {
                    rebuildPreview()
                    needsDisplay = true
                }
            } else {
                let point = convert(event.locationInWindow, from: nil)
                selectRedaction(at: point)
            }

        case let .adjustCrop(_, _, _, currentCrop):
            var next = state
            next.cropRect = currentCrop
            onCommitState?(next)
            updateCursor(at: convert(event.locationInWindow, from: nil))

        case let .drawCrop(startNorm, currentNorm):
            let rect = ImageRedactor.normalizedRect(from: startNorm, to: currentNorm)
            if rect.width >= minimumCropSize.width, rect.height >= minimumCropSize.height {
                var next = state
                next.cropRect = rect
                onCommitState?(next)
            } else {
                onLiveStateChange?(state)
                needsDisplay = true
            }
        }
    }

    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags.isEmpty {
            switch event.keyCode {
            case 53: // Escape
                if drag != nil {
                    drag = nil
                    rebuildPreview()
                    onLiveStateChange?(state)
                    needsDisplay = true
                } else {
                    onCancel?()
                }
                return
            case 51, 117: // Backspace / Forward Delete
                if selectedRedactionID != nil {
                    deleteSelectedRedaction()
                    return
                }
            default:
                break
            }

            if let char = event.charactersIgnoringModifiers?.lowercased() {
                switch char {
                case "1", "b":
                    onToolShortcut?(.blackout)
                    return
                case "2", "p":
                    onToolShortcut?(.pixelate)
                    return
                case "3", "c":
                    onToolShortcut?(.crop)
                    return
                default:
                    break
                }
            }
        }
        super.keyDown(with: event)
    }

    private func selectRedaction(at viewPoint: CGPoint) {
        let hit = state.redactions.reversed().first { redaction in
            viewRect(forNormalizedImageRect: redaction.rect).contains(viewPoint)
        }
        let nextID = hit?.id
        guard selectedRedactionID != nextID else { return }
        selectedRedactionID = nextID
        onSelectionChange?()
        needsDisplay = true
    }

    private func deleteSelectedRedaction() {
        guard let id = selectedRedactionID else { return }
        var next = state
        next.redactions.removeAll { $0.id == id }
        selectedRedactionID = nil
        onSelectionChange?()
        onCommitState?(next)
    }

    private func hitTestCropHandle(at point: CGPoint) -> CropHandle? {
        let rect = viewRect(forNormalizedImageRect: activeCropRect)
        let r = Self.handleHitRadius

        func near(_ target: CGPoint) -> Bool {
            abs(point.x - target.x) <= r && abs(point.y - target.y) <= r
        }

        if near(CGPoint(x: rect.minX, y: rect.minY)) { return .topLeft }
        if near(CGPoint(x: rect.maxX, y: rect.minY)) { return .topRight }
        if near(CGPoint(x: rect.maxX, y: rect.maxY)) { return .bottomRight }
        if near(CGPoint(x: rect.minX, y: rect.maxY)) { return .bottomLeft }

        let edgeBand: CGFloat = 10
        if abs(point.y - rect.minY) <= edgeBand && point.x >= rect.minX && point.x <= rect.maxX { return .top }
        if abs(point.y - rect.maxY) <= edgeBand && point.x >= rect.minX && point.x <= rect.maxX { return .bottom }
        if abs(point.x - rect.minX) <= edgeBand && point.y >= rect.minY && point.y <= rect.maxY { return .left }
        if abs(point.x - rect.maxX) <= edgeBand && point.y >= rect.minY && point.y <= rect.maxY { return .right }

        if rect.contains(point) { return .inside }
        return nil
    }

    private func updateCursor(at point: CGPoint) {
        if tool != .crop {
            if let badge = selectedDeleteBadgeRect(), badge.insetBy(dx: -4, dy: -4).contains(point) {
                NSCursor.pointingHand.set()
            } else if imageFrame.contains(point) {
                NSCursor.crosshair.set()
            } else {
                NSCursor.arrow.set()
            }
            return
        }

        switch hitTestCropHandle(at: point) {
        case .left, .right:
            NSCursor.resizeLeftRight.set()
        case .top, .bottom:
            NSCursor.resizeUpDown.set()
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            NSCursor.crosshair.set()
        case .inside:
            NSCursor.openHand.set()
        case nil:
            if imageFrame.contains(point) {
                NSCursor.crosshair.set()
            } else {
                NSCursor.arrow.set()
            }
        }
    }
}
