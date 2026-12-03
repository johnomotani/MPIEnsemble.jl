import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import jlqml

// Top-level window: a menu bar, then a tab bar above a stack. The stack holds a Pane for each REPL pane
// (`replModel`), of which only the one in the selected tab is visible, and a MpiTabView for each open MPI
// tab (`mpiTabs`), of which only the selected one is visible. `tabModel` is built by Julia, with the roles
// tabId, tabTitle and ended. Only a visible pane takes input or is refilled. Julia.windowClosed() is called
// when the window is closed; the Julia event loop in Gui.jl then returns. Julia asks for the window to close
// by changing `closeRequest`, once its last tab has closed, or after the first tab's launch dialog is
// cancelled. While the window has no tab (`windowProps.askLaunch`), LaunchDialog opens at start-up, and the +
// button opens it at any other time.
//
// ApplicationWindow places the menu bar above the window contents, so the tab bar is anchored to the
// top of the contents.
//
// Each MPI tab has its own job, Kill MPI and Restart MPI buttons, and rank panes; see MpiTabView.qml.
Controls.ApplicationWindow {
    id: win
    // Hidden until its size is set at start-up (see Component.onCompleted), so that it does not first appear
    // at another size.
    visible: false
    title: "MPIEnsemble"
    color: "#1a1b26"

    readonly property int selectedId: windowProps.selected
    readonly property int selectedPane: windowProps.selectedPane
    readonly property int closeRequest: windowProps.closeRequest

    onClosing: Julia.windowClosed()
    onCloseRequestChanged: {
        if (closeRequest > 0)
            Qt.callLater(win.close)
    }

    // Asks what the next tab runs: a serial Julia REPL or MPI ranks. The dialog reports its answer to Julia.
    LaunchDialog {
        id: launchDialog
    }

    // Shows and edits the keyboard shortcuts, from the Settings menu (see SettingsDialog.qml).
    SettingsDialog {
        id: settingsDialog
    }

    // Asks for a rank group of the selected MPI tab, from the Mode menu (see RankGroupDialog.qml).
    RankGroupDialog {
        id: rankGroupDialog
    }

    // Asks for the primary rank of the selected MPI tab, from the Mode menu (see PrimaryRankDialog.qml).
    PrimaryRankDialog {
        id: primaryRankDialog
    }

    // Names and saves the rank groups of the selected MPI tab as a group template, from the Mode menu (see
    // SaveGroupTemplateDialog.qml).
    SaveGroupTemplateDialog {
        id: saveGroupTemplateDialog
    }

    // Names and saves the placement of the panes of the selected MPI tab as a layout template, from the Rearrange menu
    // (see SaveLayoutTemplateDialog.qml).
    SaveLayoutTemplateDialog {
        id: saveLayoutTemplateDialog
    }

    // Says why a group or layout template could not be selected, from the Mode or Rearrange menu. Its title names the
    // kind of template that was being selected.
    Controls.Dialog {
        id: templateErrorDialog

        property string messageText: ""

        parent: Controls.Overlay.overlay
        anchors.centerIn: parent
        width: Math.round(360 * windowProps.fontScale)
        padding: Math.round(16 * windowProps.fontScale)
        modal: true
        title: "Select group template"
        standardButtons: Controls.Dialog.Ok

        // Return and Enter close the dialog, as its OK button does.
        Shortcut {
            sequences: ["Return", "Enter"]
            enabled: templateErrorDialog.visible
            onActivated: templateErrorDialog.accept()
        }
        background: Rectangle {
            color: "#1f2335"
            border.color: "#292e42"
            radius: Math.round(4 * windowProps.fontScale)
        }
        contentItem: Text {
            width: templateErrorDialog.availableWidth
            text: templateErrorDialog.messageText
            color: "#f7768e"
            font.pixelSize: Math.round(13 * windowProps.fontScale)
            wrapMode: Text.WordWrap
        }
    }

    // Shows and edits the window's appearance, from the Settings menu (see AppearanceDialog.qml).
    AppearanceDialog {
        id: appearanceDialog
    }

    // The keyboard shortcuts of the window's actions, which are the menu items' shortcuts (see MenuEntry). Each does what
    // its menu item does, and is enabled as the item is.
    Shortcut {
        sequence: windowProps.shortcutSeparatePanesMode
        context: Qt.ApplicationShortcut
        enabled: windowProps.modeEnabled
        onActivated: Julia.setMode(win.selectedId, "separate")
    }
    Shortcut {
        sequence: windowProps.shortcutCombinedOutputMode
        context: Qt.ApplicationShortcut
        enabled: windowProps.modeEnabled
        onActivated: Julia.setMode(win.selectedId, "combined")
    }
    Shortcut {
        sequence: windowProps.shortcutPrimaryRank
        context: Qt.ApplicationShortcut
        enabled: windowProps.modeEnabled
        onActivated: primaryRankDialog.open()
    }
    Shortcut {
        sequence: windowProps.shortcutAddGroupPane
        context: Qt.ApplicationShortcut
        enabled: windowProps.modeEnabled
        onActivated: rankGroupDialog.open()
    }
    Shortcut {
        sequence: windowProps.shortcutSaveGroupTemplate
        context: Qt.ApplicationShortcut
        enabled: windowProps.modeEnabled && windowProps.hasGroups
        onActivated: saveGroupTemplateDialog.open()
    }
    Shortcut {
        sequence: windowProps.shortcutShortcutsDialog
        context: Qt.ApplicationShortcut
        onActivated: settingsDialog.open()
    }
    Shortcut {
        sequence: windowProps.shortcutAppearanceDialog
        context: Qt.ApplicationShortcut
        onActivated: appearanceDialog.open()
    }
    Shortcut {
        sequence: windowProps.shortcutRearrangePanes
        context: Qt.ApplicationShortcut
        enabled: windowProps.modeEnabled && windowProps.mode !== "combined"
        onActivated: Julia.setRearranging(win.selectedId, !windowProps.rearranging)
    }
    Shortcut {
        sequence: windowProps.shortcutSaveLayoutTemplate
        context: Qt.ApplicationShortcut
        enabled: windowProps.modeEnabled
        onActivated: saveLayoutTemplateDialog.open()
    }

    // The metrics of the monospace font that the panes use (see Pane.qml), which convert the window size in characters
    // to pixels.
    TextMetrics {
        id: cellMetrics
        font.family: "monospace"
        font.pixelSize: Math.round(13 * windowProps.fontScale)
        text: "MMMMMMMMMM"
    }

    // Sets the window's size and shows it. The size is the Appearance setting, in characters, of the window's outer
    // size, so the menu bar and the tab bar take part of its height. The window is maximised when the setting says
    // so, and its size is then the one it returns to.
    Component.onCompleted: {
        win.width = windowProps.windowWidth * cellMetrics.advanceWidth / 10
        win.height = windowProps.windowHeight * Math.ceil(cellMetrics.height)
        if (windowProps.maximiseWindow)
            win.showMaximized()
        else
            win.show()
        if (windowProps.askLaunch)
            launchDialog.open()
    }

    // A menu in the dark palette. Its items, including the titles of its submenus, are MenuEntry items.
    // Qt does not widen a menu when its items' widths change after it is built, so the menu takes the width of its
    // widest item each time it is about to show.
    component DarkMenu: Controls.Menu {
        delegate: MenuEntry {}
        onAboutToShow: {
            let w = 0
            for (let i = 0; i < count; ++i)
                w = Math.max(w, itemAt(i).implicitWidth)
            implicitWidth = w
        }
        background: Rectangle {
            color: "#1f2335"
            border.color: "#292e42"
        }
    }

    // An item of a menu. An item that is not available is drawn in a dimmer grey that stays readable.
    // A menu item. `shortcut` is the key sequence that triggers the item, shown on the right; the root's Shortcut
    // elements trigger it (see below), since a menu's items exist only while the menu is open.
    component MenuEntry: Controls.MenuItem {
        id: entry
        property color textColor: "#c0caf5"
        property string shortcut: ""

        // The width of the label and the shortcut, measured as text so that the item is wide enough for both.
        TextMetrics {
            id: labelMetrics
            font.pixelSize: Math.round(13 * windowProps.fontScale)
            text: entry.text
        }
        TextMetrics {
            id: keysMetrics
            font.pixelSize: Math.round(12 * windowProps.fontScale)
            text: entry.shortcut
        }
        // The label is indented past the check mark of a checkable entry, and the keys are kept clear of the label.
        readonly property real labelInset: Math.round((entry.checkable ? 28 : 12) * windowProps.fontScale)
        implicitWidth: labelMetrics.advanceWidth + keysMetrics.advanceWidth + labelInset +
            Math.round(36 * windowProps.fontScale)

        contentItem: Item {
            Text {
                id: label
                anchors.left: parent.left
                anchors.leftMargin: labelInset
                anchors.verticalCenter: parent.verticalCenter
                text: entry.text
                color: entry.enabled ? entry.textColor : "#737aa2"
                font.pixelSize: Math.round(13 * windowProps.fontScale)
            }
            Text {
                id: keys
                anchors.right: parent.right
                anchors.rightMargin: Math.round(12 * windowProps.fontScale)
                anchors.verticalCenter: parent.verticalCenter
                text: entry.shortcut
                color: "#a9b1d6"
                font.pixelSize: Math.round(12 * windowProps.fontScale)
            }
        }
        background: Rectangle {
            implicitHeight: Math.round(28 * windowProps.fontScale)
            color: entry.highlighted ? "#292e42" : "transparent"
        }
    }

    // Placeholder menus. Each holds one disabled item until its feature is implemented.
    component PlaceholderMenu: DarkMenu {
        required property string menuTitle
        title: menuTitle

        MenuEntry {
            text: "Not available yet"
            enabled: false
        }
    }

    menuBar: Controls.MenuBar {
        background: Rectangle {
            implicitHeight: Math.round(28 * windowProps.fontScale)
            color: "#16161e"
        }

        delegate: Controls.MenuBarItem {
            id: menuBarItem

            contentItem: Text {
                leftPadding: Math.round(10 * windowProps.fontScale)
                rightPadding: Math.round(10 * windowProps.fontScale)
                verticalAlignment: Text.AlignVCenter
                text: menuBarItem.text
                color: "#c0caf5"
                font.pixelSize: Math.round(13 * windowProps.fontScale)
            }
            background: Rectangle {
                implicitHeight: Math.round(28 * windowProps.fontScale)
                color: menuBarItem.highlighted ? "#292e42" : "transparent"
            }
        }

        DarkMenu {
            title: "Settings"

            MenuEntry {
                text: "Shortcuts..."
                shortcut: windowProps.shortcutShortcutsDialog
                onTriggered: settingsDialog.open()
            }

            MenuEntry {
                text: "Appearance..."
                shortcut: windowProps.shortcutAppearanceDialog
                onTriggered: appearanceDialog.open()
            }
        }
        // The display mode of the selected MPI tab. The items are disabled for a serial REPL tab, or with no tab.
        // The checked item shows the tab's mode, which Julia sets (`windowProps.mode`). A click toggles an item's own
        // check, so the item binds `checked` to the mode again after asking Julia to change it.
        DarkMenu {
            title: "Mode"

            MenuEntry {
                text: "Separate panes"
                shortcut: windowProps.shortcutSeparatePanesMode
                checkable: true
                enabled: windowProps.modeEnabled
                checked: windowProps.mode === "separate"
                onTriggered: {
                    Julia.setMode(win.selectedId, "separate")
                    checked = Qt.binding(() => windowProps.mode === "separate")
                }
            }
            MenuEntry {
                text: "Combined output"
                shortcut: windowProps.shortcutCombinedOutputMode
                checkable: true
                enabled: windowProps.modeEnabled
                checked: windowProps.mode === "combined"
                onTriggered: {
                    Julia.setMode(win.selectedId, "combined")
                    checked = Qt.binding(() => windowProps.mode === "combined")
                }
            }
            Controls.MenuSeparator {}
            MenuEntry {
                text: "Primary rank (" + windowProps.primaryRank + ")..."
                shortcut: windowProps.shortcutPrimaryRank
                enabled: windowProps.modeEnabled
                onTriggered: primaryRankDialog.open()
            }
            Controls.MenuSeparator {}
            MenuEntry {
                text: "Rank groups"
                checkable: true
                enabled: windowProps.modeEnabled
                checked: windowProps.mode === "groups"
                onTriggered: {
                    Julia.setMode(win.selectedId, "groups")
                    checked = Qt.binding(() => windowProps.mode === "groups")
                }
            }
            MenuEntry {
                text: "Add group pane..."
                shortcut: windowProps.shortcutAddGroupPane
                enabled: windowProps.modeEnabled
                onTriggered: rankGroupDialog.open()
            }
            Controls.MenuSeparator {}
            MenuEntry {
                text: "Save group template..."
                shortcut: windowProps.shortcutSaveGroupTemplate
                enabled: windowProps.modeEnabled && windowProps.hasGroups
                onTriggered: saveGroupTemplateDialog.open()
            }
            // The submenus list the templates of the window, in the order they were saved. Each entry is added to and
            // removed from its submenu as the model changes.
            DarkMenu {
                id: selectTemplateMenu

                title: "Select group template"
                enabled: windowProps.modeEnabled && windowProps.hasGroupTemplates

                Instantiator {
                    model: templateList

                    MenuEntry {
                        required property string templateName

                        text: templateName
                        onTriggered: {
                            const error = Julia.selectGroupTemplate(win.selectedId, templateName)
                            if (error !== "") {
                                templateErrorDialog.title = "Select group template"
                                templateErrorDialog.messageText = error
                                templateErrorDialog.open()
                            }
                        }
                    }
                    onObjectAdded: (index, object) => selectTemplateMenu.insertItem(index, object)
                    onObjectRemoved: (index, object) => selectTemplateMenu.removeItem(object)
                }
            }
            DarkMenu {
                id: deleteTemplateMenu

                title: "Delete group template"
                enabled: windowProps.hasGroupTemplates

                Instantiator {
                    model: templateList

                    MenuEntry {
                        required property string templateName

                        text: templateName
                        onTriggered: Julia.deleteGroupTemplate(templateName)
                    }
                    onObjectAdded: (index, object) => deleteTemplateMenu.insertItem(index, object)
                    onObjectRemoved: (index, object) => deleteTemplateMenu.removeItem(object)
                }
            }
        }
        DarkMenu {
            title: "Rearrange"

            MenuEntry {
                text: "Rearrange panes"
                shortcut: windowProps.shortcutRearrangePanes
                checkable: true
                enabled: windowProps.modeEnabled && windowProps.mode !== "combined"
                checked: windowProps.rearranging
                onTriggered: {
                    Julia.setRearranging(win.selectedId, checked)
                    checked = Qt.binding(() => windowProps.rearranging)
                }
            }
            Controls.MenuSeparator {}
            MenuEntry {
                text: "Save layout template..."
                shortcut: windowProps.shortcutSaveLayoutTemplate
                enabled: windowProps.modeEnabled
                onTriggered: saveLayoutTemplateDialog.open()
            }
            // As the group template submenus, these list the layout templates of the window in the order they were saved.
            DarkMenu {
                id: selectLayoutMenu

                title: "Select layout template"
                enabled: windowProps.modeEnabled && windowProps.hasLayoutTemplates

                Instantiator {
                    model: layoutTemplateList

                    MenuEntry {
                        required property string templateName

                        text: templateName
                        onTriggered: {
                            const error = Julia.selectLayoutTemplate(win.selectedId, templateName)
                            if (error !== "") {
                                templateErrorDialog.title = "Select layout template"
                                templateErrorDialog.messageText = error
                                templateErrorDialog.open()
                            }
                        }
                    }
                    onObjectAdded: (index, object) => selectLayoutMenu.insertItem(index, object)
                    onObjectRemoved: (index, object) => selectLayoutMenu.removeItem(object)
                }
            }
            DarkMenu {
                id: deleteLayoutMenu

                title: "Delete layout template"
                enabled: windowProps.hasLayoutTemplates

                Instantiator {
                    model: layoutTemplateList

                    MenuEntry {
                        required property string templateName

                        text: templateName
                        onTriggered: Julia.deleteLayoutTemplate(templateName)
                    }
                    onObjectAdded: (index, object) => deleteLayoutMenu.insertItem(index, object)
                    onObjectRemoved: (index, object) => deleteLayoutMenu.removeItem(object)
                }
            }
        }
    }

    Rectangle {
        id: tabBar
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: Math.round(32 * windowProps.fontScale)
        color: "#16161e"

        Row {
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            spacing: Math.round(2 * windowProps.fontScale)
            Repeater {
                model: tabModel

                delegate: Rectangle {
                    id: tab
                    required property int tabId
                    required property string tabTitle
                    required property bool ended

                    width: Math.round(170 * windowProps.fontScale)
                    height: tabBar.height
                    color: tab.tabId === win.selectedId ? "#292e42" : "#1f2335"

                    Text {
                        anchors.left: parent.left
                        anchors.leftMargin: Math.round(10 * windowProps.fontScale)
                        anchors.right: closeButton.left
                        anchors.rightMargin: Math.round(6 * windowProps.fontScale)
                        anchors.verticalCenter: parent.verticalCenter
                        text: tab.tabTitle
                        elide: Text.ElideRight
                        color: tab.ended ? "#565f89" : "#c0caf5"
                        font.pixelSize: Math.round(13 * windowProps.fontScale)
                    }

                    // Left click selects the tab; middle click closes it. The close button is above
                    // this area, so its clicks do not reach it.
                    MouseArea {
                        anchors.fill: parent
                        acceptedButtons: Qt.LeftButton | Qt.MiddleButton
                        onClicked: function (mouse) {
                            if (mouse.button === Qt.MiddleButton)
                                Julia.closeTab(tab.tabId)
                            else
                                Julia.selectTab(tab.tabId)
                        }
                    }

                    Rectangle {
                        id: closeButton
                        anchors.right: parent.right
                        anchors.rightMargin: Math.round(4 * windowProps.fontScale)
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.round(20 * windowProps.fontScale)
                        height: Math.round(20 * windowProps.fontScale)
                        radius: Math.round(3 * windowProps.fontScale)
                        color: closeMouse.containsMouse ? "#3b4261" : "transparent"

                        Text {
                            anchors.centerIn: parent
                            text: "×"
                            color: "#c0caf5"
                            font.pixelSize: Math.round(15 * windowProps.fontScale)
                        }

                        MouseArea {
                            id: closeMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            acceptedButtons: Qt.LeftButton
                            onClicked: Julia.closeTab(tab.tabId)
                        }
                    }
                }
            }

            Rectangle {
                id: newTabButton
                width: Math.round(32 * windowProps.fontScale)
                height: tabBar.height
                color: newMouse.containsMouse ? "#292e42" : "transparent"

                Text {
                    anchors.centerIn: parent
                    text: "+"
                    color: "#c0caf5"
                    font.pixelSize: Math.round(18 * windowProps.fontScale)
                }

                MouseArea {
                    id: newMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.LeftButton
                    onClicked: launchDialog.open()
                }
            }
        }
    }

    Item {
        id: stack
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: tabBar.bottom
        anchors.bottom: parent.bottom

        // The roles of the pane model are the required properties of Pane.
        Repeater {
            model: replModel

            delegate: Pane {
                anchors.fill: parent
                anchors.margins: Math.round(8 * windowProps.fontScale)
                visible: paneId === win.selectedPane
            }
        }

        // One MpiTabView per open MPI tab, each shown while its tab is selected.
        Repeater {
            model: mpiTabs

            delegate: MpiTabView {
                anchors.fill: parent
                anchors.margins: Math.round(8 * windowProps.fontScale)
                selectedId: win.selectedId
            }
        }
    }
}
