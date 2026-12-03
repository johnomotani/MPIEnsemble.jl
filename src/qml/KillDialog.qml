import QtQuick
import QtQuick.Controls as Controls
import jlqml

// Modal dialog that asks for confirmation before the MPI job of an MPI tab is killed. Kill passes the tab's
// id to Julia (Julia.killMpi). Cancel, or Escape, passes nothing, so the job keeps running. Main.qml opens it
// from the Kill MPI button. Return or Enter is Kill, as the button is.
Controls.Dialog {
    id: dialog

    // The id of the MPI tab whose job is killed.
    required property int tabId

    parent: Controls.Overlay.overlay
    anchors.centerIn: parent
    width: Math.round(360 * windowProps.fontScale)
    padding: Math.round(16 * windowProps.fontScale)
    modal: true
    closePolicy: Controls.Popup.CloseOnEscape
    title: "Kill MPI"

    onAccepted: Julia.killMpi(dialog.tabId)

    // Return and Enter accept the dialog, whichever control has the focus.
    Shortcut {
        sequences: ["Return", "Enter"]
        enabled: dialog.visible
        onActivated: dialog.accept()
    }

    background: Rectangle {
        color: "#1f2335"
        border.color: "#292e42"
        radius: Math.round(4 * windowProps.fontScale)
    }

    header: Text {
        text: dialog.title
        color: "#c0caf5"
        font.pixelSize: Math.round(14 * windowProps.fontScale)
        font.bold: true
        leftPadding: Math.round(16 * windowProps.fontScale)
        rightPadding: Math.round(16 * windowProps.fontScale)
        topPadding: Math.round(12 * windowProps.fontScale)
        bottomPadding: Math.round(4 * windowProps.fontScale)
    }

    // A button in the dark palette. `danger` marks the button that kills the job.
    component DialogButton: Controls.Button {
        id: button
        property bool danger: false

        implicitWidth: Math.round(84 * windowProps.fontScale)
        implicitHeight: Math.round(30 * windowProps.fontScale)
        contentItem: Text {
            text: button.text
            color: "#c0caf5"
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            font.pixelSize: Math.round(13 * windowProps.fontScale)
        }
        background: Rectangle {
            radius: Math.round(3 * windowProps.fontScale)
            color: button.danger ? (button.down ? "#5c2531" : "#7a2e3f") : (button.down ? "#1f2335" : "#292e42")
            border.color: "#292e42"
        }
    }

    contentItem: Text {
        width: dialog.availableWidth
        text: "Stop every rank of this MPI job now. The output of each rank stays in its pane."
        color: "#a9b1d6"
        font.pixelSize: Math.round(13 * windowProps.fontScale)
        wrapMode: Text.WordWrap
    }

    footer: Item {
        implicitHeight: Math.round(50 * windowProps.fontScale)
        Row {
            anchors.right: parent.right
            anchors.rightMargin: Math.round(16 * windowProps.fontScale)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Math.round(8 * windowProps.fontScale)
            DialogButton {
                text: "Cancel"
                onClicked: dialog.reject()
            }
            DialogButton {
                text: "Kill"
                danger: true
                onClicked: dialog.accept()
            }
        }
    }
}
