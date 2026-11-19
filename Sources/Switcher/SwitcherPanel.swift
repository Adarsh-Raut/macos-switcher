import AppKit

struct SwitchItem {
    enum State { case normal, minimized, hidden }
    let windowID: CGWindowID
    let pid: pid_t
    let element: AXUIElement
    let title: String       // cleaned window title (app name removed)
    let appName: String
    let icon: NSImage
    var state: State
    /// "Desktop 2" etc. for windows on another Space (All Spaces mode), else nil.
    var spaceLabel: String? = nil
    /// The app's Dock badge ("1", "12"…), shown on the icon in the app row.
    var badge: String? = nil

    /// An app with no open window here (Finder with every window closed, say). It has
    /// no window ID, and `element` is the app's own AX element; choosing it activates the app.
    var isAppOnly: Bool { windowID == kCGNullWindowID }

    /// Identifies the item within one list (app-only items all share window ID 0).
    var key: String { isAppOnly ? "app-\(pid)" : "win-\(windowID)" }
}

final class SwitcherPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Horizontal switcher styled after the native macOS Cmd-Tab panel.
/// Geometry and colours were measured from the system switcher on macOS 15:
/// 128pt icons, 136pt highlight square, 133pt pitch, ~20pt panel radius.
/// - `.apps`: one icon per app; the selected app's name sits under it.
/// - `.windows`: one tile per window, icon with the window title under it.
/// Created once at launch; showing it only refills a fixed pool of tiles.
final class SwitcherView {
    enum Style { case apps, windows }

    fileprivate struct Metrics {
        var box: NSSize
        var icon: CGFloat
        var pitch: CGFloat
        var padX: CGFloat
        var padTop: CGFloat
        var padBottom: CGFloat
        var boxRadius: CGFloat
        var titleHeight: CGFloat
        var fontSize: CGFloat

        func scaled(_ s: CGFloat) -> Metrics {
            guard s < 1 else { return self }
            return Metrics(box: NSSize(width: (box.width * s).rounded(), height: (box.height * s).rounded()),
                           icon: (icon * s).rounded(), pitch: (pitch * s).rounded(),
                           padX: (padX * s).rounded(), padTop: (padTop * s).rounded(),
                           padBottom: max(20, (padBottom * s).rounded()), boxRadius: boxRadius * s,
                           titleHeight: titleHeight, fontSize: fontSize)
        }
    }

    private static func baseMetrics(_ style: Style) -> Metrics {
        switch style {
        case .apps:
            Metrics(box: NSSize(width: 136, height: 136), icon: 128, pitch: 133,
                    padX: 18, padTop: 25, padBottom: 25, boxRadius: 10, titleHeight: 0, fontSize: 13)
        case .windows:
            Metrics(box: NSSize(width: 176, height: 150), icon: 96, pitch: 180,
                    padX: 18, padTop: 28, padBottom: 18, boxRadius: 12, titleHeight: 34, fontSize: 12)
        }
    }

    private static let panelRadius: CGFloat = 20
    private static let screenMargin: CGFloat = 40
    private static let poolSize = 40

    /// Selection fill: a darker square in dark mode, light grey in light mode — like Cmd-Tab.
    private static let highlightColor = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.black.withAlphaComponent(0.55)
            : NSColor.black.withAlphaComponent(0.12)
    }

    let panel: SwitcherPanel
    var onClick: ((Int) -> Void)?
    var onHover: ((Int) -> Void)?

    private let effect = NSVisualEffectView()
    private let content = InteractionView()
    private let nameLabel = NSTextField(labelWithString: "")
    private var tiles: [TileView] = []
    private var badges: [SpaceBadge] = []
    private var items: [SwitchItem] = []
    private var style: Style = .apps
    private var metrics = SwitcherView.baseMetrics(.apps)
    private var selection = 0
    private var firstVisible = 0
    private var maxVisible = 12
    private var mouseAtShow = NSPoint.zero
    private var hoverEnabled = false

    init() {
        panel = SwitcherPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 186),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.acceptsMouseMovedEvents = true
        switch ProcessInfo.processInfo.environment["SWITCHER_APPEARANCE"] {
        case "light": panel.appearance = NSAppearance(named: .aqua)
        case "dark": panel.appearance = NSAppearance(named: .darkAqua)
        default: break   // follow the system
        }

        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = Self.roundedMask(radius: Self.panelRadius)
        panel.contentView = effect

        content.frame = effect.bounds
        content.autoresizingMask = [.width, .height]
        effect.addSubview(content)

        nameLabel.textColor = .secondaryLabelColor
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byTruncatingTail
        content.addSubview(nameLabel)

        for _ in 0..<Self.poolSize {
            let tile = TileView(frame: .zero)
            tile.isHidden = true
            content.addSubview(tile)
            tiles.append(tile)
            let badge = SpaceBadge()
            badge.isHidden = true
            content.addSubview(badge)
            badges.append(badge)
        }

        content.onMove = { [weak self] point in self?.mouseMoved(to: point) }
        content.onClick = { [weak self] point in
            guard let self, let index = self.index(at: point) else { return }
            self.onClick?(index)
        }
        warmUp()
    }

    // MARK: Public

    func prepare(items: [SwitchItem], selection: Int, style: Style) {
        self.items = items
        self.selection = selection
        self.style = style
        firstVisible = 0
    }

    func show() {
        mouseAtShow = NSEvent.mouseLocation
        hoverEnabled = false
        relayout()
        panel.orderFrontRegardless()
    }

    /// Switch between the app row and one app's windows while the panel may be on screen (↓ / ↑).
    func restyle(items: [SwitchItem], selection: Int, style: Style) {
        prepare(items: items, selection: selection, style: style)
        if panel.isVisible { relayout() }
    }

    /// Replace the items while the panel may be on screen (after Q / H / W).
    func update(items: [SwitchItem], selection: Int) {
        self.items = items
        self.selection = selection
        if panel.isVisible { relayout() }
    }

    func select(_ index: Int) {
        selection = index
        guard panel.isVisible else { return }   // show() lays out with the latest selection
        let oldFirst = firstVisible
        scrollToSelection()
        if oldFirst != firstVisible { layoutTiles() } else { refreshSelection() }
    }

    func hide() {
        panel.orderOut(nil)
    }

    // MARK: Layout

    private func relayout() {
        guard !items.isEmpty else { return }
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }

        // Shrink to fit (like Cmd-Tab does with many apps); scroll if still too many.
        let base = Self.baseMetrics(style)
        let available = visible.width - Self.screenMargin * 2
        let needed = base.padX * 2 + CGFloat(items.count) * base.pitch
        metrics = base.scaled(max(0.5, min(1, available / needed)))
        maxVisible = max(1, min(Self.poolSize, Int((available - metrics.padX * 2) / metrics.pitch)))
        scrollToSelection()

        let count = CGFloat(min(items.count, maxVisible))
        let width = metrics.padX * 2 + count * metrics.pitch
        let height = metrics.padTop + metrics.box.height + metrics.padBottom
        let frame = NSRect(x: (visible.midX - width / 2).rounded(),
                           y: (visible.midY - height / 2).rounded(),
                           width: width, height: height)
        panel.setFrame(frame, display: false)
        layoutTiles()
        panel.invalidateShadow()
    }

    private func scrollToSelection() {
        if selection < firstVisible { firstVisible = selection }
        if selection >= firstVisible + maxVisible { firstVisible = selection - maxVisible + 1 }
        firstVisible = max(0, min(firstVisible, items.count - maxVisible))
    }

    private func boxFrame(slot: Int) -> NSRect {
        NSRect(x: metrics.padX + CGFloat(slot) * metrics.pitch + (metrics.pitch - metrics.box.width) / 2,
               y: metrics.padBottom,
               width: metrics.box.width, height: metrics.box.height)
    }

    private func layoutTiles() {
        var highlight: CGColor = NSColor.clear.cgColor
        panel.effectiveAppearance.performAsCurrentDrawingAppearance {
            highlight = Self.highlightColor.cgColor
        }
        let visibleCount = min(items.count, maxVisible)
        for (slot, tile) in tiles.enumerated() {
            guard slot < visibleCount else { tile.isHidden = true; continue }
            let index = firstVisible + slot
            tile.isHidden = false
            tile.frame = boxFrame(slot: slot)
            tile.configure(items[index], style: style, metrics: metrics, highlight: highlight)
            tile.isSelected = index == selection
        }
        layoutBadges(visibleCount: visibleCount)
        positionNameLabel()
    }

    private func refreshSelection() {
        for (slot, tile) in tiles.enumerated() where !tile.isHidden {
            tile.isSelected = firstVisible + slot == selection
        }
        positionNameLabel()
    }

    /// "Desktop 2" tags above tiles whose window is on another Space, centred in the
    /// top padding — mirroring the app name below, so the panel doesn't grow.
    private func layoutBadges(visibleCount: Int) {
        for (slot, badge) in badges.enumerated() {
            guard slot < visibleCount, let label = items[firstVisible + slot].spaceLabel else {
                badge.isHidden = true
                continue
            }
            badge.isHidden = false
            badge.text = label
            let box = boxFrame(slot: slot)
            let size = badge.fittingSize(maxWidth: metrics.pitch - 6)
            let gap = metrics.padTop - size.height
            badge.frame = NSRect(x: (box.midX - size.width / 2).rounded(),
                                 y: (box.maxY + max(1, gap / 2)).rounded(),
                                 width: size.width, height: size.height)
            badge.layoutLabel()
        }
    }

    /// App mode: the selected app's name, centred under its icon, kept inside the panel.
    private func positionNameLabel() {
        guard style == .apps, items.indices.contains(selection) else { nameLabel.isHidden = true; return }
        nameLabel.isHidden = false
        nameLabel.font = .systemFont(ofSize: metrics.fontSize)
        nameLabel.stringValue = items[selection].appName
        let bounds = content.bounds
        let box = boxFrame(slot: selection - firstVisible)
        let width = min(max(nameLabel.intrinsicContentSize.width + 8, 60), bounds.width - 16)
        let x = min(max(box.midX - width / 2, 8), bounds.width - 8 - width)
        let height: CGFloat = 17
        nameLabel.frame = NSRect(x: x.rounded(), y: ((metrics.padBottom - height) / 2).rounded(),
                                 width: width.rounded(), height: height)
    }

    // MARK: Mouse

    private func index(at point: NSPoint) -> Int? {
        for (slot, tile) in tiles.enumerated() where !tile.isHidden && tile.frame.contains(point) {
            return firstVisible + slot
        }
        return nil
    }

    /// Hovering moves the selection, as in Cmd-Tab — but only once the mouse actually
    /// moves, so a cursor that happens to sit where the panel appears does nothing.
    private func mouseMoved(to point: NSPoint) {
        if !hoverEnabled {
            let now = NSEvent.mouseLocation
            guard hypot(now.x - mouseAtShow.x, now.y - mouseAtShow.y) > 2 else { return }
            hoverEnabled = true
        }
        if let index = index(at: point), index != selection { onHover?(index) }
    }

    // MARK: Helpers

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.set()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }

    /// Render once off-screen at launch so the first real show doesn't pay setup costs.
    private func warmUp() {
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.display()
        panel.orderOut(nil)
        panel.alphaValue = 1
    }
}

/// Receives hover and clicks for the whole panel (works while another app is active).
private final class InteractionView: NSView {
    var onMove: ((NSPoint) -> Void)?
    var onClick: ((NSPoint) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseMoved(with event: NSEvent) { onMove?(convert(event.locationInWindow, from: nil)) }
    override func mouseEntered(with event: NSEvent) { onMove?(convert(event.locationInWindow, from: nil)) }
    override func mouseDown(with event: NSEvent) { onClick?(convert(event.locationInWindow, from: nil)) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class TileView: NSView {
    private let icon = NSImageView()
    private let title = NSTextField(wrappingLabelWithString: "")
    private let badge = DockBadgeView()
    private var style: SwitcherView.Style = .apps
    private var metrics: SwitcherView.Metrics?
    private var highlight: CGColor = NSColor.clear.cgColor
    private var dimmed = false

    var isSelected = false {
        didSet {
            layer?.backgroundColor = isSelected ? highlight : NSColor.clear.cgColor
            if style == .windows {
                title.textColor = isSelected && !dimmed ? .labelColor : .secondaryLabelColor
            }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        icon.imageScaling = .scaleProportionallyUpOrDown
        title.alignment = .center
        title.maximumNumberOfLines = 2
        title.lineBreakMode = .byWordWrapping          // .byTruncatingTail would force a single line
        title.cell?.truncatesLastVisibleLine = true    // "…" on the 2nd line instead
        badge.isHidden = true
        addSubview(icon)
        addSubview(title)
        addSubview(badge)
    }

    required init?(coder: NSCoder) { fatalError() }

    // Clicks and hover are handled by the panel's InteractionView.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    fileprivate func configure(_ item: SwitchItem, style: SwitcherView.Style,
                               metrics: SwitcherView.Metrics, highlight: CGColor) {
        self.style = style
        self.metrics = metrics
        self.highlight = highlight
        dimmed = item.state != .normal
        layer?.cornerRadius = metrics.boxRadius
        icon.image = item.icon
        icon.alphaValue = dimmed ? 0.45 : 1

        title.isHidden = style == .apps
        if style == .windows {
            var text = item.title.isEmpty ? item.appName : item.title
            if item.state == .minimized { text += " (minimized)" }
            if item.state == .hidden { text += " (hidden)" }
            title.font = .systemFont(ofSize: metrics.fontSize)
            title.stringValue = text
        }
        // Badges only in the app row, like native ⌘Tab (each window tile would repeat it).
        badge.text = style == .apps ? item.badge : nil
        badge.isHidden = badge.text == nil
        badge.alphaValue = dimmed ? 0.45 : 1
        isSelected = false
        needsLayout = true
    }

    override func layout() {
        super.layout()
        guard let m = metrics else { return }
        switch style {
        case .apps:
            icon.frame = NSRect(x: (bounds.width - m.icon) / 2, y: (bounds.height - m.icon) / 2,
                                width: m.icon, height: m.icon)
            if !badge.isHidden {
                // Measured from native ⌘Tab: a 50 pt circle on a 128 pt icon, flush with the
                // icon's right edge and 3 pt above its top.
                let scale = m.icon / 128
                let size = badge.fittingSize(diameter: (50 * scale).rounded())
                badge.frame = NSRect(x: (icon.frame.maxX - size.width).rounded(),
                                     y: (icon.frame.maxY + 3 * scale - size.height).rounded(),
                                     width: size.width, height: size.height)
                badge.layoutLabel()
            }
        case .windows:
            let top: CGFloat = 8
            icon.frame = NSRect(x: (bounds.width - m.icon) / 2, y: bounds.height - top - m.icon,
                                width: m.icon, height: m.icon)
            title.preferredMaxLayoutWidth = bounds.width - 16
            title.frame = NSRect(x: 8, y: 6, width: bounds.width - 16, height: m.titleHeight)
        }
    }
}

/// The red Dock badge on an app icon: a circle for one character, a capsule for more.
private final class DockBadgeView: NSView {
    private let label = NSTextField(labelWithString: "")
    private var font = NSFont.systemFont(ofSize: 25)

    var text: String? {
        didSet { label.stringValue = text ?? "" }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        label.alignment = .center
        label.textColor = .white
        label.lineBreakMode = .byClipping
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func fittingSize(diameter: CGFloat) -> NSSize {
        font = .systemFont(ofSize: (diameter / 2).rounded())
        label.font = font
        let textWidth = ((text ?? "") as NSString).size(withAttributes: [.font: font]).width
        return NSSize(width: max(diameter, (textWidth + diameter * 0.55).rounded(.up)), height: diameter)
    }

    /// Called right after the frame is set.
    func layoutLabel() {
        layer?.cornerRadius = bounds.height / 2
        let h = label.intrinsicContentSize.height
        label.frame = NSRect(x: 0, y: ((bounds.height - h) / 2).rounded(), width: bounds.width, height: h)
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        super.updateLayer()
        layer?.backgroundColor = Self.fill.cgColor
    }

    /// The native ⌘Tab badge red, sampled from a screenshot (Display P3).
    private static let fill = NSColor(displayP3Red: 218 / 255, green: 73 / 255, blue: 58 / 255, alpha: 1)
}

/// Small capsule tag ("Desktop 2") marking a window that lives on another Space.
private final class SpaceBadge: NSView {
    private let label = NSTextField(labelWithString: "")
    private static let height: CGFloat = 16
    private static let font = NSFont.systemFont(ofSize: 10, weight: .semibold)

    var text: String {
        get { label.stringValue }
        set { label.stringValue = newValue }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Self.height / 2
        layer?.cornerCurve = .continuous
        label.font = Self.font
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.textColor = .secondaryLabelColor
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func fittingSize(maxWidth: CGFloat) -> NSSize {
        let textWidth = (text as NSString).size(withAttributes: [.font: Self.font]).width
        return NSSize(width: min(maxWidth, (textWidth + 16).rounded(.up)), height: Self.height)
    }

    /// Called right after the frame is set, so the text always fills the capsule.
    func layoutLabel() {
        let h = label.intrinsicContentSize.height
        label.frame = NSRect(x: 4, y: ((bounds.height - h) / 2).rounded(), width: bounds.width - 8, height: h)
    }

    override func layout() {
        super.layout()
        layoutLabel()
    }

    override func updateLayer() {
        super.updateLayer()
        layer?.backgroundColor = Self.fill(for: effectiveAppearance)
    }

    override var wantsUpdateLayer: Bool { true }

    private static func fill(for appearance: NSAppearance) -> CGColor {
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.14).cgColor
            : NSColor.black.withAlphaComponent(0.08).cgColor
    }
}
