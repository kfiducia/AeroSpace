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

/// Called on every move event of a tiling window that is dragged with the mouse. Only records what would happen on
/// drop and shows the preview. The tree is changed in ``applyPendingDragDropIfAny``
@MainActor
func updatePendingDragDrop(_ window: Window, mouseLocation: Point, targetWorkspace: Workspace, target: Window?) {
    if let target, let targetRect = target.lastAppliedLayoutPhysicalRect {
        let zone = dropZone(for: mouseLocation, in: targetRect)
        pendingDragDrop = (window, .dropOnWindow(target, zone))
        DropPreviewPanel.shared.show(dropPreviewRect(for: zone, in: targetRect))
    } else if targetWorkspace != window.nodeWorkspace {
        pendingDragDrop = (window, .moveToWorkspace(targetWorkspace))
        DropPreviewPanel.shared.show(targetWorkspace.workspaceMonitorInfo.visibleRectPaddedByOuterGaps)
    } else {
        cancelPendingDragDrop()
    }
}

@MainActor
func cancelPendingDragDrop() {
    pendingDragDrop = nil
    DropPreviewPanel.shared.hide()
}

/// Returns `true` if the tree was changed
@MainActor
func applyPendingDragDropIfAny() -> Bool {
    DropPreviewPanel.shared.hide()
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

final class DropPreviewPanel: NSPanel {
    @MainActor static let shared = DropPreviewPanel()

    @MainActor
    private init() {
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
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.25).cgColor
        view.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.9).cgColor
        view.layer?.borderWidth = 3
        view.layer?.cornerRadius = 10
        contentView = view
    }

    @MainActor
    func show(_ rect: Rect) {
        // AeroSpace's Rect has its origin at the top-left of the main monitor, with y pointing down.
        // Cocoa window frames have their origin at the bottom-left, with y pointing up
        let frame = NSRect(x: rect.minX, y: mainMonitorInfo.height - rect.maxY, width: rect.width, height: rect.height)
        if frame != self.frame { setFrame(frame, display: true) }
        if !isVisible { orderFrontRegardless() }
    }

    @MainActor
    func hide() {
        if isVisible { orderOut(nil) }
    }
}
