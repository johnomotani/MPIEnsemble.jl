import QtQuick
import QtQuick.Controls as Controls
import jlqml

// The combined output of an MPI tab: a ListView over the tab's combined row model, one HTML row per item (see
// CombinedPane.jl). A row is a line of the primary rank, or a line that other ranks printed and the primary did not,
// which starts with a label of those ranks; the last rows are the primary rank's unfinished lines, such as its
// prompt. MpiTabView.qml sets `tabId`, `rowModel` and `title` and shows this pane in place of the rank panes while the
// tab's mode is combined.
//
// Rows are wrapped to the width of the view. The view's size, in pixels and cells, is reported to Julia, which gives
// it to every rank. While `following` the view stays at the end of the output; scrolling away from the end stops
// it, and scrolling back to the end, or sending a key, resumes it. Shift+PageUp, Shift+PageDown, Ctrl+Home and
// Ctrl+End scroll and are not sent to the ranks.
//
// The pane holds keyboard focus when its owner gives it. Each key press goes to Julia, which sends it to every rank;
// the event is accepted only when Julia reports that it sent something. Ctrl+Shift+V reads the clipboard through
// `pasteBuffer`, a hidden TextEdit, and sends the text. The pane has no Select box or Zoom button: the rows belong to
// no single rank. Its text can be selected with the mouse (RowSelector.qml), and a middle click pastes the PRIMARY
// selection. Julia keeps the selection (see CombinedPanes.jl), and the ranks give no input for it. While one of the
// ranks has ended, a banner at the bottom of the output says how they ended (`endText`, which Gui.jl sets).
Rectangle {
    id: pane
    color: "#24283b"
    border.color: activeFocus ? "#7aa2f7" : "#3b4261"
    border.width: 2
    radius: Math.round(4 * windowProps.fontScale)
    required property int tabId
    required property var rowModel
    required property string title
    required property string endText

    readonly property real cellW: metrics.advanceWidth / 10
    readonly property real cellH: Math.ceil(metrics.height)
    property bool following: true

    TextMetrics {
        id: metrics
        font.family: "monospace"
        font.pixelSize: Math.round(13 * windowProps.fontScale)
        text: "MMMMMMMMMM"
    }

    // Gives the ranks the size of the view. A hidden pane reports nothing.
    function reportSize() {
        if (visible && view.width > 0 && view.height > 0)
            Julia.combinedSized(tabId, view.width, view.height, cellW, cellH)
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

    // Scrolls by `dy` pixels, within the content.
    function scrollBy(dy) {
        var maxY = Math.max(0, view.contentHeight - view.height)
        view.contentY = Math.max(0, Math.min(view.contentY + dy, maxY))
    }

    onVisibleChanged: {
        if (visible) {
            reportSize()
            resumeFollowing()
        }
    }

    Keys.onPressed: function (event) {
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
                Julia.rowSelectClear(pane.tabId, -1)
            if (Julia.isPasteChord(event.key, event.modifiers)) {
                pasteBuffer.text = ""
                pasteBuffer.paste()
                sent = Julia.combinedPaste(pane.tabId, pasteBuffer.text)
            } else {
                sent = Julia.combinedKey(pane.tabId, event.key, event.text, event.modifiers)
            }
            event.accepted = sent
            if (sent)
                resumeFollowing()
            return
        }
        event.accepted = true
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
        property bool syncing: false

        // Below the last row, space for the banner, which covers the bottom of the view. It is part of the scrollable
        // content, so the view's height, and so the terminal size, does not change.
        footer: Item {
            width: view.width
            height: endBanner.visible ? endBanner.height + endBanner.anchors.margins : 0
        }

        onWidthChanged: pane.reportSize()
        onHeightChanged: pane.reportSize()

        // The view stays at the end while following, whenever the rows or their heights change.
        onContentHeightChanged: {
            if (pane.following)
                Qt.callLater(pane.snapToEnd)
        }

        // A scroll by the user decides whether the view follows the end. Scrolling that Julia or this file causes
        // is not a decision.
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
        onFocusRequested: pane.forceActiveFocus()
        onSelectStart: function (row, col) { Julia.rowSelectStart(pane.tabId, -1, row, col) }
        onSelectExtend: function (row, col) { Julia.rowSelectExtend(pane.tabId, -1, row, col) }
        onSelectWord: function (row, col) { Julia.rowSelectWord(pane.tabId, -1, row, col) }
        onSelectLine: function (row) { Julia.rowSelectLine(pane.tabId, -1, row) }
        onSelectEnd: Julia.rowSelectEnd(pane.tabId, -1)
        onMiddlePaste: function () {
            if (Julia.combinedPasteSelection(pane.tabId))
                pane.resumeFollowing()
        }
    }

    // Scrollbar: the thumb shows the visible part of the content. A drag moves it, and a press on the track moves the
    // view by one page.
    Rectangle {
        id: bar
        readonly property real minThumb: Math.round(24 * windowProps.fontScale)
        readonly property real thumbHeight: Math.min(height, Math.max(minThumb, view.visibleArea.heightRatio * height))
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
            y: Math.min(bar.room, Math.max(0, view.visibleArea.yPosition * bar.height))
            radius: Math.round(3 * windowProps.fontScale)
            color: "#7aa2f7"
        }

        MouseArea {
            anchors.fill: parent
            acceptedButtons: Qt.LeftButton
            property bool dragging: false
            property real grabOffset: 0

            onPressed: function (mouse) {
                pane.forceActiveFocus()
                if (mouse.y >= thumb.y && mouse.y <= thumb.y + thumb.height) {
                    dragging = true
                    grabOffset = mouse.y - thumb.y
                } else {
                    dragging = false
                    pane.following = false
                    pane.scrollBy(mouse.y < thumb.y ? -view.height : view.height)
                }
            }

            onPositionChanged: function (mouse) {
                if (!dragging || bar.room <= 0)
                    return
                var f = Math.max(0, Math.min(1, (mouse.y - grabOffset) / bar.room))
                var maxY = Math.max(0, view.contentHeight - view.height)
                pane.following = f >= 1
                view.syncing = true
                view.contentY = f * maxY
                view.syncing = false
            }

            onReleased: dragging = false
        }
    }

    // Shown while one of the ranks has ended. It lies over the bottom of the output, which stays scrollable beneath it.
    Rectangle {
        id: endBanner
        visible: pane.endText !== ""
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
            text: pane.endText
            wrapMode: Text.WordWrap
            color: "#c0caf5"
            font.pixelSize: Math.round(13 * windowProps.fontScale)
        }
    }

    // The header: the pane's title, at the top-right of the output, left of the scrollbar. It takes no mouse input.
    Rectangle {
        enabled: false
        anchors.top: parent.top
        anchors.topMargin: Math.round(6 * windowProps.fontScale)
        anchors.right: bar.left
        anchors.rightMargin: Math.round(4 * windowProps.fontScale)
        width: titleText.implicitWidth + 10
        height: titleText.implicitHeight + Math.round(2 * windowProps.fontScale)
        radius: Math.round(4 * windowProps.fontScale)
        color: "#cc1f2335"

        Text {
            id: titleText
            anchors.centerIn: parent
            text: pane.title
            color: "#a9b1d6"
            font.pixelSize: Math.round(13 * windowProps.fontScale)
        }
    }
}
