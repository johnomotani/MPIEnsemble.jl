import QtQuick

// One group pane of an MPI tab: the combined output of a rank group, a ListView over the group's HTML rows (see
// CombinedPanes.jl). MpiTabView.qml repeats it over the tab's `groupModel` in the groups mode. Unlike the combined pane
// it takes no keys and does not report its size: its ranks are not sent input from it, and their panes keep their size.
// The output follows the end while the view is at the end, and the title is shown at the top-right.
Rectangle {
    id: pane
    color: "#24283b"
    border.color: "#3b4261"
    border.width: 2
    radius: 4
    clip: true

    required property string title
    required property var rowModel

    readonly property real cellH: Math.ceil(metrics.height)

    TextMetrics {
        id: metrics
        font.family: "monospace"
        font.pixelSize: 13
        text: "MMMMMMMMMM"
    }

    ListView {
        id: view
        anchors.fill: parent
        anchors.margins: 6
        clip: true
        model: pane.rowModel
        boundsBehavior: Flickable.StopAtBounds

        // The view stays at the end while it was at the end before the rows changed.
        onContentHeightChanged: {
            if (contentY >= contentHeight - height - 2 * pane.cellH)
                Qt.callLater(view.positionViewAtEnd)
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

    // The title, at the top-right of the output. It takes no mouse input.
    Rectangle {
        enabled: false
        anchors.top: parent.top
        anchors.topMargin: 6
        anchors.right: parent.right
        anchors.rightMargin: 6
        width: titleText.implicitWidth + 10
        height: titleText.implicitHeight + 2
        radius: 4
        color: "#cc1f2335"

        Text {
            id: titleText
            anchors.centerIn: parent
            text: pane.title
            color: "#a9b1d6"
            font.pixelSize: 13
        }
    }
}
