import QtQuick
import QtQuick.Controls as Controls
import jlqml

// Terminal pane: a ListView over the pane's row model, one HTML row per item. Each pane is a REPL pane
// or the pane of one MPI rank (both in Main.qml and MpiTabView.qml), and sets `paneId`, `rowModel` and `props` from the model
// that repeats it. Calls to Julia name the pane with `paneId` first, except `isPasteChord`,
// which only looks at the key. The owner sets `visible` for the pane, and a pane that is hidden is not
// sized or refilled. The row height and the column width are measured with TextMetrics and reported to
// Julia, which sizes the terminal in cells. Julia decides the window position. This file reports user
// scrolling, applies the offset that Julia returns after a refill. When Julia says the pane is following,
// the view moves to the row Julia names (the cursor row, when it is above the end of the output) or to
// the end.
//
// A REPL pane takes the keyboard when it is shown. A rank pane (`rankPane`) takes it only when its owner
// gives it the focus, and its border is dim while it does not have the focus. A rank pane cannot be
// restarted, so its end prompt has no Restart button and Return does nothing there. A rank pane has a
// selection box, which Julia uses to choose the ranks that receive input. The box is checked with a cross
// while its rank is selected; input goes to the selected ranks, or to every rank when none is selected. A rank
// pane also has a zoom button, a magnifying
// glass which Julia uses to show its rank alone; it is highlighted while its rank is zoomed.
//
// The pane holds keyboard focus. Each key press is passed to Julia, which writes the bytes for the
// child process; the event is accepted only when Julia reports that it sent something. Ctrl+Shift+V
// reads the clipboard through `pasteBuffer`, a hidden TextEdit, and passes the text to Julia.
//
// Left-button drags select text, and Shift with a left-button press or drag moves the end of an existing
// selection. Julia keeps the selection, so this file sends the matrix row and the column under the
// pointer. A drag past the top or bottom edge scrolls the view a row at a time.
// Julia makes the selected text the PRIMARY selection. A middle-button press pastes the PRIMARY selection, as
// in a terminal, and sends it as Ctrl+Shift+V does.
//
// The scrollbar at the right draws the thumb from `props.thumbTop` and `props.thumbSize`, which are
// fractions of the whole output. Julia maps a drag or a track click to a view position. Jump keys
// are sent to Julia first, and never reach the child.
Rectangle {
    id: pane
    color: "#24283b"
    border.color: rankPane && !activeFocus ? "#3b4261" : "#7aa2f7"
    border.width: 2
    radius: Math.round(4 * windowProps.fontScale)
    required property int paneId
    required property var rowModel
    required property var props
    // True for the pane of an MPI rank. Such a pane is not given the focus when it is shown, its border is
    // dim without the focus, and it has no Restart button.
    property bool rankPane: false

    readonly property real cellW: metrics.advanceWidth / 10
    readonly property real cellH: Math.ceil(metrics.height)
    readonly property int refillCount: props.refill

    TextMetrics {
        id: metrics
        font.family: "monospace"
        font.pixelSize: Math.round(13 * windowProps.fontScale)
        text: "MMMMMMMMMM"
    }

    // Sizes the tab's terminal. A hidden pane reports nothing: it is sized when it is shown.
    function reportSize() {
        if (visible && view.width > 0 && view.height > 0)
            Julia.paneSized(paneId, view.width, view.height, cellW, cellH)
    }

    function snapToEnd() {
        view.syncing = true
        view.positionViewAtEnd()
        view.syncing = false
    }

    // `row` is a 1-based matrix row. The view moves only as far as needed to show it.
    function showRow(row) {
        view.syncing = true
        view.positionViewAtIndex(row - 1, ListView.Contain)
        view.syncing = false
    }

    // Puts the top of the view at a 1-based matrix row, as returned by Julia. A row of 0 means that
    // the pane is following, and the follow rule places the view on the next refill.
    function applyRow(row) {
        if (row <= 0)
            return
        view.syncing = true
        view.contentY = (row - 1) * cellH
        view.syncing = false
    }

    // Matrix row (1-based) at a y coordinate in the view, and the 1-based column at an x coordinate.
    // Both may fall outside the view during a drag; Julia clamps them.
    function slotAt(y) {
        return Math.floor((y + view.contentY) / cellH) + 1
    }

    function colAt(x) {
        return Math.floor(x / cellW) + 1
    }

    // Moves a following view to the row that Julia names, or to the end. Called after a refill, and when the
    // footer's height changes, which moves the end position.
    function followView() {
        if (!props.follow)
            return
        if (props.target > 0)
            showRow(props.target)
        else
            snapToEnd()
    }

    onRefillCountChanged: followView()

    // A shown pane is sized, and a REPL pane takes the keyboard. A pane that is hidden is sized when it
    // is shown again.
    function show() {
        reportSize()
        if (!rankPane)
            forceActiveFocus()
    }

    Component.onCompleted: {
        if (visible)
            show()
    }

    onVisibleChanged: {
        if (visible)
            show()
    }

    // Modifier keys alone leave the selection alone, so that Shift can be held before a Shift-click.
    function isModifierKey(key) {
        return key === Qt.Key_Shift || key === Qt.Key_Control || key === Qt.Key_Alt || key === Qt.Key_Meta
            || key === Qt.Key_AltGr || key === Qt.Key_CapsLock
    }

    Keys.onPressed: function (event) {
        // In an MPI tab, the Select and Zoom shortcuts and the pane-number entry are handled by Julia. A key that
        // Julia handles is not sent to any rank.
        if (rankPane && Julia.shortcutKey(pane.paneId, event.key, event.modifiers)) {
            event.accepted = true
            return
        }
        // After a REPL has ended, Return restarts it. Other keys are not sent. A rank cannot be restarted.
        if (!rankPane && props.ended && (event.key === Qt.Key_Return || event.key === Qt.Key_Enter)) {
            Julia.restartSession(pane.paneId)
            event.accepted = true
            return
        }
        // Jump keys scroll the view and are not sent to the child. They keep the selection.
        var row = Julia.scrollKey(pane.paneId, event.key, event.modifiers)
        if (row >= 0) {
            pane.applyRow(row)
            event.accepted = true
            return
        }
        if (!pane.isModifierKey(event.key))
            Julia.clearSelection(pane.paneId)
        if (Julia.isPasteChord(event.key, event.modifiers)) {
            pasteBuffer.text = ""
            pasteBuffer.paste()
            event.accepted = Julia.pasteText(pane.paneId, pasteBuffer.text)
        } else {
            event.accepted = Julia.keyPressed(pane.paneId, event.key, event.text, event.modifiers)
        }
    }

    TextEdit {
        id: pasteBuffer
        visible: false
        textFormat: TextEdit.PlainText
    }

    ListView {
        id: view
        anchors.fill: parent
        anchors.margins: Math.round(6 * windowProps.fontScale)
        anchors.rightMargin: Math.round(22 * windowProps.fontScale)
        clip: true
        model: rowModel
        boundsBehavior: Flickable.StopAtBounds
        // Below the last row, space for the end prompt, which covers the bottom of the view. It is part of the
        // scrollable content, so the view's height, and so the terminal size, does not change.
        footer: Item {
            width: view.width
            height: props.ended ? endPrompt.height + endPrompt.anchors.margins : 0
            onHeightChanged: pane.followView()
        }
        property bool syncing: false

        onWidthChanged: pane.reportSize()
        onHeightChanged: pane.reportSize()

        onContentYChanged: {
            if (syncing || height <= 0)
                return
            var first = Math.max(1, Math.floor(contentY / pane.cellH) + 1)
            var count = Math.ceil(height / pane.cellH)
            // Within one row of the end counts as the end: a wheel scroll can stop just short of it.
            var atEnd = contentY >= contentHeight - height - pane.cellH
            var shift = Julia.userScrolled(pane.paneId, first, count, atEnd)
            if (shift != 0) {
                // The matrix moved by `shift` rows; keep the same rows in view.
                syncing = true
                contentY -= shift * pane.cellH
                syncing = false
            }
        }

        delegate: Text {
            required property string html
            width: view.width
            height: pane.cellH
            text: html
            textFormat: Text.RichText
            wrapMode: Text.NoWrap
            font.family: "monospace"
            font.pixelSize: Math.round(13 * windowProps.fontScale)
            color: "#c0caf5"
            verticalAlignment: Text.AlignVCenter
        }
    }

    // A rank pane that does not receive input from the focused pane is dimmed over its output. It takes no
    // mouse input, so the output beneath still gets presses and drags.
    Rectangle {
        anchors.fill: view
        color: "#1a1b26"
        opacity: props.dimmed ? 0.5 : 0
        enabled: false
    }

    // Scrollbar. The thumb's size and position are fractions of the whole output, which Julia supplies
    // (see `PaneModel.scrollbar_state`). The thumb is at least `minThumb` pixels, so that it can be
    // grabbed at any output length. A drag keeps the pointer's offset in the thumb, and Julia maps the
    // thumb's fraction to the view. A press on the track moves the view by one page.
    Rectangle {
        id: bar
        readonly property real minThumb: Math.round(24 * windowProps.fontScale)
        readonly property real thumbHeight: Math.min(height, Math.max(minThumb, props.thumbSize * height))
        readonly property real room: height - thumbHeight

        anchors.top: parent.top
        anchors.bottom: parent.bottom
        anchors.right: parent.right
        anchors.topMargin: Math.round(6 * windowProps.fontScale)
        anchors.bottomMargin: Math.round(6 * windowProps.fontScale)
        anchors.rightMargin: Math.round(6 * windowProps.fontScale)
        width: Math.round(12 * windowProps.fontScale)
        radius: Math.round(3 * windowProps.fontScale)
        color: "#1f2335"

        Rectangle {
            id: thumb
            width: parent.width
            height: bar.thumbHeight
            y: props.thumbTop * bar.room
            radius: Math.round(3 * windowProps.fontScale)
            color: "#7aa2f7"
        }

        MouseArea {
            id: barMouse
            anchors.fill: parent
            acceptedButtons: Qt.LeftButton
            property bool dragging: false
            property real grabOffset: 0

            onPressed: function (mouse) {
                pane.forceActiveFocus()
                var t = thumb.y
                if (mouse.y >= t && mouse.y <= t + thumb.height) {
                    dragging = true
                    grabOffset = mouse.y - t
                } else {
                    dragging = false
                    pane.applyRow(Julia.pageView(pane.paneId, mouse.y < t ? -1 : 1))
                }
            }

            onPositionChanged: function (mouse) {
                if (!dragging || bar.room <= 0)
                    return
                var f = Math.max(0, Math.min(1, (mouse.y - grabOffset) / bar.room))
                pane.applyRow(Julia.scrollToFraction(pane.paneId, f))
            }

            onReleased: dragging = false
        }
    }

    // Mouse selection. A press starts a selection, and a second or third press within half a second
    // and near the first selects a word or a line. A press with Shift moves the active end of the
    // selection instead, and is not counted as a click. A drag extends the selection when it started
    // with a plain press (clicks === 1) or with Shift (`dragSelects`).
    MouseArea {
        id: selector
        anchors.fill: view
        acceptedButtons: Qt.LeftButton | Qt.MiddleButton
        property int clicks: 0
        property real lastTime: 0
        property real lastX: -1000
        property real lastY: -1000
        property real dragX: 0
        property real dragY: 0
        property bool dragSelects: false

        onPressed: function (mouse) {
            pane.forceActiveFocus()
            if (mouse.button === Qt.MiddleButton) {
                dragSelects = false
                Julia.pasteSelection(pane.paneId)
                return
            }
            var slot = pane.slotAt(mouse.y)
            var col = pane.colAt(mouse.x)
            dragX = mouse.x
            dragY = mouse.y
            if (mouse.modifiers & Qt.ShiftModifier) {
                clicks = 0
                lastTime = 0
                dragSelects = true
                Julia.selectionExtendStart(pane.paneId, slot, col)
                return
            }
            var now = Date.now()
            var near = Math.abs(mouse.x - lastX) <= pane.cellW && Math.abs(mouse.y - lastY) <= pane.cellH
            clicks = (near && now - lastTime < 500) ? clicks % 3 + 1 : 1
            lastTime = now
            lastX = mouse.x
            lastY = mouse.y
            dragSelects = clicks === 1
            if (clicks === 1)
                Julia.selectionStart(pane.paneId, slot, col)
            else if (clicks === 2)
                Julia.selectWord(pane.paneId, slot, col)
            else
                Julia.selectLine(pane.paneId, slot)
        }

        onPositionChanged: function (mouse) {
            dragX = mouse.x
            dragY = mouse.y
            if (pressed && dragSelects)
                Julia.selectionExtend(pane.paneId, pane.slotAt(mouse.y), pane.colAt(mouse.x))
        }

        onReleased: function (mouse) {
            if (mouse.button === Qt.LeftButton)
                Julia.selectionEnd(pane.paneId)
        }

        // While a drag is above or below the view, scroll one row per tick and extend the selection
        // to the row at the edge that is now visible.
        Timer {
            id: edgeScroll
            interval: 40
            repeat: true
            running: selector.pressed && selector.dragSelects && (selector.dragY < 0 || selector.dragY > view.height)
            onTriggered: {
                var dir = selector.dragY < 0 ? -1 : 1
                var maxY = Math.max(0, view.contentHeight - view.height)
                view.contentY = Math.max(0, Math.min(view.contentY + dir * pane.cellH, maxY))
                var first = Math.floor(view.contentY / pane.cellH) + 1
                var last = Math.floor((view.contentY + view.height - 1) / pane.cellH) + 1
                Julia.selectionExtend(pane.paneId, dir < 0 ? first : last, pane.colAt(selector.dragX))
            }
        }
    }
    // The MPI rank of a rank pane, at the top-right of the output, left of the zoom button. It takes no
    // mouse input, so presses and drags reach the output beneath it, and it is not part of the text selection.
    Rectangle {
        id: rankBadge
        readonly property real padX: Math.round(5 * windowProps.fontScale)
        readonly property real padY: Math.round(1 * windowProps.fontScale)
        readonly property real minWidth: Math.round(20 * windowProps.fontScale)
        visible: props.rankLabel !== ""
        enabled: false
        anchors.top: parent.top
        anchors.topMargin: Math.round(6 * windowProps.fontScale)
        anchors.right: zoomButton.left
        anchors.rightMargin: Math.round(4 * windowProps.fontScale)
        width: Math.max(minWidth, badgeText.implicitWidth + 2 * padX)
        height: badgeText.implicitHeight + 2 * padY
        radius: Math.round(4 * windowProps.fontScale)
        color: "#cc1f2335"

        Text {
            id: badgeText
            anchors.centerIn: parent
            text: props.rankLabel
            color: "#a9b1d6"
            font.pixelSize: Math.round(13 * windowProps.fontScale)
        }
    }

    // The zoom button of a rank pane, between the rank badge and the selection box. It is a square the height
    // of the rank badge, drawn as a magnifying glass: a ring and a handle. Clicking it shows the rank alone, or
    // shows every rank again when it is zoomed (Julia.toggleZoom). A press gives the pane the focus, as the
    // selection box does, so that the keyboard stays with the rank.
    Rectangle {
        id: zoomButton
        readonly property real side: rankBadge.height
        readonly property color ink: props.zoomed ? "#7aa2f7" : "#a9b1d6"
        visible: rankPane
        anchors.top: parent.top
        anchors.topMargin: Math.round(6 * windowProps.fontScale)
        anchors.right: selectButton.left
        anchors.rightMargin: Math.round(4 * windowProps.fontScale)
        width: side
        height: side
        radius: Math.round(3 * windowProps.fontScale)
        color: zoomMouse.containsMouse ? "#3b4261" : "#cc1f2335"
        border.color: ink
        border.width: 1

        // The ring of the lens, and its handle, which starts at the ring's lower right edge.
        Rectangle {
            x: zoomButton.side * 0.15
            y: zoomButton.side * 0.15
            width: zoomButton.side * 0.54
            height: width
            radius: width / 2
            color: "transparent"
            border.color: zoomButton.ink
            border.width: 2
        }

        Rectangle {
            x: zoomButton.side * 0.73 - width / 2
            y: zoomButton.side * 0.73 - height / 2
            width: zoomButton.side * 0.34
            height: Math.round(2 * windowProps.fontScale)
            rotation: 45
            color: zoomButton.ink
        }

        MouseArea {
            id: zoomMouse
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.LeftButton
            onPressed: pane.forceActiveFocus()
            onClicked: Julia.toggleZoom(pane.paneId)
        }

        Controls.ToolTip.visible: zoomMouse.containsMouse
        Controls.ToolTip.delay: 500
        Controls.ToolTip.text: props.zoomed ? "Show all ranks" : "Show only this rank"
    }

    // The selection box of a rank pane, at the top-right of the output, just left of the scrollbar. It is a
    // square the height of the rank badge. It shows `props.selected` as a cross. Clicking it adds the rank to
    // the selection, or removes it (Julia.toggleRank). A press gives the pane the focus, so that the keyboard
    // stays with a rank pane after the click. The tooltip says what the click does.
    Rectangle {
        id: selectButton
        readonly property real side: rankBadge.height
        visible: rankPane
        anchors.top: parent.top
        anchors.topMargin: Math.round(6 * windowProps.fontScale)
        anchors.right: bar.left
        anchors.rightMargin: Math.round(4 * windowProps.fontScale)
        width: side
        height: side
        radius: Math.round(3 * windowProps.fontScale)
        color: selectMouse.containsMouse ? "#3b4261" : "#cc1f2335"
        border.color: props.selected ? "#7aa2f7" : "#a9b1d6"
        border.width: 1

        // The two strokes of the cross, drawn only while the box is checked.
        Rectangle {
            visible: props.selected
            anchors.centerIn: parent
            width: selectButton.side * 0.8
            height: Math.round(2 * windowProps.fontScale)
            color: "#7aa2f7"
            rotation: 45
        }

        Rectangle {
            visible: props.selected
            anchors.centerIn: parent
            width: selectButton.side * 0.8
            height: Math.round(2 * windowProps.fontScale)
            color: "#7aa2f7"
            rotation: -45
        }

        MouseArea {
            id: selectMouse
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.LeftButton
            onPressed: pane.forceActiveFocus()
            onClicked: Julia.toggleRank(pane.paneId)
        }

        Controls.ToolTip.visible: selectMouse.containsMouse
        Controls.ToolTip.delay: 500
        Controls.ToolTip.text: props.selected ? "Remove this rank from the selection" : "Add this rank to the selection"
    }

    // Rearranging (Julia.setRearranging): a rank pane whose tab can be rearranged has the handles of RearrangeHandles.qml.
    property bool rearrangeable: false
    property real gridSpacing: Math.round(8 * windowProps.fontScale)
    // The pane's block in its grid, zero-based, and the number of rows and columns that it spans (see Julia.moveRank).
    readonly property int gridRow: props.gridRow || 0
    readonly property int gridColumn: props.gridColumn || 0
    readonly property int gridRowSpan: props.gridRowSpan || 1
    readonly property int gridColumnSpan: props.gridColumnSpan || 1
    signal moveDragged(real sceneX, real sceneY)
    signal moveDropped(real sceneX, real sceneY)
    signal resizeDragged(int rows, int cols, real width, real height)
    signal resizeRequested(int rows, int cols)
    signal rearrangeReleased()

    RearrangeHandles {
        anchors.fill: parent
        active: pane.rankPane && pane.rearrangeable
        // REPL panes have no grid placement, and their handles are hidden, so the spans default to one block.
        rowSpan: props.gridRowSpan || 1
        colSpan: props.gridColumnSpan || 1
        gridSpacing: pane.gridSpacing
        onMoveDragged: (sceneX, sceneY) => pane.moveDragged(sceneX, sceneY)
        onMoveDropped: (sceneX, sceneY) => pane.moveDropped(sceneX, sceneY)
        onResizeDragged: (rows, cols, width, height) => pane.resizeDragged(rows, cols, width, height)
        onResizeRequested: (rows, cols) => pane.resizeRequested(rows, cols)
        onReleased: pane.rearrangeReleased()
    }

    // Shown after the REPL has ended, or after a rank's connection has failed. It lies over the bottom of the
    // output, which stays scrollable and selectable beneath it. Return also restarts (see Keys.onPressed).
    Rectangle {
        id: endPrompt
        visible: props.ended
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: Math.round(8 * windowProps.fontScale)
        height: Math.round(36 * windowProps.fontScale)
        radius: Math.round(4 * windowProps.fontScale)
        color: "#292e42"
        border.color: "#e0af68"
        border.width: 1

        Text {
            anchors.left: parent.left
            anchors.leftMargin: Math.round(12 * windowProps.fontScale)
            anchors.right: rankPane ? parent.right : restartButton.left
            anchors.rightMargin: Math.round(12 * windowProps.fontScale)
            anchors.verticalCenter: parent.verticalCenter
            text: props.exitText
            elide: Text.ElideRight
            color: "#c0caf5"
            font.pixelSize: Math.round(13 * windowProps.fontScale)
        }

        Rectangle {
            id: restartButton
            visible: !pane.rankPane
            anchors.right: parent.right
            anchors.rightMargin: Math.round(6 * windowProps.fontScale)
            anchors.verticalCenter: parent.verticalCenter
            width: Math.round(84 * windowProps.fontScale)
            height: Math.round(26 * windowProps.fontScale)
            radius: Math.round(3 * windowProps.fontScale)
            color: restartMouse.containsMouse ? "#7aa2f7" : "#3b4261"

            Text {
                anchors.centerIn: parent
                text: "Restart"
                color: restartMouse.containsMouse ? "#1a1b26" : "#c0caf5"
                font.pixelSize: Math.round(13 * windowProps.fontScale)
            }

            MouseArea {
                id: restartMouse
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.LeftButton
                onPressed: pane.forceActiveFocus()
                onClicked: Julia.restartSession(pane.paneId)
            }
        }
    }
}
