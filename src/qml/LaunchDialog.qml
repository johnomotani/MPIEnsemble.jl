import QtQuick
import QtQuick.Controls as Controls
import jlqml

// Modal dialog that chooses the kind of the next tab: a serial Julia REPL, or an MPI job with a whole number
// of ranks, 1 or more, each rank running an optional command. Main.qml opens it at start-up while the window has
// no tab (`windowProps.askLaunch`), and the + button opens it otherwise. OK, or Return, passes the choice to Julia
// (Julia.launchSerial or Julia.launchMpi, with the command text). Cancel, or Escape, calls Julia.cancelLaunch.
Controls.Dialog {
    id: dialog

    // The error for the command text, or "" when it splits into arguments (Julia.commandError).
    readonly property string commandError: Julia.commandError(commandField.text)
    readonly property bool canConfirm: serialRadio.checked ||
        (mpiRadio.checked && field.acceptableInput && commandError === "")

    // Set once the dialog has been answered, so that a second Return or OK does not answer it again.
    property bool answered: false

    parent: Controls.Overlay.overlay
    anchors.centerIn: parent
    width: Math.round(380 * windowProps.fontScale)
    padding: Math.round(16 * windowProps.fontScale)
    modal: true
    focus: true
    closePolicy: Controls.Popup.CloseOnEscape
    title: "Open a tab"

    // The choice starts at MPI with the last rank count when a count was given, and at Serial Julia REPL
    // otherwise.
    onAboutToShow: {
        dialog.answered = false
        const last = windowProps.lastRanks
        mpiRadio.checked = last > 0
        serialRadio.checked = !mpiRadio.checked
        field.text = last > 0 ? String(last) : ""
        commandField.text = windowProps.lastCommand
    }
    onAccepted: {
        if (serialRadio.checked)
            Julia.launchSerial()
        else
            Julia.launchMpi(parseInt(field.text, 10), commandField.text)
    }
    onRejected: Julia.cancelLaunch()

    function confirm() {
        if (dialog.answered || !dialog.canConfirm)
            return
        dialog.answered = true
        dialog.accept()
    }

    function cancel() {
        if (dialog.answered)
            return
        dialog.answered = true
        dialog.reject()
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

    // A button in the dark palette. `accent` marks the confirming button.
    component DialogButton: Controls.Button {
        id: button
        property bool accent: false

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
            color: !button.enabled ? "#1f2335" : button.accent ? "#3d59a1" : "#292e42"
            border.color: "#292e42"
            opacity: button.down ? 0.8 : 1
        }
    }

    // A radio button in the dark palette. Its indicator is a ring, with a dot when it is checked. The text
    // starts after the indicator, which the left padding leaves room for.
    component ChoiceButton: Controls.RadioButton {
        id: choice

        height: Math.round(30 * windowProps.fontScale)
        leftPadding: Math.round(24 * windowProps.fontScale)
        indicator: Rectangle {
            x: Math.round(0 * windowProps.fontScale)
            y: (choice.height - height) / 2
            implicitWidth: Math.round(16 * windowProps.fontScale)
            implicitHeight: Math.round(16 * windowProps.fontScale)
            radius: Math.round(8 * windowProps.fontScale)
            color: "#16161e"
            border.color: choice.checked ? "#7aa2f7" : "#565f89"

            Rectangle {
                anchors.centerIn: parent
                width: Math.round(8 * windowProps.fontScale)
                height: Math.round(8 * windowProps.fontScale)
                radius: Math.round(4 * windowProps.fontScale)
                color: choice.enabled ? "#7aa2f7" : "#565f89"
                visible: choice.checked
            }
        }
        contentItem: Text {
            text: choice.text
            color: choice.enabled ? "#c0caf5" : "#565f89"
            verticalAlignment: Text.AlignVCenter
            font.pixelSize: Math.round(13 * windowProps.fontScale)
        }
    }

    contentItem: Column {
        width: dialog.availableWidth
        spacing: Math.round(10 * windowProps.fontScale)
        // Return and Enter confirm, whichever control has the focus. `confirm` ignores a repeated answer.
        Shortcut {
            sequences: ["Return", "Enter"]
            enabled: dialog.visible
            onActivated: dialog.confirm()
        }

        Controls.ButtonGroup {
            id: choiceGroup
        }

        ChoiceButton {
            id: serialRadio
            width: parent.width
            text: "Serial Julia REPL"
            Controls.ButtonGroup.group: choiceGroup
        }

        Row {
            spacing: Math.round(8 * windowProps.fontScale)
            ChoiceButton {
                id: mpiRadio
                text: "MPI with"
                Controls.ButtonGroup.group: choiceGroup
            }

            Controls.TextField {
                id: field
                width: Math.round(72 * windowProps.fontScale)
                height: Math.round(30 * windowProps.fontScale)
                enabled: mpiRadio.checked
                placeholderText: "4"
                placeholderTextColor: "#565f89"
                color: "#c0caf5"
                selectionColor: "#3d59a1"
                selectedTextColor: "#c0caf5"
                font.pixelSize: Math.round(14 * windowProps.fontScale)
                selectByMouse: true
                validator: IntValidator {
                    bottom: 1
                    top: 2147483647
                }
                background: Rectangle {
                    color: field.enabled ? "#16161e" : "#1f2335"
                    radius: Math.round(3 * windowProps.fontScale)
                    border.color: field.activeFocus ? "#7aa2f7" : "#292e42"
                }
            }

            Text {
                height: Math.round(30 * windowProps.fontScale)
                text: "ranks"
                color: "#c0caf5"
                verticalAlignment: Text.AlignVCenter
                font.pixelSize: Math.round(13 * windowProps.fontScale)
            }
        }

        // Explains the rank count.
        Text {
            width: parent.width
            text: "Whole number of MPI ranks, 1 or more"
            color: "#a9b1d6"
            font.pixelSize: Math.round(13 * windowProps.fontScale)
            wrapMode: Text.WordWrap
        }

        // The command that each rank runs, split into arguments by Julia (see RankSpec.split_command). Empty
        // means the default command, julia -q, from the directory of the running Julia.
        Text {
            text: "Command (optional)"
            color: "#c0caf5"
            font.pixelSize: Math.round(13 * windowProps.fontScale)
        }

        Controls.TextField {
            id: commandField
            width: parent.width
            height: Math.round(30 * windowProps.fontScale)
            enabled: mpiRadio.checked
            placeholderText: "empty: julia -q"
            placeholderTextColor: "#565f89"
            color: "#c0caf5"
            selectionColor: "#3d59a1"
            selectedTextColor: "#c0caf5"
            font.pixelSize: Math.round(14 * windowProps.fontScale)
            selectByMouse: true
            background: Rectangle {
                color: commandField.enabled ? "#16161e" : "#1f2335"
                radius: Math.round(3 * windowProps.fontScale)
                border.color: commandField.activeFocus ? "#7aa2f7" : "#292e42"
            }
        }

        // Says how the command text is split, and shows why it cannot be split.
        Text {
            width: parent.width
            text: dialog.commandError !== "" && mpiRadio.checked ? dialog.commandError :
                "Program and arguments, separated by spaces; quote an argument that contains spaces"
            color: dialog.commandError !== "" && mpiRadio.checked ? "#f7768e" : "#a9b1d6"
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
                onClicked: dialog.cancel()
            }
            DialogButton {
                text: "OK"
                accent: true
                enabled: dialog.canConfirm
                onClicked: dialog.confirm()
            }
        }
    }
}
