import QtQuick
import QtQuick.Controls as Controls
import jlqml

// Modal dialog that asks for the primary rank of the selected MPI tab, from the Mode menu in Main.qml. The field
// holds a rank number, 0 to the tab's last rank (`windowProps.primaryCount`). OK passes the tab's id and the
// field's text to Julia (Julia.setPrimaryRank), which returns an error text, shown while the dialog stays open, or ""
// when the rank was set and the dialog closes. Cancel, or Escape, changes nothing.
Controls.Dialog {
    id: dialog

    // The error from the last call to Julia, shown in red. It is "" when there is none.
    property string errorText: ""
    // The id of the MPI tab that the dialog was opened for.
    property int tabId: 0

    parent: Controls.Overlay.overlay
    anchors.centerIn: parent
    width: Math.round(360 * windowProps.fontScale)
    padding: Math.round(16 * windowProps.fontScale)
    modal: true
    focus: true
    closePolicy: Controls.Popup.CloseOnEscape
    title: "Primary rank"

    onAboutToShow: {
        dialog.tabId = windowProps.selected
        dialog.errorText = ""
        field.text = String(windowProps.primaryRank)
        field.selectAll()
        field.forceActiveFocus()
    }

    function confirm() {
        const error = Julia.setPrimaryRank(dialog.tabId, field.text)
        if (error === "")
            dialog.accept()
        else
            dialog.errorText = error
    }

    // Return and Enter are OK, when OK is enabled, whichever control has the focus.
    Shortcut {
        sequences: ["Return", "Enter"]
        enabled: dialog.visible && field.acceptableInput
        onActivated: dialog.confirm()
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

    component DialogButton: Controls.Button {
        id: button

        implicitWidth: Math.round(84 * windowProps.fontScale)
        implicitHeight: Math.round(30 * windowProps.fontScale)
        contentItem: Text {
            text: button.text
            color: button.enabled ? "#c0caf5" : "#565f89"
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            font.pixelSize: Math.round(13 * windowProps.fontScale)
        }
        background: Rectangle {
            radius: Math.round(3 * windowProps.fontScale)
            color: button.down ? "#1f2335" : "#292e42"
            border.color: "#292e42"
        }
    }

    contentItem: Column {
        spacing: Math.round(8 * windowProps.fontScale)
        Text {
            width: dialog.availableWidth
            text: "The rank whose pane Combined output shows, 0 to " + (windowProps.primaryCount - 1)
            color: "#a9b1d6"
            font.pixelSize: Math.round(13 * windowProps.fontScale)
            wrapMode: Text.WordWrap
        }

        Controls.TextField {
            id: field
            width: Math.round(96 * windowProps.fontScale)
            height: Math.round(30 * windowProps.fontScale)
            color: "#c0caf5"
            selectionColor: "#3d59a1"
            selectedTextColor: "#c0caf5"
            font.pixelSize: Math.round(14 * windowProps.fontScale)
            selectByMouse: true
            validator: IntValidator {
                bottom: 0
                top: Math.max(windowProps.primaryCount - 1, 0)
            }
            background: Rectangle {
                color: "#16161e"
                radius: Math.round(3 * windowProps.fontScale)
                border.color: field.activeFocus ? "#7aa2f7" : "#292e42"
            }
            onTextEdited: dialog.errorText = ""
        }

        Text {
            width: dialog.availableWidth
            visible: text !== ""
            text: dialog.errorText !== "" ? dialog.errorText
                : (field.acceptableInput ? "" : "Enter a whole number from 0 to " + (windowProps.primaryCount - 1))
            color: "#f7768e"
            font.pixelSize: Math.round(13 * windowProps.fontScale)
            wrapMode: Text.WordWrap
        }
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
                text: "OK"
                enabled: field.acceptableInput
                onClicked: dialog.confirm()
            }
        }
    }
}
