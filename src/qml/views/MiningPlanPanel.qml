pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls

import "../controls"
import "../Units.js" as Units

// The mining plan (#116): where earnings go, when to stop, and at which hours.
// Each setting reads title, description, control. The decisions live in
// MiningController; this only shows and edits them.
ColumnLayout {
    id: root

    property var controller: null
    property bool nodeRunning: false
    property var accounts: []
    // Lepta by lowercase address without 0x.
    property var accountBalances: ({})

    // Where earnings go is read by the node at start, so saving it restarts it.
    signal payeeSaveRequested(string address)
    property bool payeeBusy: false
    property string payeeError: ""
    // The parent calls this once the node has the new account.
    function payeeSaved() {
        root.payeeBusy = false
        root.payeeError = ""
        root.pickedPayee = ""
    }
    // Older configs cap what auto-claim pays; this lifts the cap (restart).
    signal keepPayingRequested()

    readonly property var c: root.controller
    readonly property bool ready: root.c !== null

    spacing: Theme.spacing.small

    function shortAddress(address) {
        const a = String(address || "")
        return a.length > 14 ? a.slice(0, 6) + "…" + a.slice(-4) : a
    }
    function bare(address) {
        const k = String(address || "").trim().toLowerCase()
        return k.startsWith("0x") ? k.slice(2) : k
    }
    function balanceOf(address) { return root.accountBalances[root.bare(address)] || "" }

    // The goal typed, once the person is done: sent if it is an amount above zero that
    // differs from the plan's. What isn't an amount stays, with its error under the
    // field; an empty field shows the plan's goal again.
    function applyGoal(text) {
        if (!root.ready)
            return
        const lepta = Units.toLepta(Units.normalizeInput(text))
        if (lepta.length > 0 && Units.compareLepta(lepta, "0") > 0 && lepta !== root.c.goalBalanceLepta)
            root.c.setGoalBalance(lepta)
        else if (String(text).trim().length === 0 || lepta === root.c.goalBalanceLepta)
            root.showGoal()
    }
    // The plan's goal in the field, unless the person is typing there.
    function showGoal() {
        if (root.ready && !goalBalanceField.textInput.activeFocus)
            goalBalanceField.text = Units.formatInput(root.c.goalBalanceLepta)
    }
    function applyShare(value) {
        const share = Math.round(value * 100) / 100
        if (root.ready && share !== root.c.sharePercent)
            root.c.setSharePercent(share)
    }

    // The pick in the dropdown, until it is saved; empty = the node's account.
    property string pickedPayee: ""
    readonly property string currentPayee: root.ready ? root.c.payeeAddress : ""
    // Nothing set yet: offer the node's own default, so one press saves it.
    readonly property string shownPayee: root.pickedPayee.length > 0 ? root.pickedPayee
                                       : root.currentPayee.length > 0 ? root.currentPayee
                                       : root.ready && root.c.noPayee ? root.c.defaultPayeeAddress
                                       : ""
    readonly property bool payeeChanged: root.ready && root.c.powStatusKnown
                                         && root.shownPayee.length > 0
                                         && root.bare(root.shownPayee) !== root.bare(root.currentPayee)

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

                AccountComboBox {
                    id: payeeCombo
                    objectName: "miningPayeeCombo"
                    Layout.fillWidth: true
                    editable: false
                    enabled: root.nodeRunning && !root.payeeBusy
                    model: root.accounts
                    address: root.shownPayee
                    onPicked: function(address) {
                        root.pickedPayee = address
                        root.payeeError = ""
                    }
                    // An address outside the keystore still shows, as itself.
                    displayText: currentIndex >= 0 ? currentText
                                 : root.shownPayee.length > 0 ? root.shortAddress(root.shownPayee)
                                 : root.ready && root.c.powStatusKnown ? qsTr("Pick an account")
                                 : qsTr("Shown once the node is online")

                    delegate: LogosItemDelegate {
                        required property var modelData
                        required property int index
                        width: payeeCombo.width
                        implicitHeight: Math.max(36, implicitContentHeight + topPadding + bottomPadding)
                        highlighted: payeeCombo.highlightedIndex === index
                        contentItem: AccountSummary {
                            keyName: modelData.name || ""
                            roleLabel: modelData.roleLabel || ""
                            address: modelData.address || ""
                            balance: root.balanceOf(modelData.address)
                        }
                    }
                }

                // Shown once the pick differs from what the node pays into.
                RowLayout {
                    objectName: "miningPayeeChange"
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spacing.small
                    visible: root.payeeChanged
                    spacing: Theme.spacing.small
                    LogosText {
                        Layout.fillWidth: true
                        wrapMode: Text.WordWrap
                        color: Theme.palette.textSecondary
                        font.pixelSize: Theme.typography.secondaryText
                        text: root.ready && root.c.noPayee
                              ? qsTr("Nothing is paid until this is saved. The node restarts to pick it up.")
                              : qsTr("The node restarts to pick it up.")
                    }
                    LogosButton {
                        objectName: "miningPayeeCancel"
                        visible: root.pickedPayee.length > 0
                        text: qsTr("Cancel")
                        enabled: !root.payeeBusy
                        onClicked: {
                            root.pickedPayee = ""
                            root.payeeError = ""
                        }
                    }
                    LogosButton {
                        objectName: "miningPayeeSave"
                        variant: LogosButton.Variant.Primary
                        text: root.payeeBusy ? qsTr("Saving…") : qsTr("Save & restart")
                        enabled: root.nodeRunning && !root.payeeBusy
                        onClicked: {
                            root.payeeBusy = true
                            root.payeeError = ""
                            root.payeeSaveRequested(root.shownPayee)
                        }
                    }
                }
                LogosText {
                    objectName: "miningPayeeError"
                    Layout.fillWidth: true
                    visible: root.payeeError.length > 0
                    wrapMode: Text.WordWrap
                    color: Theme.palette.error
                    font.pixelSize: Theme.typography.secondaryText
                    text: root.payeeError
                }
                LogosText {
                    objectName: "miningSplitNote"
                    Layout.fillWidth: true
                    visible: root.ready && root.c.splitPayees
                    wrapMode: Text.WordWrap
                    color: Theme.palette.warning
                    font.pixelSize: Theme.typography.secondaryText
                    text: root.ready ? qsTr("Set up earlier to split between %n account(s). Saving a pick here pays that one account only.", "", root.c.claimTargets.length) : ""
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

                // The slider and its amount side by side, or the amount under the
                // slider where they don't both fit.
                GridLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spacing.small
                    visible: root.ready && root.c.goalMode === 1
                    columns: width < 420 ? 1 : 2
                    columnSpacing: Theme.spacing.medium
                    rowSpacing: Theme.spacing.tiny
                    LogosSlider {
                        id: shareSlider
                        objectName: "miningGoalShare"
                        Layout.fillWidth: true
                        from: 0.01
                        to: 2
                        stepSize: 0.01
                        trackColor: Theme.palette.backgroundInset
                        value: root.ready ? root.c.sharePercent : 0.5
                        Accessible.name: qsTr("Share of the network's stake to stop at")
                        // Applied when let go, not while dragging: each value on the way
                        // could start or stop mining. Arrow keys press it too.
                        onPressedChanged: if (!pressed) root.applyShare(value)
                    }
                    LogosText {
                        objectName: "miningGoalShareAmount"
                        Layout.fillWidth: true
                        wrapMode: Text.WordWrap
                        textFormat: Text.StyledText
                        // While dragging, the share under the thumb; else the plan's.
                        readonly property real share: shareSlider.pressed ? Math.round(shareSlider.value * 100) / 100
                                                                          : root.ready ? root.c.sharePercent : 0
                        text: root.ready
                              ? qsTr("<b>%1 %</b> = <font color=\"%2\">%3</font>")
                                    .arg(share.toFixed(2))
                                    .arg(Theme.palette.primary)
                                    .arg(Units.format(String(Math.round(root.c.networkStakeLepta * share / 100))))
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
                    // Not bound: a binding would rewrite the field mid-typing. It shows the
                    // plan's goal whenever it isn't being edited.
                    onVisibleChanged: if (visible) root.showGoal()
                }
                // What's typed stays; what isn't an amount is said, and not sent.
                LogosText {
                    objectName: "miningGoalBalanceError"
                    Layout.fillWidth: true
                    visible: goalBalanceField.visible && text.length > 0
                    text: Units.inputError(goalBalanceField.text)
                    color: Theme.palette.error
                    font.pixelSize: Theme.typography.secondaryText
                    wrapMode: Text.WordWrap
                }
                Connections {
                    target: goalBalanceField.textInput
                    // Enter, or leaving the field: only a finished amount is sent.
                    function onAccepted() { root.applyGoal(goalBalanceField.text) }
                    function onActiveFocusChanged() {
                        if (!goalBalanceField.textInput.activeFocus) root.applyGoal(goalBalanceField.text)
                    }
                }
                Connections {
                    target: root.c
                    function onGoalBalanceLeptaChanged() { root.showGoal() }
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
                    objectName: "miningGoalAgedNote"
                    Layout.fillWidth: true
                    visible: root.ready && root.c.goalMode !== 0
                    wrapMode: Text.WordWrap
                    color: Theme.palette.textTertiary
                    font.pixelSize: Theme.typography.secondaryText
                    text: qsTr("Your stake counts what has aged: new earnings join it about two epochs after they are paid, so mining usually runs a little past the goal.")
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
