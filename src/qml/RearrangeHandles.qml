import QtQuick

// The handles that move and resize a pane in its grid when Rearrange panes is ticked (Julia.setRearranging). The
// owner places this item over the pane, so that its size is the pane's size, and sets `active` and `rowSpan` and
// `colSpan`, the number of grid rows and columns that the pane spans, and `gridSpacing`, the space between the blocks.
//
// The grip at the top left is a hand. Dragging it moves the pane: `moveDragged` gives the scene position of the pointer
// while the grip is held, and `moveDropped` gives it on release. The owner finds the pane under that position. The
// corner at the bottom right is a green triangle, which resizes the pane in whole blocks of the grid. While it is held,
// `resizeDragged` gives the rows and columns that the pane would span, and the pixel size of that span. On release,
// `resizeRequested` gives the rows and columns, if they changed. `released` is emitted on every release.
Item {
    id: handles

    property bool active: false
    property int rowSpan: 1
    property int colSpan: 1
    property real gridSpacing: Math.round(8 * windowProps.fontScale)
    readonly property color handleColor: "#9ece6a"
    readonly property color handleHighlight: "#c3e88d"

    signal moveDragged(real sceneX, real sceneY)
    signal moveDropped(real sceneX, real sceneY)
    signal resizeDragged(int rows, int cols, real width, real height)
    signal resizeRequested(int rows, int cols)
    signal released()

    Rectangle {
        id: moveGrip
        visible: handles.active
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.margins: Math.round(6 * windowProps.fontScale)
        width: Math.round(32 * windowProps.fontScale)
        height: Math.round(32 * windowProps.fontScale)
        radius: Math.round(6 * windowProps.fontScale)
        color: moveMouse.pressed ? handles.handleHighlight : handles.handleColor

        // A hand, drawn from a palm, four fingers and a thumb, so that it needs no symbol font.
        Canvas {
            id: handIcon
            anchors.centerIn: parent
            width: Math.round(22 * windowProps.fontScale)
            height: Math.round(22 * windowProps.fontScale)
            onPaint: {
                const ctx = getContext("2d")
                ctx.reset()
                ctx.fillStyle = "#1a1b26"
                const k = width / 32
                roundRect(ctx, 8.5 * k, 14 * k, 15 * k, 13 * k, 3.5 * k)
                roundRect(ctx, 9 * k, 7 * k, 3.4 * k, 10 * k, 1.7 * k)
                roundRect(ctx, 13 * k, 4.5 * k, 3.4 * k, 12.5 * k, 1.7 * k)
                roundRect(ctx, 17 * k, 5.5 * k, 3.4 * k, 11.5 * k, 1.7 * k)
                roundRect(ctx, 21 * k, 8 * k, 3.4 * k, 9 * k, 1.7 * k)
                roundRect(ctx, 3.5 * k, 15.5 * k, 6 * k, 4.6 * k, 2.3 * k)
            }

            function roundRect(ctx, x, y, w, h, r) {
                ctx.beginPath()
                ctx.moveTo(x + r, y)
                ctx.arcTo(x + w, y, x + w, y + h, r)
                ctx.arcTo(x + w, y + h, x, y + h, r)
                ctx.arcTo(x, y + h, x, y, r)
                ctx.arcTo(x, y, x + w, y, r)
                ctx.closePath()
                ctx.fill()
            }
        }

        MouseArea {
            id: moveMouse
            anchors.fill: parent
            cursorShape: Qt.OpenHandCursor
            onPositionChanged: (mouse) => {
                if (!pressed)
                    return
                const point = mapToItem(null, mouse.x, mouse.y)
                handles.moveDragged(point.x, point.y)
            }
            onReleased: (mouse) => {
                const point = mapToItem(null, mouse.x, mouse.y)
                handles.moveDropped(point.x, point.y)
                handles.released()
            }
        }
    }

    Canvas {
        id: resizeCorner
        visible: handles.active
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        width: Math.round(30 * windowProps.fontScale)
        height: Math.round(30 * windowProps.fontScale)
        onPaint: {
            const ctx = getContext("2d")
            ctx.reset()
            ctx.fillStyle = resizeMouse.pressed || resizeMouse.containsMouse ? handles.handleHighlight : handles.handleColor
            ctx.beginPath()
            ctx.moveTo(width, 0)
            ctx.lineTo(width, height)
            ctx.lineTo(0, height)
            ctx.closePath()
            ctx.fill()
        }

    }

    // The clickable area is a square larger than the triangle drawn in the corner, so that the corner is easy to hit.
    MouseArea {
        id: resizeMouse
        visible: handles.active
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        width: Math.round(44 * windowProps.fontScale)
        height: Math.round(44 * windowProps.fontScale)
        hoverEnabled: true
        cursorShape: Qt.SizeFDiagCursor
        onContainsMouseChanged: resizeCorner.requestPaint()
        onPressedChanged: resizeCorner.requestPaint()
        // The handle stays at the corner while the drag lasts, because the pane is resized only on release.
        property real pressX: 0
        property real pressY: 0
        property int lastRows: 0
        property int lastCols: 0
        onPressed: (mouse) => {
            pressX = mouse.x
            pressY = mouse.y
            lastRows = handles.rowSpan
            lastCols = handles.colSpan
        }
        onPositionChanged: (mouse) => {
            if (!pressed)
                return
            const span = handles.spanFor(mouse.x - pressX, mouse.y - pressY)
            if (span.rows !== lastRows || span.cols !== lastCols) {
                lastRows = span.rows
                lastCols = span.cols
                handles.resizeDragged(span.rows, span.cols, span.width, span.height)
            }
        }
        onReleased: (mouse) => {
            const span = handles.spanFor(mouse.x - pressX, mouse.y - pressY)
            if (span.rows !== handles.rowSpan || span.cols !== handles.colSpan)
                handles.resizeRequested(span.rows, span.cols)
            handles.released()
        }
    }

    // The rows and columns that the pane spans when its corner is moved by (dx, dy), in whole blocks, and the pixel size
    // of that span. A block is the pane's size divided by its span, plus the space that follows it.
    function spanFor(dx, dy) {
        const pitchX = (width + gridSpacing) / colSpan
        const pitchY = (height + gridSpacing) / rowSpan
        const cols = Math.max(1, Math.round((width + dx + gridSpacing) / pitchX))
        const rows = Math.max(1, Math.round((height + dy + gridSpacing) / pitchY))
        return {
            rows: rows,
            cols: cols,
            width: cols * pitchX - gridSpacing,
            height: rows * pitchY - gridSpacing
        }
    }
}
