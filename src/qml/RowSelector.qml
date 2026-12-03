import QtQuick

// Mouse selection over a ListView of rich text rows: the output of a combined pane or a group pane (CombinedPane.qml,
// GroupPane.qml). Each row is a Text item, which gives the column of a point with `positionAt`. A press starts a
// selection; a second or third press within half a second, and near the first, selects a word or a line; a press with
// Shift, or a drag that started with a plain press, extends it. A drag above or below the view scrolls it a row at a
// time. Rows and columns are passed on counted from 1, as Julia counts them. A middle press emits `middlePaste`.
// Every press emits `focusRequested`, so that the owner can take the keyboard.
MouseArea {
    id: selector

    required property ListView view
    required property real cellW
    required property real cellH

    signal focusRequested()
    signal selectStart(int row, int col)
    signal selectExtend(int row, int col)
    signal selectWord(int row, int col)
    signal selectLine(int row)
    signal selectEnd()
    signal middlePaste()

    // Modifier keys alone leave the selection alone, so that Shift can be held before a Shift-click.
    function isModifierKey(key) {
        return key === Qt.Key_Shift || key === Qt.Key_Control || key === Qt.Key_Alt || key === Qt.Key_Meta
            || key === Qt.Key_AltGr || key === Qt.Key_CapsLock
    }

    // The row and column under the point (x, y) of the view, or null when no row is drawn there. A row is a Text item
    // that wraps at any character, in a monospace font, so the column follows from the line that the point is on and
    // its offset within that line. Text has no positionAt in this Qt version.
    function locate(x, y) {
        var cy = y + view.contentY
        var i = view.indexAt(x, cy)
        if (i < 0)
            return null
        var item = view.itemAtIndex(i)
        if (!item)
            return null
        var perLine = Math.max(1, Math.floor(item.width / cellW))
        var line = Math.max(0, Math.floor((cy - item.y) / cellH))
        var offset = Math.max(0, Math.floor((x - item.x) / cellW))
        return { row: i + 1, col: line * perLine + offset + 1 }
    }

    // The first (top) or last (bottom) row that is drawn in the view, as a 0-based index, or -1.
    function edgeIndex(top) {
        return view.indexAt(4, top ? view.contentY + 1 : view.contentY + view.height - 1)
    }

    anchors.fill: view
    acceptedButtons: Qt.LeftButton | Qt.MiddleButton

    property int clicks: 0
    property real lastTime: 0
    property real lastX: -1000
    property real lastY: -1000
    property real dragY: 0
    property bool dragSelects: false

    onPressed: function (mouse) {
        selector.focusRequested()
        dragSelects = false
        if (mouse.button === Qt.MiddleButton) {
            selector.middlePaste()
            return
        }
        dragY = mouse.y
        var p = locate(mouse.x, mouse.y)
        if (!p)
            return
        if (mouse.modifiers & Qt.ShiftModifier) {
            clicks = 0
            lastTime = 0
            dragSelects = true
            selector.selectExtend(p.row, p.col)
            return
        }
        var now = Date.now()
        var near = Math.abs(mouse.x - lastX) <= cellW && Math.abs(mouse.y - lastY) <= cellH
        clicks = (near && now - lastTime < 500) ? clicks % 3 + 1 : 1
        lastTime = now
        lastX = mouse.x
        lastY = mouse.y
        dragSelects = clicks === 1
        if (clicks === 1)
            selector.selectStart(p.row, p.col)
        else if (clicks === 2)
            selector.selectWord(p.row, p.col)
        else
            selector.selectLine(p.row)
    }

    onPositionChanged: function (mouse) {
        dragY = mouse.y
        if (!pressed || !dragSelects || dragY < 0 || dragY > view.height)
            return
        var p = locate(mouse.x, mouse.y)
        if (p)
            selector.selectExtend(p.row, p.col)
    }

    onReleased: function (mouse) {
        if (mouse.button === Qt.LeftButton) {
            dragSelects = false
            selector.selectEnd()
        }
    }

    // While a drag is above or below the view, scroll a row per tick and extend the selection to the row at the edge
    // that is now drawn. The column is the first at the top and past the end of the row at the bottom; Julia clamps it.
    Timer {
        id: edgeScroll
        interval: 40
        repeat: true
        running: selector.pressed && selector.dragSelects && (selector.dragY < 0 || selector.dragY > view.height)
        onTriggered: {
            var up = selector.dragY < 0
            var maxY = Math.max(0, view.contentHeight - view.height)
            view.contentY = Math.max(0, Math.min(view.contentY + (up ? -selector.cellH : selector.cellH), maxY))
            var i = selector.edgeIndex(up)
            if (i >= 0)
                selector.selectExtend(i + 1, up ? 1 : 100000)
        }
    }
}
