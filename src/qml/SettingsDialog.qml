import QtQuick
import QtQuick.Controls as Controls
import jlqml

// Modal dialog that shows and edits the keyboard shortcuts of the window's actions: Select, Zoom, Reset view and
// Reset layout. Each shortcut has a field, a 'Store for this project only' box and a note of where its current value
// comes from. The dialog is opened from the Settings menu in Main.qml. Opening it calls Julia.openShortcuts, which reads the settings
// files again, and OK calls Julia.applyShortcuts with each field's text and box. Julia returns an error text, which
// the dialog shows while it stays open, or "" when the shortcuts were stored and the dialog closes. Cancel, or
// Escape, changes nothing.
//
// Reset removes this project's value of the action from the dialog, and the box is then unticked. The field shows the
// value without the local layer, that is the global value or the built-in default. Nothing is written until OK.
//
// The dialog has a fixed size. Its rows scroll inside it when they do not fit.
Controls.Dialog {
    id: dialog

    // The error from the last call to Julia, shown in red. It is "" when there is none.
    property string errorText: ""

    parent: Controls.Overlay.overlay
    anchors.centerIn: parent
    width: Math.round(700 * windowProps.fontScale)
    height: Math.round(560 * windowProps.fontScale)
    padding: Math.round(16 * windowProps.fontScale)
    modal: true
    focus: true
    closePolicy: Controls.Popup.CloseOnEscape
    title: "Shortcuts"

    // Every row of the dialog, in the order they are listed.
    readonly property var shortcutRows: [selectRow, zoomRow, resetRow, resetLayoutRow, sepRow, combinedRow, addGroupRow, saveGroupRow, shortcutsRow, appearanceRow, rearrangeRow, saveLayoutRow, primaryRankRow]

    // Reads the settings files, and sets each row from the properties that Julia gives.
    onAboutToShow: {
        dialog.errorText = Julia.openShortcuts()
        selectRow.load(windowProps.shortcutSelect, windowProps.shortcutSelectLocal)
        zoomRow.load(windowProps.shortcutZoom, windowProps.shortcutZoomLocal)
        resetRow.load(windowProps.shortcutResetView, windowProps.shortcutResetViewLocal)
        resetLayoutRow.load(windowProps.shortcutResetLayout, windowProps.shortcutResetLayoutLocal)
        sepRow.load(windowProps.shortcutSeparatePanesMode, windowProps.shortcutSeparatePanesModeLocal)
        combinedRow.load(windowProps.shortcutCombinedOutputMode, windowProps.shortcutCombinedOutputModeLocal)
        addGroupRow.load(windowProps.shortcutAddGroupPane, windowProps.shortcutAddGroupPaneLocal)
        saveGroupRow.load(windowProps.shortcutSaveGroupTemplate, windowProps.shortcutSaveGroupTemplateLocal)
        shortcutsRow.load(windowProps.shortcutShortcutsDialog, windowProps.shortcutShortcutsDialogLocal)
        appearanceRow.load(windowProps.shortcutAppearanceDialog, windowProps.shortcutAppearanceDialogLocal)
        rearrangeRow.load(windowProps.shortcutRearrangePanes, windowProps.shortcutRearrangePanesLocal)
        saveLayoutRow.load(windowProps.shortcutSaveLayoutTemplate, windowProps.shortcutSaveLayoutTemplateLocal)
        primaryRankRow.load(windowProps.shortcutPrimaryRank, windowProps.shortcutPrimaryRankLocal)
        selectRow.focusField()
    }

    // Return and Enter are OK. Within a shortcut field they are not captured (see ShortcutRow.handleKey).
    Shortcut {
        sequences: ["Return", "Enter"]
        enabled: dialog.visible
        onActivated: dialog.confirm()
    }

    function confirm() {
        // One line for each action: its name, its text and whether it is stored for this project.
        const rows = dialog.shortcutRows.map(r => r.action + "\t" + r.text + "\t" + (r.local ? "true" : "false"))
        const error = Julia.applyShortcuts(rows.join("\n"))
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

    // One action: its label, its field, a Reset button and the box that stores the shortcut for this project only, on
    // one line, and below them a note of where the current value comes from. The field is read-only: while it has the
    // keyboard focus, a key press fills it with the shortcut for that key (Julia.captureShortcut). `inheritedValue` is
    // the value without the local layer, which Reset restores. `source` is the note that Julia gives, such as
    // "built-in default".
    component ShortcutRow: Column {
        id: row
        required property string action
        required property string label
        required property string source
        required property string inheritedValue

        spacing: Math.round(6 * windowProps.fontScale)
        // Sets the field and the box from the values that Julia gives for the action.
        function load(value, isLocal) {
            field.text = value
            localBox.checked = isLocal
        }

        // Gives the field the keyboard focus, so that the next key press fills it.
        function focusField() {
            field.forceActiveFocus()
        }

        property alias text: field.text
        property alias local: localBox.checked

        // Handles a key press in the field. Tab, Shift+Tab, Return, Enter and Escape are not captured: they move the
        // focus, confirm the dialog or close it, as they do elsewhere in the dialog. Any other key press goes to Julia,
        // which says whether it fills the field, is ignored (a modifier key alone), or is not a shortcut key.
        function handleKey(event) {
            if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab || event.key === Qt.Key_Return
                    || event.key === Qt.Key_Enter || event.key === Qt.Key_Escape) {
                event.accepted = false
                return
            }
            event.accepted = true
            const result = Julia.captureShortcut(event.key, event.modifiers)
            const separator = result.indexOf(":")
            const tag = separator < 0 ? result : result.substring(0, separator)
            const value = separator < 0 ? "" : result.substring(separator + 1)
            if (tag === "shortcut") {
                field.text = value
                dialog.errorText = ""
            } else if (tag === "error") {
                dialog.errorText = row.label + ": " + value
            }
            // "ignore" is a press of a modifier key alone: the field keeps its value.
        }

        Row {
            spacing: Math.round(8 * windowProps.fontScale)
            Text {
                width: Math.round(150 * windowProps.fontScale)
                height: Math.round(30 * windowProps.fontScale)
                text: row.label
                color: "#c0caf5"
                verticalAlignment: Text.AlignVCenter
                font.pixelSize: Math.round(13 * windowProps.fontScale)
            }

            Controls.TextField {
                id: field
                width: Math.round(160 * windowProps.fontScale)
                height: Math.round(30 * windowProps.fontScale)
                readOnly: true
                color: "#c0caf5"
                font.pixelSize: Math.round(14 * windowProps.fontScale)
                Keys.onPressed: function (event) {
                    row.handleKey(event)
                }
                background: Rectangle {
                    color: "#16161e"
                    radius: Math.round(3 * windowProps.fontScale)
                    border.width: field.activeFocus ? 2 : 1
                    border.color: field.activeFocus ? "#7aa2f7" : "#292e42"
                }
            }

            DialogButton {
                text: "Reset"
                onClicked: {
                    field.text = row.inheritedValue
                    localBox.checked = false
                }
            }

            Controls.CheckBox {
                id: localBox
                height: Math.round(30 * windowProps.fontScale)
                enabled: windowProps.localAvailable
                text: "Store for this project only"

                indicator: Rectangle {
                    x: localBox.leftPadding
                    y: (localBox.height - height) / 2
                    implicitWidth: Math.round(16 * windowProps.fontScale)
                    implicitHeight: Math.round(16 * windowProps.fontScale)
                    radius: Math.round(3 * windowProps.fontScale)
                    color: "#16161e"
                    border.color: localBox.checked ? "#7aa2f7" : "#565f89"

                    Text {
                        anchors.centerIn: parent
                        text: "✓"
                        color: "#7aa2f7"
                        font.pixelSize: Math.round(12 * windowProps.fontScale)
                        visible: localBox.checked
                    }
                }
                contentItem: Text {
                    leftPadding: localBox.indicator.width + Math.round(8 * windowProps.fontScale)
                    text: localBox.text
                    color: localBox.enabled ? "#c0caf5" : "#565f89"
                    verticalAlignment: Text.AlignVCenter
                    font.pixelSize: Math.round(13 * windowProps.fontScale)
                }
            }
        }

        Text {
            text: "Current value: " + row.source
            color: "#a9b1d6"
            font.pixelSize: Math.round(12 * windowProps.fontScale)
        }
    }

    // The rows and the notes scroll when they are taller than the dialog. The vertical bar takes 16 pixels, so the
    // column is narrower than the scroll view by that amount.
    contentItem: Controls.ScrollView {
        id: scroll
        clip: true

        // The bar is placed on the right edge, beside the viewport, and is as tall as the viewport.
        Controls.ScrollBar.vertical: Controls.ScrollBar {
            x: scroll.width - width
            y: Math.round(0 * windowProps.fontScale)
            height: scroll.availableHeight
            contentItem: Rectangle {
                implicitWidth: Math.round(8 * windowProps.fontScale)
                radius: Math.round(4 * windowProps.fontScale)
                color: "#565f89"
            }
        }

        Column {
            width: scroll.availableWidth - Math.round(16 * windowProps.fontScale)
            spacing: Math.round(14 * windowProps.fontScale)
            // The forms that a shortcut can be written in (see parse_shortcut in Settings.jl).
            Text {
                width: parent.width
                text: "Click a field and press the shortcut, for example F2, Ctrl+A or Ctrl+Meta+B."
                wrapMode: Text.WordWrap
                color: "#a9b1d6"
                font.pixelSize: Math.round(12 * windowProps.fontScale)
            }

            ShortcutRow {
                id: selectRow
                width: parent.width
                action: "select"
                label: "Select"
                source: windowProps.shortcutSelectSource
                inheritedValue: windowProps.shortcutSelectInherited
            }

            ShortcutRow {
                id: zoomRow
                width: parent.width
                action: "zoom"
                label: "Zoom"
                source: windowProps.shortcutZoomSource
                inheritedValue: windowProps.shortcutZoomInherited
            }

            ShortcutRow {
                id: resetRow
                width: parent.width
                action: "reset"
                label: "Reset view"
                source: windowProps.shortcutResetViewSource
                inheritedValue: windowProps.shortcutResetViewInherited
            }

            ShortcutRow {
                id: resetLayoutRow
                width: parent.width
                action: "reset_layout"
                label: "Reset layout"
                source: windowProps.shortcutResetLayoutSource
                inheritedValue: windowProps.shortcutResetLayoutInherited
            }

            ShortcutRow {
                id: sepRow
                width: parent.width
                action: "separate"
                label: "Separate panes mode"
                source: windowProps.shortcutSeparatePanesModeSource
                inheritedValue: windowProps.shortcutSeparatePanesModeInherited
            }

            ShortcutRow {
                id: combinedRow
                width: parent.width
                action: "combined"
                label: "Combined output mode"
                source: windowProps.shortcutCombinedOutputModeSource
                inheritedValue: windowProps.shortcutCombinedOutputModeInherited
            }

            ShortcutRow {
                id: addGroupRow
                width: parent.width
                action: "add_group"
                label: "Add group pane"
                source: windowProps.shortcutAddGroupPaneSource
                inheritedValue: windowProps.shortcutAddGroupPaneInherited
            }

            ShortcutRow {
                id: saveGroupRow
                width: parent.width
                action: "save_group_template"
                label: "Save group template"
                source: windowProps.shortcutSaveGroupTemplateSource
                inheritedValue: windowProps.shortcutSaveGroupTemplateInherited
            }

            ShortcutRow {
                id: shortcutsRow
                width: parent.width
                action: "shortcuts_dialog"
                label: "Shortcuts dialog"
                source: windowProps.shortcutShortcutsDialogSource
                inheritedValue: windowProps.shortcutShortcutsDialogInherited
            }

            ShortcutRow {
                id: appearanceRow
                width: parent.width
                action: "appearance_dialog"
                label: "Appearance dialog"
                source: windowProps.shortcutAppearanceDialogSource
                inheritedValue: windowProps.shortcutAppearanceDialogInherited
            }

            ShortcutRow {
                id: rearrangeRow
                width: parent.width
                action: "rearrange_mode"
                label: "Rearrange panes"
                source: windowProps.shortcutRearrangePanesSource
                inheritedValue: windowProps.shortcutRearrangePanesInherited
            }

            ShortcutRow {
                id: saveLayoutRow
                width: parent.width
                action: "save_layout"
                label: "Save layout template"
                source: windowProps.shortcutSaveLayoutTemplateSource
                inheritedValue: windowProps.shortcutSaveLayoutTemplateInherited
            }

            ShortcutRow {
                id: primaryRankRow
                width: parent.width
                action: "primary_rank"
                label: "Primary rank"
                source: windowProps.shortcutPrimaryRankSource
                inheritedValue: windowProps.shortcutPrimaryRankInherited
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
