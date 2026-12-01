import QtQuick
import QtQuick.Controls as Controls
import jlqml

// Modal dialog that shows and edits the keyboard shortcuts of the window's actions: Select, Zoom and Reset. Each
// shortcut has a field, a 'Store for this project only' box and a note of where its current value comes from. The
// dialog is opened from the Settings menu in Main.qml. Opening it calls Julia.openShortcuts, which reads the settings
// files again, and OK calls Julia.applyShortcuts with each field's text and box. Julia returns an error text, which
// the dialog shows while it stays open, or "" when the shortcuts were stored and the dialog closes. Cancel, or
// Escape, changes nothing.
//
// Reset removes this project's value of the action from the dialog, and the box is then unticked. The field shows the
// value without the local layer, that is the global value or the built-in default. Nothing is written until OK.
Controls.Dialog {
    id: dialog

    // The error from the last call to Julia, shown in red. It is "" when there is none.
    property string errorText: ""

    parent: Controls.Overlay.overlay
    anchors.centerIn: parent
    width: 460
    padding: 16
    modal: true
    focus: true
    closePolicy: Controls.Popup.CloseOnEscape
    title: "Shortcuts"

    // Reads the settings files, and sets each row from the properties that Julia gives.
    onAboutToShow: {
        dialog.errorText = Julia.openShortcuts()
        selectRow.load(windowProps.shortcutSelect, windowProps.shortcutSelectLocal)
        zoomRow.load(windowProps.shortcutZoom, windowProps.shortcutZoomLocal)
        resetRow.load(windowProps.shortcutReset, windowProps.shortcutResetLocal)
    }

    function confirm() {
        const error = Julia.applyShortcuts(selectRow.text, selectRow.local, zoomRow.text, zoomRow.local,
            resetRow.text, resetRow.local)
        if (error === "")
            dialog.accept()
        else
            dialog.errorText = error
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

    // A button in the dark palette. `accent` marks the confirming button.
    component DialogButton: Controls.Button {
        id: button
        property bool accent: false

        implicitWidth: 84
        implicitHeight: 30

        contentItem: Text {
            text: button.text
            color: button.enabled ? "#c0caf5" : "#565f89"
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            font.pixelSize: 13
        }
        background: Rectangle {
            radius: 3
            color: !button.enabled ? "#1f2335" : button.accent ? "#3d59a1" : "#292e42"
            border.color: "#292e42"
            opacity: button.down ? 0.8 : 1
        }
    }

    // One action: its label, its field, a Reset button, the box that stores the shortcut for this project only, and a
    // note of where the current value comes from. `inheritedValue` is the value without the local layer, which Reset
    // restores. `source` is the note that Julia gives, such as "built-in default".
    component ShortcutRow: Column {
        id: row
        required property string label
        required property string source
        required property string inheritedValue

        spacing: 6

        // True while the field captures a key press (see `startCapture`). The field then shows a prompt, and each key
        // press is sent to Julia, which gives the shortcut for it (Julia.captureShortcut).
        property bool capturing: false

        // The field's text before the capture began, which is restored when the capture ends without a shortcut.
        property string savedText: ""

        // Sets the field and the box from the values that Julia gives for the action.
        function load(value, isLocal) {
            row.endCapture()
            field.text = value
            localBox.checked = isLocal
        }

        // Starts a capture: the next shortcut pressed fills the field.
        function startCapture() {
            row.savedText = field.text
            row.capturing = true
            field.text = "Press a shortcut..."
            field.forceActiveFocus()
        }

        // Ends a capture without changing the field, and restores the text from before it began.
        function cancelCapture() {
            if (!row.capturing)
                return
            row.endCapture()
            field.text = row.savedText
        }

        // Ends the capture mode only; the field's text is left as it is.
        function endCapture() {
            row.capturing = false
        }

        // Handles a key press in the field. Outside a capture the field edits as usual. During a capture, Backspace and
        // Delete end the capture and edit the text, since they are typed, not captured. Any other key press goes to
        // Julia, which returns what to do with it (see `capture_key_result` in Gui.jl).
        function handleKey(event) {
            if (!row.capturing) {
                event.accepted = false
                return
            }
            if (event.key === Qt.Key_Backspace || event.key === Qt.Key_Delete) {
                row.cancelCapture()
                event.accepted = false
                return
            }
            event.accepted = true
            const result = Julia.captureShortcut(event.key, event.modifiers)
            const separator = result.indexOf(":")
            const tag = separator < 0 ? result : result.substring(0, separator)
            const value = separator < 0 ? "" : result.substring(separator + 1)
            if (tag === "shortcut") {
                row.endCapture()
                field.text = value
                dialog.errorText = ""
            } else if (tag === "cancel") {
                row.cancelCapture()
                dialog.errorText = ""
            } else if (tag === "error") {
                dialog.errorText = row.label + ": " + value
            }
            // "ignore" is a press of a modifier key alone: the capture goes on.
        }

        property alias text: field.text
        property alias local: localBox.checked

        Row {
            spacing: 8

            Text {
                width: 64
                height: 30
                text: row.label
                color: "#c0caf5"
                verticalAlignment: Text.AlignVCenter
                font.pixelSize: 13
            }

            Controls.TextField {
                id: field
                width: 150
                height: 30
                readOnly: row.capturing
                color: row.capturing ? "#e0af68" : "#c0caf5"
                selectionColor: "#3d59a1"
                selectedTextColor: "#c0caf5"
                font.pixelSize: 14
                selectByMouse: true
                Keys.onPressed: function (event) {
                    row.handleKey(event)
                }
                // Leaving the field, for example by Tab or by closing the dialog, ends the capture.
                onActiveFocusChanged: {
                    if (!activeFocus)
                        row.cancelCapture()
                }
                background: Rectangle {
                    color: "#16161e"
                    radius: 3
                    border.color: row.capturing ? "#e0af68" : field.activeFocus ? "#7aa2f7" : "#292e42"
                }
            }

            DialogButton {
                text: "Reset"
                onClicked: {
                    row.cancelCapture()
                    field.text = row.inheritedValue
                    localBox.checked = false
                }
            }

            DialogButton {
                text: row.capturing ? "Cancel" : "Press keys"
                onClicked: row.capturing ? row.cancelCapture() : row.startCapture()
            }
        }

        Controls.CheckBox {
            id: localBox
            enabled: windowProps.localAvailable
            text: "Store for this project only"

            indicator: Rectangle {
                x: localBox.leftPadding
                y: (localBox.height - height) / 2
                implicitWidth: 16
                implicitHeight: 16
                radius: 3
                color: "#16161e"
                border.color: localBox.checked ? "#7aa2f7" : "#565f89"

                Text {
                    anchors.centerIn: parent
                    text: "✓"
                    color: "#7aa2f7"
                    font.pixelSize: 12
                    visible: localBox.checked
                }
            }
            contentItem: Text {
                leftPadding: localBox.indicator.width + 8
                text: localBox.text
                color: localBox.enabled ? "#c0caf5" : "#565f89"
                verticalAlignment: Text.AlignVCenter
                font.pixelSize: 13
            }
        }

        Text {
            text: "Current value: " + row.source
            color: "#a9b1d6"
            font.pixelSize: 12
        }
    }

    contentItem: Column {
        width: dialog.availableWidth
        spacing: 14

        // The forms that a shortcut can be written in (see parse_shortcut in Settings.jl).
        Text {
            width: parent.width
            text: "Examples: F2, Ctrl+A, Ctrl-Meta-B. Type a shortcut, or press Press keys and then the shortcut;" +
                " Backspace and Delete are typed, not captured."
            wrapMode: Text.WordWrap
            color: "#a9b1d6"
            font.pixelSize: 12
        }

        ShortcutRow {
            id: selectRow
            width: parent.width
            label: "Select"
            source: windowProps.shortcutSelectSource
            inheritedValue: windowProps.shortcutSelectInherited
        }

        ShortcutRow {
            id: zoomRow
            width: parent.width
            label: "Zoom"
            source: windowProps.shortcutZoomSource
            inheritedValue: windowProps.shortcutZoomInherited
        }

        ShortcutRow {
            id: resetRow
            width: parent.width
            label: "Reset"
            source: windowProps.shortcutResetSource
            inheritedValue: windowProps.shortcutResetInherited
        }

        // Where the local values are kept and which rule chose the project, or why they cannot be stored.
        Text {
            width: parent.width
            text: windowProps.localAvailable ? "Local settings file: " + windowProps.localFile +
                " (" + windowProps.localRule + ")" :
                "Store for this project only is not available: " + windowProps.localReason
            color: "#a9b1d6"
            font.pixelSize: 12
            // A file name has no spaces, so it is broken anywhere; a reason is broken between words.
            wrapMode: windowProps.localAvailable ? Text.WrapAnywhere : Text.WordWrap
        }

        Text {
            width: parent.width
            visible: dialog.errorText !== ""
            text: dialog.errorText
            color: "#f7768e"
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
                text: "OK"
                accent: true
                onClicked: dialog.confirm()
            }
        }
    }
}
