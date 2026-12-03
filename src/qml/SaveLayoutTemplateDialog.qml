import QtQuick
import QtQuick.Controls as Controls
import jlqml

// Modal dialog that saves the placement of the panes of the selected MPI tab as a layout template, from the Rearrange
// menu in Main.qml. The field takes the template's name, which starts as the next default name, "layout1", "layout2" and
// so on (from Julia.defaultLayoutTemplateName). The 'Store for this project only' box stores the template in the local project's settings
// instead of the global file, as the other settings do. Save asks Julia to save the placement (Julia.saveLayoutTemplate),
// which returns an error text, shown while the dialog stays open, or "" when the template was saved and the dialog
// closes. Enter in the field is Save, and Cancel or Escape saves nothing.
Controls.Dialog {
    id: dialog

    // The id of the MPI tab that the dialog was opened for.
    property int tabId: 0
    // The message shown under the field, and whether it is an error.
    property string messageText: ""
    property bool messageIsError: false

    parent: Controls.Overlay.overlay
    anchors.centerIn: parent
    width: 420
    padding: 16
    modal: true
    focus: true
    closePolicy: Controls.Popup.CloseOnEscape
    title: "Save layout template"

    onAboutToShow: {
        dialog.tabId = windowProps.selected
        field.text = Julia.defaultLayoutTemplateName()
        localBox.checked = false
        dialog.messageText = ""
        dialog.messageIsError = false
        field.selectAll()
        field.forceActiveFocus()
    }

    // Return and Enter save, whichever control has the focus.
    Shortcut {
        sequences: ["Return", "Enter"]
        enabled: dialog.visible
        onActivated: dialog.confirm()
    }

    // Asks Julia to save the template, and keeps the dialog open with the message when it is refused.
    function confirm() {
        const error = Julia.saveLayoutTemplate(dialog.tabId, field.text, localBox.checked)
        if (error === "")
            dialog.accept()
        else {
            dialog.messageText = error
            dialog.messageIsError = true
        }
    }

    background: Rectangle {
        color: "#1f2335"
        border.color: "#292e42"
        radius: 4
    }

    header: Text {
        text: dialog.title
        color: "#c0caf5"
        font.pixelSize: 14
        font.bold: true
        leftPadding: 16
        rightPadding: 16
        topPadding: 12
        bottomPadding: 4
    }

    component DialogButton: Controls.Button {
        id: button

        implicitWidth: 84
        implicitHeight: 30

        contentItem: Text {
            text: button.text
            color: "#c0caf5"
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            font.pixelSize: 13
        }
        background: Rectangle {
            radius: 3
            color: button.down ? "#1f2335" : "#292e42"
            border.color: "#292e42"
        }
    }

    contentItem: Column {
        spacing: 8

        Text {
            width: dialog.availableWidth
            text: "The name of the layout. It saves the positions and sizes of the panes of this tab, and can be selected from the Rearrange menu."
            color: "#a9b1d6"
            font.pixelSize: 13
            wrapMode: Text.WordWrap
        }

        Controls.TextField {
            id: field
            width: dialog.availableWidth
            height: 30
            color: "#c0caf5"
            selectionColor: "#3d59a1"
            selectedTextColor: "#c0caf5"
            font.pixelSize: 14
            selectByMouse: true
            background: Rectangle {
                color: "#16161e"
                radius: 3
                border.color: field.activeFocus ? "#7aa2f7" : "#292e42"
            }
        }

        Controls.CheckBox {
            id: localBox
            enabled: windowProps.localAvailable
            text: "Store for this project only"
            contentItem: Text {
                leftPadding: localBox.indicator.width + 8
                text: localBox.text
                color: localBox.enabled ? "#c0caf5" : "#565f89"
                verticalAlignment: Text.AlignVCenter
                font.pixelSize: 13
            }
        }

        // Where the local template is kept and which rule chose the project, or why it cannot be stored.
        Text {
            width: dialog.availableWidth
            text: windowProps.localAvailable ? "Local settings file: " + windowProps.localFile +
                " (" + windowProps.localRule + ")" :
                "Store for this project only is not available: " + windowProps.localReason
            color: "#a9b1d6"
            font.pixelSize: 12
            wrapMode: windowProps.localAvailable ? Text.WrapAnywhere : Text.WordWrap
        }

        Text {
            width: dialog.availableWidth
            text: dialog.messageText
            color: dialog.messageIsError ? "#f7768e" : "#c0caf5"
            font.pixelSize: 13
            wrapMode: Text.WordWrap
        }
    }

    footer: Item {
        implicitHeight: 50

        Row {
            anchors.right: parent.right
            anchors.rightMargin: 16
            anchors.verticalCenter: parent.verticalCenter
            spacing: 8

            DialogButton {
                text: "Cancel"
                onClicked: dialog.reject()
            }
            DialogButton {
                text: "Save"
                onClicked: dialog.confirm()
            }
        }
    }
}
