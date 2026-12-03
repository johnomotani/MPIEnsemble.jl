import QtQuick
import QtQuick.Controls as Controls
import jlqml

// One group pane of an MPI tab: the combined output of a rank group, a ListView over the group's HTML rows (see
// CombinedPanes.jl). MpiTabView.qml repeats it over the tab's `groupModel` in the groups mode. Keys and pastes go to
// every rank of the group (Julia.groupKey, Julia.groupPaste), as in the combined pane, which sends them to every rank.
// The Remove button takes the group out of the tab (Julia.removeRankGroup). The pane does not report its size: the
// ranks keep the size of their own panes.
//
// The pane holds keyboard focus when it is clicked or when its tab gives it the focus. While `following` the view stays
// at the end of the output; scrolling away from the end stops it, and scrolling back to the end, or sending a key,
// resumes it. Shift+PageUp, Shift+PageDown, Ctrl+Home and Ctrl+End scroll and are not sent to the ranks.
Rectangle {
    id: pane
    color: "#24283b"
    border.color: activeFocus ? "#7aa2f7" : "#3b4261"
    border.width: 2
    radius: 4
    clip: true

    required property int tabId
    required property int groupId
    required property string title
    required property var rowModel

    readonly property real cellH: Math.ceil(metrics.height)
    property bool following: true

    TextMetrics {
        id: metrics
        font.family: "monospace"
        font.pixelSize: 13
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
        anchors.margins: 6
        anchors.topMargin: 32
        clip: true
        model: pane.rowModel
        boundsBehavior: Flickable.StopAtBounds
        property bool syncing: false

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
            font.pixelSize: 13
            color: "#c0caf5"
            verticalAlignment: Text.AlignTop
        }
    }

    MouseArea {
        anchors.fill: view
        acceptedButtons: Qt.LeftButton
        propagateComposedEvents: true
        onPressed: function (mouse) {
            pane.takeFocus()
            mouse.accepted = false
        }
    }

    // The header: the title at the top-left, and the Remove button at the top-right. Both are above the output.
    Text {
        id: titleText
        anchors.left: parent.left
        anchors.leftMargin: 10
        anchors.top: parent.top
        anchors.topMargin: 8
        text: pane.title
        color: "#a9b1d6"
        font.pixelSize: 13
    }

    Controls.Button {
        id: removeButton
        anchors.right: parent.right
        anchors.rightMargin: 8
        anchors.top: parent.top
        anchors.topMargin: 6
        focusPolicy: Qt.NoFocus
        text: "Remove"
        implicitWidth: 72
        implicitHeight: 22
        onClicked: Julia.removeRankGroup(pane.tabId, pane.groupId)

        contentItem: Text {
            text: removeButton.text
            color: "#c0caf5"
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            font.pixelSize: 12
        }
        background: Rectangle {
            radius: 3
            color: removeButton.down ? "#1f2335" : "#292e42"
            border.color: "#292e42"
        }
    }
}
