import QtQuick
import QtQuick.Controls as Controls
import jlqml

// Modal dialog that shows and edits the window's appearance, from the Settings menu in Main.qml. It has a checkbox,
// 'Maximise window by default', the 'Default window size' setting: a width and a height in characters, which are
// greyed out while the checkbox is ticked, and 'Mode of new MPI tabs': separate panes, or a group or layout template.
// Each setting has a 'Store for this project only' box and a note of where its
// current value comes from. Opening the dialog calls Julia.openAppearance, which reads the settings files again, and OK
// calls Julia.applyAppearance with the checkboxes and the size fields. Julia returns an error text, which the dialog
// shows while it stays open, or "" when the settings were stored and the dialog closes. Cancel, or Escape, changes
// nothing. The settings take effect the next time a window is opened.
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
    title: "Appearance"

    onAboutToShow: {
        dialog.errorText = Julia.openAppearance()
        maximiseBox.checked = windowProps.maximiseWindow
        maximiseLocalBox.checked = windowProps.maximiseLocal
        widthField.text = String(windowProps.windowWidth)
        heightField.text = String(windowProps.windowHeight)
        sizeLocalBox.checked = windowProps.sizeLocal
        defaultTabBox.currentIndex = defaultTabBox.indexOfValue(windowProps.defaultTab)
        defaultTabLocalBox.checked = windowProps.defaultTabLocal
        maximiseBox.forceActiveFocus()
    }

    // Return and Enter are OK, whichever control has the focus.
    Shortcut {
        sequences: ["Return", "Enter"]
        enabled: dialog.visible
        onActivated: dialog.confirm()
    }

    function confirm() {
        const error = Julia.applyAppearance(maximiseBox.checked, maximiseLocalBox.checked, widthField.text,
            heightField.text, sizeLocalBox.checked, defaultTabBox.currentValue, defaultTabLocalBox.checked)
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

    // A check box in the dark palette. Its text is dimmed while the box is disabled.
    component DarkCheckBox: Controls.CheckBox {
        id: check

        indicator: Rectangle {
            x: check.leftPadding
            y: (check.height - height) / 2
            implicitWidth: 16
            implicitHeight: 16
            radius: 3
            color: "#16161e"
            border.color: check.checked ? "#7aa2f7" : "#565f89"

            Text {
                anchors.centerIn: parent
                text: "✓"
                color: "#7aa2f7"
                font.pixelSize: 12
                visible: check.checked
            }
        }
        contentItem: Text {
            leftPadding: check.indicator.width + 8
            text: check.text
            color: check.enabled ? "#c0caf5" : "#565f89"
            verticalAlignment: Text.AlignVCenter
            font.pixelSize: 13
        }
    }

    // A note under a setting: where its current value comes from, from the source that Julia gives.
    component SourceNote: Text {
        required property string source
        text: "Current value: " + source
        color: "#a9b1d6"
        font.pixelSize: 12
    }

    contentItem: Column {
        width: dialog.availableWidth
        spacing: 14

        // The first setting: whether the window starts maximised.
        Column {
            width: parent.width
            spacing: 6

            DarkCheckBox {
                id: maximiseBox
                text: "Maximise window by default"
            }

            DarkCheckBox {
                id: maximiseLocalBox
                leftPadding: 24
                enabled: windowProps.localAvailable
                text: "Store for this project only"
            }

            SourceNote {
                source: windowProps.maximiseSource
            }
        }

        // The second setting: the size of the window when it is not maximised. It is greyed out while the window is
        // maximised by default. Its two fields are whole numbers of characters.
        Column {
            id: sizeGroup
            width: parent.width
            spacing: 6
            enabled: !maximiseBox.checked
            opacity: enabled ? 1 : 0.5

            Text {
                text: "Default window size"
                color: "#c0caf5"
                font.pixelSize: 13
            }

            Row {
                spacing: 8

                Text {
                    width: 52
                    height: 30
                    text: "Width"
                    color: "#c0caf5"
                    verticalAlignment: Text.AlignVCenter
                    font.pixelSize: 13
                }

                Controls.TextField {
                    id: widthField
                    width: 72
                    height: 30
                    color: "#c0caf5"
                    font.pixelSize: 14
                    validator: IntValidator { bottom: 1 }
                    background: Rectangle {
                        color: "#16161e"
                        radius: 3
                        border.width: widthField.activeFocus ? 2 : 1
                        border.color: widthField.activeFocus ? "#7aa2f7" : "#292e42"
                    }
                }

                Text {
                    height: 30
                    text: "characters"
                    color: "#a9b1d6"
                    verticalAlignment: Text.AlignVCenter
                    font.pixelSize: 13
                }
            }

            Row {
                spacing: 8

                Text {
                    width: 52
                    height: 30
                    text: "Height"
                    color: "#c0caf5"
                    verticalAlignment: Text.AlignVCenter
                    font.pixelSize: 13
                }

                Controls.TextField {
                    id: heightField
                    width: 72
                    height: 30
                    color: "#c0caf5"
                    font.pixelSize: 14
                    validator: IntValidator { bottom: 1 }
                    background: Rectangle {
                        color: "#16161e"
                        radius: 3
                        border.width: heightField.activeFocus ? 2 : 1
                        border.color: heightField.activeFocus ? "#7aa2f7" : "#292e42"
                    }
                }

                Text {
                    height: 30
                    text: "characters"
                    color: "#a9b1d6"
                    verticalAlignment: Text.AlignVCenter
                    font.pixelSize: 13
                }
            }

            DarkCheckBox {
                id: sizeLocalBox
                leftPadding: 24
                enabled: windowProps.localAvailable
                text: "Store for this project only"
            }

            SourceNote {
                source: windowProps.sizeSource
            }
        }

        // The third setting: the mode that a new MPI tab starts in, which is separate panes or a group or layout template.
        Column {
            width: parent.width
            spacing: 6

            Text {
                text: "Mode of new MPI tabs"
                color: "#c0caf5"
                font.pixelSize: 13
            }

            Controls.ComboBox {
                id: defaultTabBox
                width: parent.width
                height: 30
                model: defaultTabList
                textRole: "label"
                valueRole: "value"
                font.pixelSize: 13

                contentItem: Text {
                    leftPadding: 8
                    text: defaultTabBox.displayText
                    color: "#c0caf5"
                    font.pixelSize: 13
                    verticalAlignment: Text.AlignVCenter
                }
                background: Rectangle {
                    color: "#16161e"
                    radius: 3
                    border.width: 1
                    border.color: "#292e42"
                }
                delegate: Controls.ItemDelegate {
                    required property var model
                    required property int index
                    width: defaultTabBox.width
                    highlighted: defaultTabBox.highlightedIndex === index
                    contentItem: Text {
                        text: model.label
                        color: "#c0caf5"
                        font.pixelSize: 13
                        verticalAlignment: Text.AlignVCenter
                    }
                    background: Rectangle {
                        color: parent.highlighted ? "#3d59a1" : "#1f2335"
                    }
                }
            }

            DarkCheckBox {
                id: defaultTabLocalBox
                leftPadding: 24
                enabled: windowProps.localAvailable
                text: "Store for this project only"
            }

            SourceNote {
                source: windowProps.defaultTabSource
            }
        }

        Text {
            width: parent.width
            text: "Takes effect the next time MPIEnsemble opens a window."
            color: "#a9b1d6"
            font.pixelSize: 12
            wrapMode: Text.WordWrap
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
