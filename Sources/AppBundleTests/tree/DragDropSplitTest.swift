@testable import AppBundle
import Common
import Foundation
import Testing

@MainActor
@Suite(.serializedGlobally)
struct DragDropSplitTest {
    init() { setUpWorkspacesForTests() }

    private let tall = Rect(topLeftX: 100, topLeftY: 0, width: 500, height: 1000)
    private let wide = Rect(topLeftX: 0, topLeftY: 200, width: 1000, height: 500)

    @Test func testDropZone_tallTargetSplitsTopAndBottom() {
        assertEquals(dropZone(for: Point(x: 350, y: 100), in: tall), .split(.v, insertBefore: true))
        assertEquals(dropZone(for: Point(x: 350, y: 900), in: tall), .split(.v, insertBefore: false))
        assertEquals(dropZone(for: Point(x: 350, y: 500), in: tall), .swap)
        // Being near the left/right edge doesn't matter for a tall target
        assertEquals(dropZone(for: Point(x: 105, y: 500), in: tall), .swap)
    }

    @Test func testDropZone_wideTargetSplitsLeftAndRight() {
        assertEquals(dropZone(for: Point(x: 100, y: 450), in: wide), .split(.h, insertBefore: true))
        assertEquals(dropZone(for: Point(x: 900, y: 450), in: wide), .split(.h, insertBefore: false))
        assertEquals(dropZone(for: Point(x: 500, y: 450), in: wide), .swap)
    }

    @Test func testIsResize_dragKeepsSizeResizeChangesIt() {
        // Dragged: moved, same size
        assertEquals(isResize(currentSize: Rect(topLeftX: 400, topLeftY: 300, width: 500, height: 1000), originalSize: tall), false)
        // Resized from the left edge: moved and narrower. macOS reports it as "moved" too
        assertEquals(isResize(currentSize: Rect(topLeftX: 160, topLeftY: 0, width: 440, height: 1000), originalSize: tall), true)
        // Resized from the top edge
        assertEquals(isResize(currentSize: Rect(topLeftX: 100, topLeftY: 50, width: 500, height: 950), originalSize: tall), true)
        // A few pixels of rounding is not a resize. (A terminal's cell-grid snapping is bigger, which is why the
        // baseline is the window's actual size when the gesture started, not its laid-out size)
        assertEquals(isResize(currentSize: Rect(topLeftX: 103, topLeftY: 2, width: 497, height: 998), originalSize: tall), false)
    }

    @Test func testIsDragStarted_needsSomeDistance() {
        assertEquals(isDragStarted(currentRect: Rect(topLeftX: 104, topLeftY: 3, width: 500, height: 1000), startRect: tall), false)
        assertEquals(isDragStarted(currentRect: Rect(topLeftX: 112, topLeftY: 0, width: 500, height: 1000), startRect: tall), true)
        assertEquals(isDragStarted(currentRect: Rect(topLeftX: 100, topLeftY: -15, width: 500, height: 1000), startRect: tall), true)
    }

    @Test func testDropPreviewRect() {
        assertEquals(dropPreviewRect(for: .split(.v, insertBefore: true), in: tall).components, [100, 0, 500, 500])
        assertEquals(dropPreviewRect(for: .split(.v, insertBefore: false), in: tall).components, [100, 500, 500, 500])
        assertEquals(dropPreviewRect(for: .split(.h, insertBefore: false), in: wide).components, [500, 200, 500, 500])
        assertEquals(dropPreviewRect(for: .swap, in: wide).components, wide.components)
    }

    @Test func testDropPreviews_splitShowsOnlyTheHalfTheWindowWillTake() {
        let previews = dropPreviews(zone: .split(.v, insertBefore: true), targetRect: tall, originRect: wide)
        assertEquals(previews.map(\.style), [.split])
        assertEquals(previews.map(\.rect.components), [[100, 0, 500, 500]])
    }

    @Test func testDropPreviews_swapShowsTargetAndOrigin() {
        let previews = dropPreviews(zone: .swap, targetRect: tall, originRect: wide)
        assertEquals(previews.map(\.style), [.swap, .swap])
        assertEquals(previews.map(\.rect.components), [tall.components, wide.components])
    }

    @Test func testDropPreviews_swapWithUnknownOriginShowsOnlyTarget() {
        let previews = dropPreviews(zone: .swap, targetRect: tall, originRect: nil)
        assertEquals(previews.map(\.style), [.swap])
    }

    @Test func testSplit_twoTallTilesBecomeOneStack() {
        var window1: Window!
        var window2: Window!
        let root = Workspace.get(byName: name).rootTilingContainer.apply {
            window1 = TestWindow.new(id: 1, parent: $0)
            window2 = TestWindow.new(id: 2, parent: $0)
        }
        applyDragDropAction(window1, .dropOnWindow(window2, .split(.v, insertBefore: false)))
        assertEquals(root.layoutDescription, .h_tiles([
            .v_tiles([.window(2), .window(1)]),
        ]))
    }

    @Test func testSplit_insertBefore() {
        var window1: Window!
        var window3: Window!
        let root = Workspace.get(byName: name).rootTilingContainer.apply {
            window1 = TestWindow.new(id: 1, parent: $0)
            TestWindow.new(id: 2, parent: $0)
            window3 = TestWindow.new(id: 3, parent: $0)
        }
        applyDragDropAction(window1, .dropOnWindow(window3, .split(.v, insertBefore: true)))
        assertEquals(root.layoutDescription, .h_tiles([
            .window(2),
            .v_tiles([.window(1), .window(3)]),
        ]))
    }

    @Test func testSplit_parentWithSameOrientationTakesHalfOfTargetSpace() {
        var window1: Window!
        var window3: Window!
        let root = Workspace.get(byName: name).rootTilingContainer.apply {
            window1 = TestWindow.new(id: 1, parent: $0, adaptiveWeight: 1)
            TestWindow.new(id: 2, parent: $0, adaptiveWeight: 1)
            window3 = TestWindow.new(id: 3, parent: $0, adaptiveWeight: 2)
        }
        applyDragDropAction(window1, .dropOnWindow(window3, .split(.h, insertBefore: true)))
        assertEquals(root.layoutDescription, .h_tiles([.window(2), .window(1), .window(3)]))
        assertEquals(window1.getWeight(.h), 1)
        assertEquals(window3.getWeight(.h), 1)
    }

    @Test func testSplit_intoNestedContainerOnAnotherWorkspace() {
        var window1: Window!
        var window3: Window!
        Workspace.get(byName: name).rootTilingContainer.apply {
            window1 = TestWindow.new(id: 1, parent: $0)
        }
        let root2 = Workspace.get(byName: "other").rootTilingContainer.apply {
            TestWindow.new(id: 2, parent: $0)
            TilingContainer.newVTiles(parent: $0, adaptiveWeight: 1).apply {
                window3 = TestWindow.new(id: 3, parent: $0)
            }
        }
        applyDragDropAction(window1, .dropOnWindow(window3, .split(.h, insertBefore: false)))
        assertEquals(root2.layoutDescription, .h_tiles([
            .window(2),
            .v_tiles([.h_tiles([.window(3), .window(1)])]),
        ]))
    }

    @Test func testSwap() {
        var window1: Window!
        var window2: Window!
        let root = Workspace.get(byName: name).rootTilingContainer.apply {
            window1 = TestWindow.new(id: 1, parent: $0)
            TestWindow.new(id: 3, parent: $0)
            window2 = TestWindow.new(id: 2, parent: $0)
        }
        applyDragDropAction(window1, .dropOnWindow(window2, .swap))
        assertEquals(root.layoutDescription, .h_tiles([.window(2), .window(3), .window(1)]))
    }

    @Test func testDropOnSelfIsNoop() {
        var window1: Window!
        let root = Workspace.get(byName: name).rootTilingContainer.apply {
            window1 = TestWindow.new(id: 1, parent: $0)
            TestWindow.new(id: 2, parent: $0)
        }
        applyDragDropAction(window1, .dropOnWindow(window1, .split(.v, insertBefore: true)))
        assertEquals(root.layoutDescription, .h_tiles([.window(1), .window(2)]))
    }

    @Test func testConfigKeyParses() {
        let result = parseConfig("experimental-drag-and-drop-split = true")
        assertEquals(result.errors, [])
        assertEquals(result.config.experimentalDragAndDropSplit, true)
        assertEquals(parseConfig("").config.experimentalDragAndDropSplit, false)
    }
}

extension Rect {
    fileprivate var components: [CGFloat] { [minX, minY, width, height] }
}
