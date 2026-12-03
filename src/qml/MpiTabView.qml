import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import jlqml

// The view of one MPI tab, which Main.qml repeats over the open MPI tabs (`mpiTabs`). It has one Pane per MPI
// rank, in a grid of `mpiProps.columns` columns whose cells are of equal size, over the tab's `rankModel`.
// `mpiProps` holds the tab's properties, and `tabId` is the tab's id in Julia calls. While the job is starting,
// and when it has failed, the view shows `mpiProps.message` instead of the grid. The view is shown only while
// its tab is selected (`selectedId` is the id of the selected tab), so that its rank panes are sized and
// refilled only then. One rank pane has the keyboard focus at a time: a click on a pane gives it the focus
// (Pane.qml does this), and that pane keeps the focus when the tab is hidden and shown again. The first pane
// has the focus when the tab is first shown.
//
// The view has a Kill MPI button, which is enabled while the job can be killed. It opens KillDialog, which asks
// for confirmation; Julia then kills the job, and the rank panes keep their output. Once the job has ended, a
// Restart MPI button starts it again in the same panes. While one rank is zoomed (`mpiProps.single`), the grid has
// one column, so that the zoomed pane fills it, and the other rank panes are hidden (`zoomHidden`). While the tab's
// mode is combined (`mpiProps.combined`), every rank pane is hidden and a CombinedPane over `combinedModel` fills the
// space of the grid; it takes the keyboard focus. In the groups mode (`mpiProps.groupMode`), the rank panes are hidden
// and a GroupPane for each rank group in `groupModel` fills the grid instead; the first group pane takes the focus.
// While a group pane is zoomed (`mpiProps.groupZoomed`), it fills the grid and the other group panes are hidden.
//
// The Select, Zoom and Reset shortcuts, and the pane-number entry that follows the first two, are handled by Julia
// in the rank pane that has the focus (Pane.qml, `Julia.shortcutKey`; see Gui.jl). In the groups mode the same
// shortcuts and entry name a group pane by its number (GroupPane.qml, `Julia.groupShortcutKey`).
// The entry's prompt is shown in the bar above the grid. The Reset button (`Julia.resetSelection`) ends a zoom if one
// is active, and otherwise clears the selection. It is enabled while a rank or group pane is selected or zoomed
// (`mpiProps.canReset`).
Item {
    id: mpiTab

    required property int tabId
    required property var rankModel
    required property var mpiProps
    required property var combinedModel
    required property var groupModel
    required property int selectedId

    visible: tabId === selectedId

    // Index of the rank pane that has the focus last.
    property int focusIndex: 0

    function focusCurrent() {
        if (!mpiTab.visible)
            return
        if (mpiTab.mpiProps.combined) {
            combinedPane.forceActiveFocus()
            return
        }
        if (mpiTab.mpiProps.groupMode) {
            var shown = firstShownGroup()
            if (shown)
                shown.takeFocus()
            return
        }
        var cell = mpiRepeater.itemAt(mpiTab.focusIndex)
        if (cell)
            cell.forceActiveFocus()
    }

    // The first group pane that is shown, or null when none is.
    function firstShownGroup() {
        for (var i = 0; i < groupRepeater.count; i++) {
            var group = groupRepeater.itemAt(i)
            if (group && group.visible)
                return group
        }
        return null
    }

    // Gives the focus to the first rank pane that is shown. Called when the focused pane is hidden by a zoom, so that
    // the focus never rests on a hidden pane, which Julia would refuse to take keys for.
    function focusShown() {
        if (mpiTab.mpiProps.combined) {
            combinedPane.forceActiveFocus()
            return
        }
        if (mpiTab.mpiProps.groupMode) {
            var shown = firstShownGroup()
            if (shown)
                shown.takeFocus()
            return
        }
        for (var i = 0; i < mpiRepeater.count; i++) {
            var cell = mpiRepeater.itemAt(i)
            if (cell && cell.visible) {
                mpiTab.focusIndex = i
                cell.forceActiveFocus()
                return
            }
        }
    }

    onVisibleChanged: focusCurrent()

    // The panes that the mode shows are visible only after the properties settle.
    readonly property bool combined: mpiProps.combined
    readonly property bool groupMode: mpiProps.groupMode
    onCombinedChanged: Qt.callLater(mpiTab.focusCurrent)

    // Asks for confirmation before the job of this tab is killed. It is opened by the Kill MPI button.
    KillDialog {
        id: killDialog
        tabId: mpiTab.tabId
    }

    // Shown in place of the rank panes until the job has started. A failed launch keeps it.
    Text {
        x: 24
        width: mpiTab.width - 48
        y: (mpiTab.height - height) / 2
        visible: !mpiTab.mpiProps.panes
        text: mpiTab.mpiProps.message
        wrapMode: Text.WordWrap
        horizontalAlignment: Text.AlignHCenter
        color: mpiTab.mpiProps.messageFailed ? "#f7768e" : "#c0caf5"
        font.pixelSize: 16
    }

    // Above the grid: the state of the job, and the button for the next step, which is Kill MPI while the
    // job can be killed and Restart MPI once it has ended or was killed.
    Item {
        id: mpiBar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: 36
        visible: mpiTab.mpiProps.panes

        // The command the ranks run, shown on hover over the bar. The bar has a height even when its note is empty.
        HoverHandler {
            id: barHover
        }
        Controls.ToolTip.visible: barHover.hovered
        Controls.ToolTip.text: "Command: " + mpiTab.mpiProps.command
        Controls.ToolTip.delay: 500

        Text {
            id: barMessage
            anchors.left: parent.left
            anchors.right: parent.right
            // Leaves room for the Reset button (80 pixels wide) and for Kill MPI or Restart MPI (at most 112 pixels
            // wide), each with a gap of 12 pixels.
            anchors.rightMargin: 216
            anchors.verticalCenter: parent.verticalCenter
            // While the pane-number entry is open, the bar shows its prompt, and then the error of its last key.
            // Otherwise it shows the job's message, or else which ranks receive input while they are not all.
            text: mpiTab.mpiProps.entry !== ""
                ? mpiTab.mpiProps.entry + (mpiTab.mpiProps.entryError !== "" ? "  " + mpiTab.mpiProps.entryError : "")
                : (mpiTab.mpiProps.message !== "" ? mpiTab.mpiProps.message : mpiTab.mpiProps.routing)
            elide: Text.ElideRight
            color: mpiTab.mpiProps.entryError !== "" || mpiTab.mpiProps.messageFailed
                || mpiTab.mpiProps.status === "killed" ? "#f7768e" : "#a9b1d6"
            font.pixelSize: 13
        }

        // The buttons take no keyboard focus, so that the focus stays in a rank pane, where the shortcuts are read.
        // Clears the selection, so that input reaches every rank again. It is enabled while a rank is selected, and
        // is placed to the left of Kill MPI and Restart MPI. A zoom is not changed by it.
        Controls.Button {
            id: resetButton
            anchors.right: parent.right
            anchors.rightMargin: 124
            anchors.verticalCenter: parent.verticalCenter
            focusPolicy: Qt.NoFocus
            enabled: mpiTab.mpiProps.canReset
            text: "Reset"
            implicitWidth: 80
            implicitHeight: 28
            onClicked: Julia.resetSelection(mpiTab.tabId)

            contentItem: Text {
                text: resetButton.text
                color: resetButton.enabled ? "#c0caf5" : "#565f89"
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                font.pixelSize: 13
            }
            background: Rectangle {
                radius: 3
                color: resetButton.enabled && resetButton.down ? "#1f2335" : resetButton.enabled ? "#292e42" : "#1f2335"
                border.color: "#292e42"
            }
        }

        Controls.Button {
            id: killButton
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            visible: mpiTab.mpiProps.killable
            focusPolicy: Qt.NoFocus
            text: "Kill MPI"
            implicitWidth: 96
            implicitHeight: 28
            onClicked: killDialog.open()

            contentItem: Text {
                text: killButton.text
                color: "#c0caf5"
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                font.pixelSize: 13
            }
            background: Rectangle {
                radius: 3
                color: killButton.down ? "#5c2531" : "#7a2e3f"
                border.color: "#292e42"
            }
        }

        Controls.Button {
            id: restartButton
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            visible: mpiTab.mpiProps.status === "killed" || mpiTab.mpiProps.status === "ended"
            focusPolicy: Qt.NoFocus
            text: "Restart MPI"
            implicitWidth: 112
            implicitHeight: 28
            onClicked: Julia.restartMpi(mpiTab.tabId)

            contentItem: Text {
                text: restartButton.text
                color: "#c0caf5"
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                font.pixelSize: 13
            }
            background: Rectangle {
                radius: 3
                color: restartButton.down ? "#1f2335" : "#292e42"
                border.color: "#292e42"
            }
        }
    }

    GridLayout {
        anchors.top: mpiBar.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        visible: mpiTab.mpiProps.panes && !mpiTab.mpiProps.combined && !mpiTab.groupMode
        columns: mpiTab.mpiProps.single ? 1 : mpiTab.mpiProps.columns
        rowSpacing: 8
        columnSpacing: 8
        uniformCellWidths: true
        uniformCellHeights: true

        Repeater {
            id: mpiRepeater
            model: mpiTab.rankModel
            onCountChanged: mpiTab.focusCurrent()

            delegate: Pane {
                required property int index

                Layout.fillWidth: true
                Layout.fillHeight: true
                rankPane: true
                visible: mpiTab.visible && !props.zoomHidden
                onActiveFocusChanged: {
                    if (activeFocus)
                        mpiTab.focusIndex = index
                }
                onVisibleChanged: {
                    if (!visible && index === mpiTab.focusIndex)
                        mpiTab.focusShown()
                }
            }
        }
    }

    // In the groups mode, one GroupPane per rank group, in a grid of about square cells. While a group pane is zoomed,
    // the grid has one column, and the other group panes are hidden.
    GridLayout {
        anchors.top: mpiBar.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        visible: mpiTab.visible && mpiTab.mpiProps.panes && mpiTab.groupMode
        columns: mpiTab.mpiProps.groupZoomed ? 1 : Math.max(1, Math.ceil(Math.sqrt(groupRepeater.count)))
        rowSpacing: 8
        columnSpacing: 8
        uniformCellWidths: true
        uniformCellHeights: true

        Repeater {
            id: groupRepeater
            model: mpiTab.groupModel

            delegate: GroupPane {
                required property var groupRows

                Layout.fillWidth: true
                Layout.fillHeight: true
                tabId: mpiTab.tabId
                rowModel: groupRows
                visible: !mpiTab.mpiProps.groupZoomed || groupProps.zoomed
            }
        }
    }

    CombinedPane {
        id: combinedPane
        anchors.top: mpiBar.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        visible: mpiTab.visible && mpiTab.mpiProps.panes && mpiTab.mpiProps.combined
        tabId: mpiTab.tabId
        rowModel: mpiTab.combinedModel
        title: mpiTab.mpiProps.combinedTitle
        endText: mpiTab.mpiProps.combinedEndText
    }
}
