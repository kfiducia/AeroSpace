import AppKit
import Common

/// Fraction of the target window (along the split axis) that is the "swap" zone in the middle.
/// The rest is divided equally between "insert before" and "insert after" zones.
private let swapZoneFraction: CGFloat = 0.2

enum DropZone: Equatable {
    case swap
    /// Split the target along its short axis. `orientation` is the orientation of the container that holds the
    /// target and the dropped window after the split
    case split(Orientation, insertBefore: Bool)
}

enum DragDropAction: Equatable {
    case dropOnWindow(Window, DropZone)
    /// Dropped on a workspace that has no window under the mouse (e.g. an empty workspace on another monitor)
    case moveToWorkspace(Workspace)
}

/// Which zone of `rect` the `point` is in. A tall rect is split top/bottom, a wide rect is split left/right
func dropZone(for point: Point, in rect: Rect) -> DropZone {
    let orientation: Orientation = rect.height >= rect.width ? .v : .h
    let start = orientation == .h ? rect.minX : rect.minY
    let length = rect.getDimension(orientation)
    guard length > 0 else { return .swap }
    let fraction = (point.getProjection(orientation) - start) / length
    let edgeZone = (1 - swapZoneFraction) / 2
    return switch fraction {
        case ..<edgeZone: .split(orientation, insertBefore: true)
        case (1 - edgeZone)...: .split(orientation, insertBefore: false)
        default: .swap
    }
}

/// The part of `rect` that the dropped window will occupy
func dropPreviewRect(for zone: DropZone, in rect: Rect) -> Rect {
    switch zone {
        case .swap:
            return rect
        case .split(let orientation, let insertBefore):
            let half = rect.getDimension(orientation) / 2
            return switch orientation {
                case .h: Rect(topLeftX: rect.minX + (insertBefore ? 0 : half), topLeftY: rect.minY, width: half, height: rect.height)
                case .v: Rect(topLeftX: rect.minX, topLeftY: rect.minY + (insertBefore ? 0 : half), width: rect.width, height: half)
            }
    }
}

@MainActor
func applyDragDropAction(_ window: Window, _ action: DragDropAction) {
    switch action {
        case .moveToWorkspace(let workspace):
            window.bind(to: workspace.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        case .dropOnWindow(let target, .swap):
            swapWindows(mruDominant: window, target)
        case .dropOnWindow(let target, .split(let orientation, let insertBefore)):
            splitWindow(target, with: window, orientation, insertBefore: insertBefore)
    }
}

@MainActor
private func splitWindow(_ target: Window, with window: Window, _ orientation: Orientation, insertBefore: Bool) {
    if target == window { return }
    window.unbindFromParent() // Unbind first, so that the target's index is up to date
    guard let parent = target.parent as? TilingContainer else {
        return
    }
    if parent.orientation == orientation && parent.layout == .tiles {
        // The parent already stacks windows along the split axis. Give half of the target's space to the window
        let halfWeight = target.getWeight(orientation) / 2
        target.setWeight(orientation, halfWeight)
        let index = target.ownIndex(in: .all).orDie()
        window.bind(to: parent, adaptiveWeight: halfWeight, index: insertBefore ? index : index + 1)
    } else {
        let prevBinding = target.unbindFromParent()
        let newParent = TilingContainer(
            parent: parent,
            adaptiveWeight: prevBinding.adaptiveWeight,
            orientation,
            .tiles,
            index: prevBinding.index,
        )
        target.bind(to: newParent, adaptiveWeight: WEIGHT_AUTO, index: 0)
        window.bind(to: newParent, adaptiveWeight: WEIGHT_AUTO, index: insertBefore ? 0 : INDEX_BIND_LAST)
    }
}

// MARK: - Drag state

@MainActor private var pendingDragDrop: (window: Window, action: DragDropAction)? = nil
/// Where the dragged window was laid out before the drag started. Swapping sends the target there
@MainActor private var dragOrigin: (windowId: OpaqueWindowId, rect: Rect)? = nil
/// Set once the current mouse gesture on this window turns out to be a resize, not a drag. Cleared on mouse up
@MainActor private var resizingWindowId: OpaqueWindowId? = nil
/// The window's actual (AX) rect the first time the current mouse gesture saw it. Cleared on mouse up
@MainActor private var gestureStart: (windowId: OpaqueWindowId, rect: Rect)? = nil

/// The baseline to tell a drag from a resize. Not the laid-out rect: terminals snap to their cell grid and apps with a
/// minimum size overflow their tile, so the actual size can differ from the laid-out one without any resize
@MainActor
func gestureStartRect(_ window: Window, current: Rect) -> Rect {
    if let gestureStart, gestureStart.windowId == window.windowId { return gestureStart.rect }
    gestureStart = (window.windowId, current)
    return current
}

/// Called on every mouse up, also when drag-and-drop split is off, so a gesture's state never leaks into the next one
@MainActor
func resetMouseGestureState() {
    resizingWindowId = nil
    gestureStart = nil
}

/// The window counts as dragged once it has moved this far, so that the first pixels of a resize from the left or
/// top edge (which move the window too) don't show a drop preview or drop on mouse up
private let dragThreshold: CGFloat = 10

func isDragStarted(currentRect rect: Rect, startRect start: Rect) -> Bool {
    abs(rect.minX - start.minX) >= dragThreshold || abs(rect.minY - start.minY) >= dragThreshold
}

/// Must be called before the dragged window's `lastAppliedLayoutPhysicalRect` is reset
@MainActor
func rememberDragOriginIfNeeded(_ window: Window) {
    if dragOrigin?.windowId == window.windowId { return }
    if let rect = window.lastAppliedLayoutPhysicalRect {
        dragOrigin = (window.windowId, rect)
    }
}

/// Where the window was laid out when the current mouse gesture started
@MainActor
func dragOriginRect(_ window: Window) -> Rect? {
    dragOrigin?.windowId == window.windowId ? dragOrigin?.rect : nil
}

@MainActor
func isResizedWithMouse(_ window: Window) -> Bool { resizingWindowId == window.windowId }

/// A drag keeps the window's size; a resize changes it. Resizing from the left or top edge also moves the window, so
/// macOS sends "moved" notifications too, and they must not be treated as a drag
func isResize(currentSize rect: Rect, originalSize origin: Rect) -> Bool {
    // Same tolerance as resizeWithMouse uses against accumulated floating point error
    abs(rect.width - origin.width) > 5 || abs(rect.height - origin.height) > 5
}

/// The current mouse gesture on `window` is a resize: drop any pending drag-and-drop and give the window back the
/// rect it was laid out at, which a "moved" notification may have cleared and resizeWithMouse needs
@MainActor
func markResizedWithMouse(_ window: Window) {
    if resizingWindowId == window.windowId { return }
    // Callers await AX before getting here. If the button came up meanwhile, the gesture is over, and marking it
    // would make the next drag of this window be ignored
    if !isLeftMouseButtonDown { return }
    rememberDragOriginIfNeeded(window)
    resizingWindowId = window.windowId
    cancelPendingDragDrop()
    if window.lastAppliedLayoutPhysicalRect == nil, let origin = dragOriginRect(window) {
        window.lastAppliedLayoutPhysicalRect = origin
    }
}

enum DropPreviewStyle: Equatable {
    /// Solid fill. The dragged window will take this area
    case split
    /// Dashed border with a swap icon. The dragged window and the target trade places
    case swap
}

struct DropPreview {
    let rect: Rect
    let style: DropPreviewStyle
}

/// What to draw for the given drop. A swap highlights both the target and the slot the dragged window came from, so
/// that it's clear where the target will go
func dropPreviews(zone: DropZone, targetRect: Rect, originRect: Rect?) -> [DropPreview] {
    switch zone {
        case .split:
            return [DropPreview(rect: dropPreviewRect(for: zone, in: targetRect), style: .split)]
        case .swap:
            return [DropPreview(rect: targetRect, style: .swap)] + (originRect.map { [DropPreview(rect: $0, style: .swap)] } ?? [])
    }
}

/// Called on every move event of a tiling window that is dragged with the mouse. Only records what would happen on
/// drop and shows the preview. The tree is changed in ``applyPendingDragDropIfAny``
@MainActor
func updatePendingDragDrop(_ window: Window, mouseLocation: Point, targetWorkspace: Workspace, target: Window?) {
    if let target, let targetRect = target.lastAppliedLayoutPhysicalRect {
        let zone = dropZone(for: mouseLocation, in: targetRect)
        pendingDragDrop = (window, .dropOnWindow(target, zone))
        let originRect = dragOrigin?.windowId == window.windowId ? dragOrigin?.rect : nil
        showDropPreviews(dropPreviews(zone: zone, targetRect: targetRect, originRect: originRect))
    } else if targetWorkspace != window.nodeWorkspace {
        pendingDragDrop = (window, .moveToWorkspace(targetWorkspace))
        showDropPreviews([DropPreview(rect: targetWorkspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps, style: .split)])
    } else {
        cancelPendingDragDrop()
    }
}

@MainActor
func cancelPendingDragDrop() {
    pendingDragDrop = nil
    showDropPreviews([])
}

/// Called on mouse up. Returns `true` if the tree was changed
@MainActor
func applyPendingDragDropIfAny() -> Bool {
    showDropPreviews([])
    dragOrigin = nil
    resetMouseGestureState()
    guard let (window, action) = pendingDragDrop else { return false }
    pendingDragDrop = nil
    guard window.isBound, window.parent is TilingContainer else { return false }
    if case .dropOnWindow(let target, _) = action, !target.isBound || !(target.parent is TilingContainer) {
        return false // The target was closed or turned floating while the window was dragged
    }
    applyDragDropAction(window, action)
    return true
}

// MARK: - Preview overlay

@MainActor private let dropPreviewPanels = [DropPreviewPanel(), DropPreviewPanel()]

@MainActor
private func showDropPreviews(_ previews: [DropPreview]) {
    for (index, panel) in dropPreviewPanels.enumerated() {
        if let preview = previews.getOrNil(atIndex: index) {
            panel.show(preview)
        } else {
            panel.hide()
        }
    }
}

private final class DropPreviewPanel: NSPanel {
    private let previewView = DropPreviewView()

    @MainActor
    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false,
        )
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        ignoresMouseEvents = true
        hasShadow = false
        isOpaque = false
        backgroundColor = .clear
        contentView = previewView
    }

    @MainActor
    func show(_ preview: DropPreview) {
        previewView.style = preview.style
        // AeroSpace's Rect has its origin at the top-left of the main monitor, with y pointing down.
        // Cocoa window frames have their origin at the bottom-left, with y pointing up
        let rect = preview.rect
        let frame = NSRect(x: rect.minX, y: mainMonitorInfo.height - rect.maxY, width: rect.width, height: rect.height)
        if frame != self.frame { setFrame(frame, display: true) }
        if !isVisible { orderFrontRegardless() }
    }

    @MainActor
    func hide() {
        if isVisible { orderOut(nil) }
    }
}

private final class DropPreviewView: NSView {
    private let borderLayer = CAShapeLayer()
    private let iconView = NSImageView()
    private let borderWidth: CGFloat = 3
    private let cornerRadius: CGFloat = 10
    private let iconSize: CGFloat = 56

    var style: DropPreviewStyle = .split {
        didSet { if style != oldValue { applyStyle() } }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = cornerRadius
        borderLayer.fillColor = nil
        borderLayer.lineWidth = borderWidth
        layer?.addSublayer(borderLayer)
        iconView.image = NSImage(systemSymbolName: "arrow.left.arrow.right", accessibilityDescription: "Swap")?
            .withSymbolConfiguration(.init(pointSize: iconSize * 0.6, weight: .semibold))
        iconView.contentTintColor = .controlAccentColor
        iconView.wantsLayer = true
        iconView.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.85).cgColor
        iconView.layer?.cornerRadius = iconSize / 2
        addSubview(iconView)
        applyStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { die("init(coder:) is not supported") }

    private func applyStyle() {
        let accent = NSColor.controlAccentColor
        switch style {
            case .split:
                layer?.backgroundColor = accent.withAlphaComponent(0.25).cgColor
                borderLayer.strokeColor = accent.withAlphaComponent(0.9).cgColor
                borderLayer.lineDashPattern = nil
                iconView.isHidden = true
            case .swap:
                layer?.backgroundColor = accent.withAlphaComponent(0.1).cgColor
                borderLayer.strokeColor = accent.withAlphaComponent(0.9).cgColor
                borderLayer.lineDashPattern = [12, 8]
                iconView.isHidden = false
        }
    }

    override func layout() {
        super.layout()
        let inset = borderWidth / 2
        let borderRect = bounds.insetBy(dx: inset, dy: inset)
        borderLayer.frame = bounds
        let path = CGMutablePath() // NSBezierPath.cgPath needs macOS 14. AeroSpace supports macOS 13
        path.addRoundedRect(in: borderRect, cornerWidth: cornerRadius - inset, cornerHeight: cornerRadius - inset)
        borderLayer.path = path
        iconView.frame = NSRect(x: bounds.midX - iconSize / 2, y: bounds.midY - iconSize / 2, width: iconSize, height: iconSize)
    }
}
