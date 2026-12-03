pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls

import "../Units.js" as Units

// The mining plan (#116): where earnings go, when to stop, and at which hours.
// Each setting reads title, description, control. The decisions live in
// MiningController; this only shows and edits them.
ColumnLayout {
    id: root

    property var controller: null
    property bool nodeRunning: false

    // Where earnings go is read by the node at start, so changing it restarts it.
    signal changePayeeRequested()
    // Older configs cap what auto-claim pays; this lifts the cap (restart).
    signal keepPayingRequested()

    readonly property var c: root.controller
    readonly property bool ready: root.c !== null

    spacing: Theme.spacing.small

    function shortAddress(address) {
        const a = String(address || "")
        return a.length > 14 ? a.slice(0, 6) + "…" + a.slice(-4) : a
    }

    // Older configs stop paying at a balance. Mining past it would only make
    // tickets that expire, so mining stops there too; this offers to lift it.
    LogosNotice {
        objectName: "miningCapNotice"
        Layout.fillWidth: true
        shown: root.ready && root.nodeRunning && root.c.capped
        severity: root.ready && root.c.capReached ? LogosNotice.Warning : LogosNotice.Info
        title: root.ready && root.c.capReached
               ? qsTr("Your node stopped paying at %1").arg(root.ready ? Units.format(root.c.capLepta) : "")
               : qsTr("Your node stops paying at %1").arg(root.ready ? Units.format(root.c.capLepta) : "")
        message: qsTr("An older setting. Mining stops there too, so no ticket goes to waste. Keep paying lets your plan decide when to stop. The node restarts once.")
        actions: [
            LogosButton {
                objectName: "miningKeepPaying"
                text: qsTr("Keep paying")
                onClicked: root.keepPayingRequested()
            }
        ]
    }

    LogosText {
        Layout.topMargin: Theme.spacing.small
        text: qsTr("Plan")
        font.pixelSize: Theme.typography.subtitleText
        font.weight: Theme.typography.weightMedium
    }

    component Setting: ColumnLayout {
        property alias title: titleText.text
        property alias description: descriptionText.text
        Layout.fillWidth: true
        spacing: Theme.spacing.tiny
        LogosText {
            id: titleText
            Layout.fillWidth: true
            font.weight: Theme.typography.weightBold
        }
        LogosText {
            id: descriptionText
            Layout.fillWidth: true
            Layout.bottomMargin: Theme.spacing.tiny
            visible: text.length > 0
            wrapMode: Text.WordWrap
            color: Theme.palette.textSecondary
            font.pixelSize: Theme.typography.secondaryText
        }
    }

    LogosFrame {
        Layout.fillWidth: true
        padding: Theme.spacing.large
        backgroundColor: Theme.palette.backgroundSecondary
        borderColor: "transparent"
        radius: Theme.spacing.radiusMedium

        contentItem: ColumnLayout {
            // Room between settings, so each reads on its own.
            spacing: Theme.spacing.xlarge

            // -- Pays into --
            Setting {
                title: qsTr("Pays into")
                description: qsTr("Every ticket mining finds is paid here automatically. Changing it restarts the node. To fund other keys, transfer from this account.")

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spacing.small
                    LogosText {
                        objectName: "miningPayee"
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        elide: Text.ElideRight
                        text: !root.ready ? ""
                              : root.c.payeeAddress.length > 0
                                ? (root.c.payeeName.length > 0 ? root.c.payeeName + " · " : "") + root.shortAddress(root.c.payeeAddress)
                              : root.c.powStatusKnown ? qsTr("No account yet") : qsTr("Shown once the node is online")
                    }
                    LogosButton {
                        objectName: "miningChangePayee"
                        text: root.ready && root.c.noPayee ? qsTr("Choose") : qsTr("Change")
                        enabled: root.nodeRunning
                        onClicked: root.changePayeeRequested()
                    }
                }
                LogosText {
                    objectName: "miningSplitNote"
                    Layout.fillWidth: true
                    visible: root.ready && root.c.splitPayees
                    wrapMode: Text.WordWrap
                    color: Theme.palette.warning
                    font.pixelSize: Theme.typography.secondaryText
                    text: root.ready ? qsTr("Set up earlier to split between %n account(s). Change pays one account only.", "", root.c.claimTargets.length) : ""
                }
            }

            // -- Stop at --
            Setting {
                title: qsTr("Stop at")
                description: qsTr("Mining stops by itself once your stake reaches this.")

                LogosComboBox {
                    objectName: "miningGoalMode"
                    Layout.fillWidth: true
                    model: [qsTr("Never: mine until I stop it"), qsTr("A share of the network's stake"), qsTr("A balance")]
                    currentIndex: root.ready ? root.c.goalMode : 0
                    onActivated: function(index) { if (root.ready) root.c.setGoalMode(index) }
                }

                RowLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spacing.small
                    visible: root.ready && root.c.goalMode === 1
                    spacing: Theme.spacing.medium
                    LogosSlider {
                        objectName: "miningGoalShare"
                        Layout.fillWidth: true
                        from: 0.01
                        to: 2
                        stepSize: 0.01
                        trackColor: Theme.palette.backgroundInset
                        value: root.ready ? root.c.sharePercent : 0.5
                        onMoved: if (root.ready) root.c.setSharePercent(Math.round(value * 100) / 100)
                    }
                    LogosText {
                        objectName: "miningGoalShareAmount"
                        textFormat: Text.StyledText
                        text: root.ready
                              ? qsTr("<b>%1 %</b> = <font color=\"%2\">%3</font>")
                                    .arg(root.c.sharePercent.toFixed(2))
                                    .arg(Theme.palette.primary)
                                    .arg(Units.format(String(Math.round(root.c.networkStakeLepta * root.c.sharePercent / 100))))
                              : ""
                    }
                }

                LogosTextField {
                    id: goalBalanceField
                    objectName: "miningGoalBalance"
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spacing.small
                    visible: root.ready && root.c.goalMode === 2
                    placeholderText: qsTr("Stake to reach (%1)").arg(Units.SYMBOL)
                    validator: RegularExpressionValidator { regularExpression: Units.inputRegExp(Qt.locale()) }
                    // Filled once, not bound: a binding would rewrite the field mid-typing.
                    property bool filled: false
                    onVisibleChanged: if (visible && !filled && root.ready) {
                        filled = true
                        text = Units.formatPlain(root.c.goalBalanceLepta)
                    }
                    onTextChanged: {
                        if (!filled) return
                        const lepta = Units.toLepta(Units.normalizeInput(text))
                        if (root.ready && lepta.length > 0) root.c.setGoalBalance(lepta)
                    }
                }

                LogosText {
                    objectName: "miningGoalEta"
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spacing.tiny
                    visible: text.length > 0
                    wrapMode: Text.WordWrap
                    color: Theme.palette.textSecondary
                    font.pixelSize: Theme.typography.secondaryText
                    text: !root.ready || root.c.goalLepta < 0 ? ""
                          : root.c.goalReached ? qsTr("Reached.")
                          : root.c.etaText.charAt(0).toUpperCase() + root.c.etaText.slice(1) + "."
                }

                LogosText {
                    Layout.fillWidth: true
                    visible: root.ready && root.c.goalMode === 1 && root.c.networkStakeEstimated
                    wrapMode: Text.WordWrap
                    color: Theme.palette.textTertiary
                    font.pixelSize: Theme.typography.secondaryText
                    text: qsTr("Uses the genesis stake (about 25,200 %1) until the node reports the live total, which grows as everyone mines.").arg(Units.SYMBOL)
                }
            }

            // -- When --
            Setting {
                title: qsTr("When")
                description: qsTr("Mining runs only in these hours, in your computer's time.")

                GridLayout {
                    Layout.fillWidth: true
                    columns: width < 420 ? 1 : 3
                    columnSpacing: Theme.spacing.small
                    rowSpacing: Theme.spacing.small
                    LogosComboBox {
                        objectName: "miningScheduleMode"
                        Layout.fillWidth: true
                        model: [qsTr("Any time"), qsTr("Only between")]
                        currentIndex: root.ready ? root.c.scheduleMode : 0
                        onActivated: function(index) { if (root.ready) root.c.setScheduleMode(index) }
                    }
                    LogosComboBox {
                        objectName: "miningScheduleFrom"
                        Layout.fillWidth: true
                        visible: root.ready && root.c.scheduleMode === 1
                        model: [...Array(24).keys()].map(h => root.ready ? root.c.hourLabel(h) : "")
                        currentIndex: root.ready ? root.c.fromHour : 22
                        onActivated: function(index) { if (root.ready) root.c.setHours(index, root.c.toHour) }
                    }
                    LogosComboBox {
                        objectName: "miningScheduleTo"
                        Layout.fillWidth: true
                        visible: root.ready && root.c.scheduleMode === 1
                        model: [...Array(24).keys()].map(h => qsTr("to %1").arg(root.ready ? root.c.hourLabel(h) : ""))
                        currentIndex: root.ready ? root.c.toHour : 7
                        onActivated: function(index) { if (root.ready) root.c.setHours(root.c.fromHour, index) }
                    }
                }
            }
        }
    }
}
