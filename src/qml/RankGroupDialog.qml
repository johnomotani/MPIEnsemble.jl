import QtQuick
import QtQuick.Controls as Controls
import jlqml

// Modal dialog that adds a rank group to the selected MPI tab, from the Mode menu in Main.qml. The field takes a rank
// specification: ranks separated by commas, such as 0,2, ranges such as 3-5, and >k for every rank above k. As the text
// changes, Julia (Julia.rankSpecPreview) gives the ranks that it matches, or the error for the user, which is shown
// below the field. OK asks Julia to add the group (Julia.addRankGroup), which returns an error text, shown while the
// dialog stays open, or "" when the group was added and the dialog closes. Cancel, or Escape, adds nothing.
Controls.Dialog {
    id: dialog

    // The id of the MPI tab that the dialog was opened for.
    property int tabId: 0
    // The text shown under the field, and whether it is an error.
    property string previewText: ""
    property bool previewIsError: false

    parent: Controls.Overlay.overlay
    anchors.centerIn: parent
    width: Math.round(420 * windowProps.fontScale)
    padding: Math.round(16 * windowProps.fontScale)
    modal: true
    focus: true
    closePolicy: Controls.Popup.CloseOnEscape
    title: "Add group pane"

    onAboutToShow: {
        dialog.tabId = windowProps.selected
        field.text = ""
        dialog.refresh()
        field.forceActiveFocus()
    }

    // Asks Julia which ranks the field's text matches, and shows the answer.
    function confirm() {
        const error = Julia.addRankGroup(dialog.tabId, field.text)
        if (error === "")
            dialog.accept()
        else {
            dialog.previewText = error
            dialog.previewIsError = true
        }
    }

    // Return and Enter are OK, when OK is enabled, whichever control has the focus.
    Shortcut {
        sequences: ["Return", "Enter"]
        enabled: dialog.visible && field.text !== "" && !dialog.previewIsError
        onActivated: dialog.confirm()
    }

    function refresh() {
        const reply = Julia.rankSpecPreview(dialog.tabId, field.text)
        const separator = reply.indexOf(":")
        const tag = reply.substring(0, separator)
        dialog.previewText = reply.substring(separator + 1)
        dialog.previewIsError = tag === "error"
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
            color: "#c0caf5"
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
            text: "The ranks of the group, from 0 to " + (windowProps.primaryCount - 1) +
                ". For example 0,2, 3-5 or >0."
            color: "#a9b1d6"
            font.pixelSize: Math.round(13 * windowProps.fontScale)
            wrapMode: Text.WordWrap
        }

        Controls.TextField {
            id: field
            width: dialog.availableWidth
            height: Math.round(30 * windowProps.fontScale)
            color: "#c0caf5"
            selectionColor: "#3d59a1"
            selectedTextColor: "#c0caf5"
            font.pixelSize: Math.round(14 * windowProps.fontScale)
            selectByMouse: true
            onTextChanged: dialog.refresh()
            background: Rectangle {
                color: "#16161e"
                radius: Math.round(3 * windowProps.fontScale)
                border.color: field.activeFocus ? "#7aa2f7" : "#292e42"
            }
        }

        Text {
            width: dialog.availableWidth
            text: dialog.previewText
            color: dialog.previewIsError ? "#f7768e" : "#c0caf5"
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
                enabled: field.text !== "" && !dialog.previewIsError
                onClicked: dialog.confirm()
            }
        }
    }
}
