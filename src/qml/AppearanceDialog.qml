import QtQuick
import QtQuick.Controls as Controls
import jlqml

// Modal dialog that shows and edits the window's appearance, from the Settings menu in Main.qml. It has a checkbox,
// 'Maximise window by default', the 'Default window size' setting: a width and a height in characters, which are
// greyed out while the checkbox is ticked, 'Mode of new MPI tabs': separate panes, or a group or layout template, and
// the font size: the font size of this window, which takes effect at OK, and the default font size of new windows.
// Each of these has a Reset button, which sets its fields to the built-in defaults.
// Each stored setting has a 'Store for this project only' box and a note of where its current value comes from.
// Opening the dialog calls Julia.openAppearance, which reads the settings files again, and OK calls
// Julia.applyAppearance with the checkboxes and the fields. Julia returns an error text, which the dialog shows while it
// stays open, or "" when the settings were stored and the dialog closes. Cancel, or Escape, changes nothing. The stored
// settings take effect the next time a window is opened.
Controls.Dialog {
    id: dialog

    // The error from the last call to Julia, shown in red. It is "" when there is none.
    property string errorText: ""

    parent: Controls.Overlay.overlay
    anchors.centerIn: parent
    width: Math.round(460 * windowProps.fontScale)
    padding: Math.round(16 * windowProps.fontScale)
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
        windowFontSizeField.text = String(windowProps.fontSize)
        defaultFontSizeField.text = String(windowProps.defaultFontSize)
        defaultFontSizeLocalBox.checked = windowProps.defaultFontSizeLocal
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
            heightField.text, sizeLocalBox.checked, defaultTabBox.currentValue, defaultTabLocalBox.checked,
            defaultFontSizeField.text, defaultFontSizeLocalBox.checked, windowFontSizeField.text)
        if (error === "")
            dialog.accept()
        else
            dialog.errorText = error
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

    // A check box in the dark palette. Its text is dimmed while the box is disabled.
    component DarkCheckBox: Controls.CheckBox {
        id: check

        indicator: Rectangle {
            x: check.leftPadding
            y: (check.height - height) / 2
            implicitWidth: Math.round(16 * windowProps.fontScale)
            implicitHeight: Math.round(16 * windowProps.fontScale)
            radius: Math.round(3 * windowProps.fontScale)
            color: "#16161e"
            border.color: check.checked ? "#7aa2f7" : "#565f89"

            Text {
                anchors.centerIn: parent
                text: "✓"
                color: "#7aa2f7"
                font.pixelSize: Math.round(12 * windowProps.fontScale)
                visible: check.checked
            }
        }
        contentItem: Text {
            leftPadding: check.indicator.width + Math.round(8 * windowProps.fontScale)
            text: check.text
            color: check.enabled ? "#c0caf5" : "#565f89"
            verticalAlignment: Text.AlignVCenter
            font.pixelSize: Math.round(13 * windowProps.fontScale)
        }
    }

    // The title of a setting, with a Reset button at its right. Reset sets the fields of the setting to their built-in
    // defaults; the values are stored only when OK is clicked.
    component SettingHeading: Item {
        required property string title
        signal reset()

        width: parent ? parent.width : 0
        height: Math.round(30 * windowProps.fontScale)
        Text {
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            text: title
            color: "#c0caf5"
            font.pixelSize: Math.round(13 * windowProps.fontScale)
        }

        DialogButton {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: "Reset"
            implicitWidth: Math.round(72 * windowProps.fontScale)
            implicitHeight: Math.round(26 * windowProps.fontScale)
            onClicked: reset()
        }
    }

    // A note under a setting: where its current value comes from, from the source that Julia gives.
    component SourceNote: Text {
        required property string source
        text: "Current value: " + source
        color: "#a9b1d6"
        font.pixelSize: Math.round(12 * windowProps.fontScale)
    }

    contentItem: Column {
        width: dialog.availableWidth
        spacing: Math.round(14 * windowProps.fontScale)
        // The first setting: whether the window starts maximised.
        Column {
            width: parent.width
            spacing: Math.round(6 * windowProps.fontScale)
            DarkCheckBox {
                id: maximiseBox
                text: "Maximise window by default"
            }

            DarkCheckBox {
                id: maximiseLocalBox
                leftPadding: Math.round(24 * windowProps.fontScale)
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
            spacing: Math.round(6 * windowProps.fontScale)
            enabled: !maximiseBox.checked
            opacity: enabled ? 1 : 0.5

            SettingHeading {
                title: "Default window size"
                onReset: {
                    widthField.text = String(windowProps.builtinWidth)
                    heightField.text = String(windowProps.builtinHeight)
                }
            }

            Row {
                spacing: Math.round(8 * windowProps.fontScale)
                Text {
                    width: Math.round(52 * windowProps.fontScale)
                    height: Math.round(30 * windowProps.fontScale)
                    text: "Width"
                    color: "#c0caf5"
                    verticalAlignment: Text.AlignVCenter
                    font.pixelSize: Math.round(13 * windowProps.fontScale)
                }

                Controls.TextField {
                    id: widthField
                    width: Math.round(72 * windowProps.fontScale)
                    height: Math.round(30 * windowProps.fontScale)
                    color: "#c0caf5"
                    font.pixelSize: Math.round(14 * windowProps.fontScale)
                    validator: IntValidator { bottom: 1 }
                    background: Rectangle {
                        color: "#16161e"
                        radius: Math.round(3 * windowProps.fontScale)
                        border.width: widthField.activeFocus ? 2 : 1
                        border.color: widthField.activeFocus ? "#7aa2f7" : "#292e42"
                    }
                }

                Text {
                    height: Math.round(30 * windowProps.fontScale)
                    text: "characters"
                    color: "#a9b1d6"
                    verticalAlignment: Text.AlignVCenter
                    font.pixelSize: Math.round(13 * windowProps.fontScale)
                }
            }

            Row {
                spacing: Math.round(8 * windowProps.fontScale)
                Text {
                    width: Math.round(52 * windowProps.fontScale)
                    height: Math.round(30 * windowProps.fontScale)
                    text: "Height"
                    color: "#c0caf5"
                    verticalAlignment: Text.AlignVCenter
                    font.pixelSize: Math.round(13 * windowProps.fontScale)
                }

                Controls.TextField {
                    id: heightField
                    width: Math.round(72 * windowProps.fontScale)
                    height: Math.round(30 * windowProps.fontScale)
                    color: "#c0caf5"
                    font.pixelSize: Math.round(14 * windowProps.fontScale)
                    validator: IntValidator { bottom: 1 }
                    background: Rectangle {
                        color: "#16161e"
                        radius: Math.round(3 * windowProps.fontScale)
                        border.width: heightField.activeFocus ? 2 : 1
                        border.color: heightField.activeFocus ? "#7aa2f7" : "#292e42"
                    }
                }

                Text {
                    height: Math.round(30 * windowProps.fontScale)
                    text: "characters"
                    color: "#a9b1d6"
                    verticalAlignment: Text.AlignVCenter
                    font.pixelSize: Math.round(13 * windowProps.fontScale)
                }
            }

            DarkCheckBox {
                id: sizeLocalBox
                leftPadding: Math.round(24 * windowProps.fontScale)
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
            spacing: Math.round(6 * windowProps.fontScale)
            Text {
                text: "Mode of new MPI tabs"
                color: "#c0caf5"
                font.pixelSize: Math.round(13 * windowProps.fontScale)
            }

            Controls.ComboBox {
                id: defaultTabBox
                width: parent.width
                height: Math.round(30 * windowProps.fontScale)
                model: defaultTabList
                textRole: "label"
                valueRole: "value"
                font.pixelSize: Math.round(13 * windowProps.fontScale)

                contentItem: Text {
                    leftPadding: Math.round(8 * windowProps.fontScale)
                    text: defaultTabBox.displayText
                    color: "#c0caf5"
                    font.pixelSize: Math.round(13 * windowProps.fontScale)
                    verticalAlignment: Text.AlignVCenter
                }
                background: Rectangle {
                    color: "#16161e"
                    radius: Math.round(3 * windowProps.fontScale)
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
                        font.pixelSize: Math.round(13 * windowProps.fontScale)
                        verticalAlignment: Text.AlignVCenter
                    }
                    background: Rectangle {
                        color: parent.highlighted ? "#3d59a1" : "#1f2335"
                    }
                }
            }

            DarkCheckBox {
                id: defaultTabLocalBox
                leftPadding: Math.round(24 * windowProps.fontScale)
                enabled: windowProps.localAvailable
                text: "Store for this project only"
            }

            SourceNote {
                source: windowProps.defaultTabSource
            }
        }

        // The fourth setting: the base font size, in pixels. The font size of this window is applied at OK and is not
        // stored; the default is stored and used by the windows that are opened later.
        Column {
            width: parent.width
            spacing: Math.round(6 * windowProps.fontScale)
            SettingHeading {
                title: "Font size of this window"
                onReset: windowFontSizeField.text = String(windowProps.builtinFontSize)
            }

            Row {
                spacing: Math.round(8 * windowProps.fontScale)
                Controls.TextField {
                    id: windowFontSizeField
                    width: Math.round(72 * windowProps.fontScale)
                    height: Math.round(30 * windowProps.fontScale)
                    color: "#c0caf5"
                    font.pixelSize: Math.round(14 * windowProps.fontScale)
                    validator: IntValidator { bottom: 1 }
                    background: Rectangle {
                        color: "#16161e"
                        radius: Math.round(3 * windowProps.fontScale)
                        border.width: windowFontSizeField.activeFocus ? 2 : 1
                        border.color: windowFontSizeField.activeFocus ? "#7aa2f7" : "#292e42"
                    }
                }

                Text {
                    height: Math.round(30 * windowProps.fontScale)
                    text: "pixels"
                    color: "#a9b1d6"
                    verticalAlignment: Text.AlignVCenter
                    font.pixelSize: Math.round(13 * windowProps.fontScale)
                }
            }

            SettingHeading {
                title: "Default font size of new windows"
                onReset: defaultFontSizeField.text = String(windowProps.builtinFontSize)
            }

            Row {
                spacing: Math.round(8 * windowProps.fontScale)
                Controls.TextField {
                    id: defaultFontSizeField
                    width: Math.round(72 * windowProps.fontScale)
                    height: Math.round(30 * windowProps.fontScale)
                    color: "#c0caf5"
                    font.pixelSize: Math.round(14 * windowProps.fontScale)
                    validator: IntValidator { bottom: 1 }
                    background: Rectangle {
                        color: "#16161e"
                        radius: Math.round(3 * windowProps.fontScale)
                        border.width: defaultFontSizeField.activeFocus ? 2 : 1
                        border.color: defaultFontSizeField.activeFocus ? "#7aa2f7" : "#292e42"
                    }
                }

                Text {
                    height: Math.round(30 * windowProps.fontScale)
                    text: "pixels"
                    color: "#a9b1d6"
                    verticalAlignment: Text.AlignVCenter
                    font.pixelSize: Math.round(13 * windowProps.fontScale)
                }
            }

            DarkCheckBox {
                id: defaultFontSizeLocalBox
                leftPadding: Math.round(24 * windowProps.fontScale)
                enabled: windowProps.localAvailable
                text: "Store for this project only"
            }

            SourceNote {
                source: windowProps.defaultFontSizeSource
            }
        }

        Text {
            width: parent.width
            text: "The stored settings take effect the next time MPIEnsemble opens a window."
            color: "#a9b1d6"
            font.pixelSize: Math.round(12 * windowProps.fontScale)
            wrapMode: Text.WordWrap
        }

        // Where the local values are kept and which rule chose the project, or why they cannot be stored.
        Text {
            width: parent.width
            text: windowProps.localAvailable ? "Local settings file: " + windowProps.localFile +
                " (" + windowProps.localRule + ")" :
                "Store for this project only is not available: " + windowProps.localReason
            color: "#a9b1d6"
            font.pixelSize: Math.round(12 * windowProps.fontScale)
            // A file name has no spaces, so it is broken anywhere; a reason is broken between words.
            wrapMode: windowProps.localAvailable ? Text.WrapAnywhere : Text.WordWrap
        }

        Text {
            width: parent.width
            visible: dialog.errorText !== ""
            text: dialog.errorText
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
                accent: true
                onClicked: dialog.confirm()
            }
        }
    }
}
