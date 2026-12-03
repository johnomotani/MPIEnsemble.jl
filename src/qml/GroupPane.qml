import QtQuick
import QtQuick.Controls as Controls
import jlqml

// One group pane of an MPI tab: the combined output of a rank group, a ListView over the group's HTML rows (see
// CombinedPanes.jl). MpiTabView.qml repeats it over the tab's `groupModel` in the groups mode. Keys and pastes go to
// the ranks that Julia gives for the tab (Julia.groupKey, Julia.groupPaste): every rank, as in the separate mode,
// or else the ranks of the selected or zoomed group panes. The header shows the pane's number and ranks, from
// `groupProps.label`. The Select button adds the pane to the selection, and the Zoom button shows only this pane;
// both are read in `groupProps` (`selected` and `zoomed`) and change through Julia.toggleGroupSelection and
// Julia.toggleGroupZoom. Its text can be selected with the mouse (RowSelector.qml), and a middle click pastes the PRIMARY
// selection. The Select and Zoom shortcuts, and the pane-number entry that follows them, act on the group
// pane whose number is typed (Julia.groupShortcutKey). The Remove button takes the group out of the tab
// (Julia.removeRankGroup), and the remaining group panes are then renumbered from 0. The pane does not report its
// size: the ranks keep the size of their own panes. While one of its ranks has ended, a banner at the bottom of the
// output says how they ended (`groupProps.endText`, which Gui.jl sets).
//
// The pane holds keyboard focus when it is clicked or when its tab gives it the focus. While `following` the view stays
// at the end of the output; scrolling away from the end stops it, and scrolling back to the end, or sending a key,
// resumes it. Shift+PageUp, Shift+PageDown, Ctrl+Home and Ctrl+End scroll and are not sent to the ranks.
Rectangle {
    id: pane
    color: "#24283b"
    border.color: activeFocus ? "#7aa2f7" : "#3b4261"
    border.width: 2
    radius: Math.round(4 * windowProps.fontScale)
    clip: true

    required property int tabId
    required property int groupId
    required property var rowModel
    required property var groupProps

    // Rearranging (Julia.setRearranging), as for a rank pane (see Pane.qml). Julia moves and resizes the group, and the
    // owner passes the drop position on as `moveDropped`.
    property bool rearrangeable: false
    property real gridSpacing: Math.round(8 * windowProps.fontScale)
    // The group's block in its grid, zero-based, and the number of rows and columns that it spans (see Julia.moveGroup).
    readonly property int gridRow: groupProps.gridRow || 0
    readonly property int gridColumn: groupProps.gridColumn || 0
    readonly property int gridRowSpan: groupProps.gridRowSpan || 1
    readonly property int gridColumnSpan: groupProps.gridColumnSpan || 1
    signal moveDragged(real sceneX, real sceneY)
    signal moveDropped(real sceneX, real sceneY)
    signal resizeDragged(int rows, int cols, real width, real height)
    signal resizeRequested(int rows, int cols)
    signal rearrangeReleased()

    RearrangeHandles {
        anchors.fill: parent
        active: pane.rearrangeable
        rowSpan: pane.groupProps.gridRowSpan
        colSpan: pane.groupProps.gridColumnSpan
        gridSpacing: pane.gridSpacing
        onMoveDragged: (sceneX, sceneY) => pane.moveDragged(sceneX, sceneY)
        onMoveDropped: (sceneX, sceneY) => pane.moveDropped(sceneX, sceneY)
        onResizeDragged: (rows, cols, width, height) => pane.resizeDragged(rows, cols, width, height)
        onResizeRequested: (rows, cols) => pane.resizeRequested(rows, cols)
        onReleased: pane.rearrangeReleased()
    }

    readonly property real cellW: metrics.advanceWidth / 10
    readonly property real cellH: Math.ceil(metrics.height)
    property bool following: true

    TextMetrics {
        id: metrics
        font.family: "monospace"
        font.pixelSize: Math.round(13 * windowProps.fontScale)
        text: "MMMMMMMMMM"
    }

    function snapToEnd() {
        view.syncing = true
        view.positionViewAtEnd()
        view.syncing = false
    }

    function resumeFollowing() {
        following = true
        snapToEnd()
    }

    function scrollBy(dy) {
        var maxY = Math.max(0, view.contentHeight - view.height)
        view.contentY = Math.max(0, Math.min(view.contentY + dy, maxY))
    }

    // The pane is given the focus by its tab, so that its keys are read.
    function takeFocus() {
        forceActiveFocus()
    }

    TextEdit {
        id: pasteBuffer
        visible: false
        textFormat: TextEdit.PlainText
    }

    Keys.onPressed: function (event) {
        // The Select, Zoom and Reset shortcuts are handled by Julia, and are not sent to any rank.
        if (Julia.groupShortcutKey(pane.tabId, pane.groupId, event.key, event.modifiers)) {
            event.accepted = true
            return
        }
        var shift = (event.modifiers & ~Qt.KeypadModifier) === Qt.ShiftModifier
        var ctrl = (event.modifiers & ~Qt.KeypadModifier) === Qt.ControlModifier
        if (shift && event.key === Qt.Key_PageUp) {
            scrollBy(-view.height)
        } else if (shift && event.key === Qt.Key_PageDown) {
            scrollBy(view.height)
        } else if (ctrl && event.key === Qt.Key_Home) {
            following = false
            view.contentY = 0
        } else if (ctrl && event.key === Qt.Key_End) {
            resumeFollowing()
        } else {
            var sent
            if (!selector.isModifierKey(event.key))
                Julia.rowSelectClear(pane.tabId, pane.groupId)
            if (Julia.isPasteChord(event.key, event.modifiers)) {
                pasteBuffer.text = ""
                pasteBuffer.paste()
                sent = Julia.groupPaste(pane.tabId, pane.groupId, pasteBuffer.text)
            } else {
                sent = Julia.groupKey(pane.tabId, pane.groupId, event.key, event.text, event.modifiers)
            }
            event.accepted = sent
            if (sent)
                resumeFollowing()
            return
        }
        event.accepted = true
    }

    ListView {
        id: view
        anchors.fill: parent
        anchors.margins: Math.round(6 * windowProps.fontScale)
        anchors.topMargin: Math.round(32 * windowProps.fontScale)
        clip: true
        model: pane.rowModel
        boundsBehavior: Flickable.StopAtBounds
        property bool syncing: false

        // Below the last row, space for the banner, which covers the bottom of the view (see CombinedPane.qml).
        footer: Item {
            width: view.width
            height: endBanner.visible ? endBanner.height + endBanner.anchors.margins : 0
        }

        // The view stays at the end while following, whenever the rows or their heights change.
        onContentHeightChanged: {
            if (pane.following)
                Qt.callLater(pane.snapToEnd)
        }

        // A scroll by the user decides whether the view follows the end. Scrolling that Julia or this file causes is not
        // a decision.
        onContentYChanged: {
            if (syncing || height <= 0 || !(moving || dragging))
                return
            pane.following = contentY >= contentHeight - height - pane.cellH
        }

        delegate: Text {
            required property string html
            width: view.width
            height: Math.max(implicitHeight, pane.cellH)
            text: html
            textFormat: Text.RichText
            wrapMode: Text.WrapAnywhere
            font.family: "monospace"
            font.pixelSize: Math.round(13 * windowProps.fontScale)
            color: "#c0caf5"
            verticalAlignment: Text.AlignTop
        }
    }

    RowSelector {
        id: selector
        view: view
        cellW: pane.cellW
        cellH: pane.cellH
        onFocusRequested: pane.takeFocus()
        onSelectStart: function (row, col) { Julia.rowSelectStart(pane.tabId, pane.groupId, row, col) }
        onSelectExtend: function (row, col) { Julia.rowSelectExtend(pane.tabId, pane.groupId, row, col) }
        onSelectWord: function (row, col) { Julia.rowSelectWord(pane.tabId, pane.groupId, row, col) }
        onSelectLine: function (row) { Julia.rowSelectLine(pane.tabId, pane.groupId, row) }
        onSelectEnd: Julia.rowSelectEnd(pane.tabId, pane.groupId)
        onMiddlePaste: function () {
            if (Julia.groupPasteSelection(pane.tabId, pane.groupId))
                pane.resumeFollowing()
        }
    }

    // Shown while one of the ranks of the group has ended, over the bottom of the output (see CombinedPane.qml).
    Rectangle {
        id: endBanner
        visible: pane.groupProps.endText !== ""
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: Math.round(8 * windowProps.fontScale)
        height: bannerText.implicitHeight + 16
        radius: Math.round(4 * windowProps.fontScale)
        color: "#292e42"
        border.color: "#e0af68"
        border.width: 1

        Text {
            id: bannerText
            anchors.fill: parent
            anchors.margins: Math.round(8 * windowProps.fontScale)
            text: pane.groupProps.endText
            wrapMode: Text.WordWrap
            color: "#c0caf5"
            font.pixelSize: Math.round(13 * windowProps.fontScale)
        }
    }

    // The header: the title at the top-left, and at the top-right the Zoom and Select buttons, then the Remove button.
    // All are above the output.
    Text {
        id: titleText
        anchors.left: parent.left
        anchors.leftMargin: Math.round(10 * windowProps.fontScale)
        anchors.right: zoomButton.left
        anchors.rightMargin: Math.round(8 * windowProps.fontScale)
        anchors.top: parent.top
        anchors.topMargin: Math.round(8 * windowProps.fontScale)
        text: pane.groupProps.label
        elide: Text.ElideRight
        color: "#a9b1d6"
        font.pixelSize: Math.round(13 * windowProps.fontScale)
    }

    Controls.Button {
        id: removeButton
        anchors.right: parent.right
        anchors.rightMargin: Math.round(8 * windowProps.fontScale)
        anchors.top: parent.top
        anchors.topMargin: Math.round(6 * windowProps.fontScale)
        focusPolicy: Qt.NoFocus
        text: "Remove"
        implicitWidth: Math.round(72 * windowProps.fontScale)
        implicitHeight: Math.round(22 * windowProps.fontScale)
        onClicked: Julia.removeRankGroup(pane.tabId, pane.groupId)

        contentItem: Text {
            text: removeButton.text
            color: "#c0caf5"
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            font.pixelSize: Math.round(12 * windowProps.fontScale)
        }
        background: Rectangle {
            radius: Math.round(3 * windowProps.fontScale)
            color: removeButton.down ? "#1f2335" : "#292e42"
            border.color: "#292e42"
        }
    }

    // The Select button, a square at the left of Remove, drawn as a cross while the pane is selected (see the rank panes'
    // selection box in Pane.qml). A press gives the pane the focus, so that the keyboard stays with the pane.
    Rectangle {
        id: selectButton
        readonly property real side: removeButton.implicitHeight
        anchors.top: parent.top
        anchors.topMargin: Math.round(6 * windowProps.fontScale)
        anchors.right: removeButton.left
        anchors.rightMargin: Math.round(4 * windowProps.fontScale)
        width: side
        height: side
        radius: Math.round(3 * windowProps.fontScale)
        color: selectMouse.containsMouse ? "#3b4261" : "#cc1f2335"
        border.color: groupProps.selected ? "#7aa2f7" : "#a9b1d6"
        border.width: 1

        // The two strokes of the cross, drawn only while the pane is selected.
        Rectangle {
            visible: groupProps.selected
            anchors.centerIn: parent
            width: selectButton.side * 0.8
            height: Math.round(2 * windowProps.fontScale)
            color: "#7aa2f7"
            rotation: 45
        }

        Rectangle {
            visible: groupProps.selected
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
            onPressed: pane.takeFocus()
            onClicked: Julia.toggleGroupSelection(pane.tabId, pane.groupId)
        }

        Controls.ToolTip.visible: selectMouse.containsMouse
        Controls.ToolTip.delay: 500
        Controls.ToolTip.text: groupProps.selected ? "Remove this group pane from the selection"
            : "Add this group pane to the selection"
    }

    // The Zoom button, a magnifying glass at the left of Select, which shows this pane alone while it is zoomed (see the
    // rank panes' zoom button in Pane.qml). A press gives the pane the focus.
    Rectangle {
        id: zoomButton
        readonly property real side: selectButton.side
        readonly property color ink: groupProps.zoomed ? "#7aa2f7" : "#a9b1d6"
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
            onPressed: pane.takeFocus()
            onClicked: Julia.toggleGroupZoom(pane.tabId, pane.groupId)
        }

        Controls.ToolTip.visible: zoomMouse.containsMouse
        Controls.ToolTip.delay: 500
        Controls.ToolTip.text: groupProps.zoomed ? "Show all group panes" : "Show only this group pane"
    }
}
