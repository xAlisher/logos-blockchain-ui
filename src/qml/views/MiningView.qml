pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls
import Logos.Layouts

import "../controls"
import "../Units.js" as Units
import "infoContent.js" as InfoContent

// Proof-of-Work mining and claiming.
//
// The counts here are the only place an operator can see whether claiming is
// working, because auto-claim runs unattended and reports its failures to the
// node log, which the app does not surface. Three measured figures carry that:
// tickets Ready to claim with how soon they expire, claims Awaiting payout, and
// Mining Rewards once they settle. Tickets climbing while the other two stay at
// zero is the symptom — stated by the numbers rather than by a verdict.
ColumnLayout {
    id: root

    // --- Public API ---

    property bool nodeRunning: false
    // Claims sent from here that have not been seen on chain yet. Auto-claim
    // does not pass through the app, so this counts only manual claims — it is
    // added to pendingCount rather than shown alone, which is what makes the
    // figure mean the same thing in both modes.
    property int submittedCount: 0
    property string powRewardsLepta: ""
    property int claimableTickets: 0
    property int soonestExpirySlots: -1
    property int soonestExpiryCount: 0
    property bool claimableLoaded: false
    property string claimableError: ""
    property var accounts: []

    property bool claimBusy: false
    property bool claimSuccess: false
    property string claimMessage: ""

    // ---- PoW runtime state ----
    property bool miningActive: false
    // The node's PoW service answers nothing until the chain is online, so
    // neither mining nor auto-claim can be read or changed before then.
    property bool chainOnline: false
    property bool powStatusKnown: false
    property bool powRewardsEnabled: false
    property bool autoClaimArmed: false
    // Rows of { address, thresholdLepta, balanceLepta, balanceKnown, reached,
    // noCap }.
    property var claimTargets: []
    property var accountBalances: ({})
    signal claimRequested(string addressHex)
    // MiningController (#116): whether mining should run, and the plan behind it.
    property var controller: null
    // The Total stake card, as on the Node tab.
    property int stakeNoteCount: 0
    property var stakeAddresses: []
    signal autoClaimTargetsSaveRequested(var targets)
    // An auto-claim target with no cap: every ticket is paid while mining runs.
    readonly property string noCapThreshold: "18446744073709551615"

    // The page reports back on a save of the plan's account.
    function autoClaimSetupFailed(message) {
        miningPlan.payeeBusy = false
        miningPlan.payeeError = message
    }
    function autoClaimSetupFinished() {
        miningPlan.payeeSaved()
    }
    // ---- Claim history ----
    // Remoted ClaimsModel scoped to mining. Null until the replica resolves.
    property var claimsModel: null
    // get_time_info payload; only slot_duration_ms and genesis_time_unix_ms are
    // read, to turn a claim's slot into a date.
    property string timeInfoJson: ""
    property int pendingCount: 0
    // Why the node cannot answer, or empty when it can.
    property string nodeOffReason: ""
    // A LogosNotice.Severity for the banner above.
    property int nodeOffSeverity: LogosNotice.Info

    signal historyPendingOnlyChanged(bool pendingOnly)
    signal openInExplorerRequested(string id)

    spacing: Theme.spacing.medium

    QtObject {
        id: d

        function safeParse(text) {
            try { return text && text.length > 0 ? JSON.parse(text) : null }
            catch (e) { return null }
        }
        readonly property var timeInfo: safeParse(root.timeInfoJson)
        // Two numbers, not the payload: a delegate should not re-parse this
        // JSON once per visible row for a value identical on every row.
        readonly property real slotDurationMs:
            (timeInfo && timeInfo.slot_duration_ms) ? Number(timeInfo.slot_duration_ms) : 0
        readonly property real genesisTimeMs:
            (timeInfo && timeInfo.genesis_time_unix_ms) ? Number(timeInfo.genesis_time_unix_ms) : 0
        readonly property string expiryCaption: {
            if (!root.claimableLoaded || root.soonestExpirySlots < 0)
                return ""
            return qsTr("%1 expiring in %2 slots")
                       .arg(root.soonestExpiryCount)
                       .arg(root.soonestExpirySlots)
        }

        readonly property string stakeCaption: {
            if (!root.controller || root.controller.stakeLepta.length === 0)
                return ""
            if (root.stakeNoteCount === 0)
                return qsTr("Nothing has aged yet")
            const parts = [qsTr("%n note(s)", "", root.stakeNoteCount)]
            if (root.stakeAddresses.length > 1)
                parts.push(qsTr("%n key(s)", "", root.stakeAddresses.length))
            return parts.join(" · ")
        }

        readonly property string payNowAddress: root.controller
            ? (root.controller.payeeAddress.length > 0 ? root.controller.payeeAddress : root.controller.defaultPayeeAddress)
            : ""

        readonly property string awaitingPayoutCaption: {
            if (root.submittedCount > 0 && root.pendingCount > 0)
                return qsTr("%1 sent · %2 settling")
                           .arg(root.submittedCount).arg(root.pendingCount)
            if (root.pendingCount > 0)
                return qsTr("%n settling", "", root.pendingCount)
            if (root.submittedCount > 0)
                return qsTr("%n sent, not seen yet", "", root.submittedCount)
            return ""
        }
    }

    NodeOffNotice {
        reason: root.nodeOffReason
        reasonSeverity: root.nodeOffSeverity
    }

    // ---- Header ----
    // The line beside the title goes under it when there is no room;
    // the info button stays on the first line.
    LogosItemLayout {
        Layout.fillWidth: true

        LogosText {
            text: qsTr("Stats")
            font.pixelSize: Theme.typography.subtitleText
            font.weight: Theme.typography.weightMedium
        }

        trailing: LogosInfoButton {
            title: qsTr("Mining")
            dialogContentItem: InfoSections { info: InfoContent.miningOverview }
        }
    }

    // ---- Counters ----
    // As many across as fit; one under another on a phone.
    LogosCardGrid {
        id: statsGrid
        Layout.fillWidth: true
        Layout.topMargin: Theme.spacing.small
        spacing: Theme.spacing.medium
        maximumColumns: 5
        maximumWidth: Number.POSITIVE_INFINITY
        // Room for the longest label beside a touch-size info button.
        minimumCellWidth: 230

        LogosStatCard {
            objectName: "miningStateCard"
            label: qsTr("Mining")
            value: root.controller ? root.controller.cardValue : "—"
            valueColor: root.controller && root.controller.miningActive ? Theme.palette.success : Theme.palette.text
            caption: root.controller ? root.controller.cardCaption : ""
        }

        LogosStatCard {
            objectName: "miningStakeCard"
            label: qsTr("Total stake (%1)").arg(Units.SYMBOL)
            value: root.controller && root.controller.stakeLepta.length > 0
                   ? Units.formatPlain(root.controller.stakeLepta) : qsTr("—")
            valueFontSizeMode: Text.HorizontalFit
            caption: d.stakeCaption
            labelTrailing: [
                LogosInfoButton {
                    title: qsTr("Total stake")
                    dialogContentItem: InfoSections { info: InfoContent.stake }
                }
            ]
        }

        LogosStatCard {
            objectName: "claimableTicketsCard"
            label: qsTr("Tickets ready to claim")
            value: root.claimableLoaded ? String(root.claimableTickets) : "—"
            flashOnChange: root.visible
            caption: d.expiryCaption
            labelTrailing: [
                LogosInfoButton {
                    title: qsTr("Tickets ready to claim")
                    dialogContentItem: InfoSections { info: InfoContent.claimableTickets }
                }
            ]
        }

        LogosStatCard {
            objectName: "awaitingPayoutCard"
            label: qsTr("Tickets awaiting payout")
            value: String(root.submittedCount + root.pendingCount)
            caption: d.awaitingPayoutCaption
            flashOnChange: root.visible
            labelTrailing: [
                LogosInfoButton {
                    title: qsTr("Tickets awaiting payout")
                    dialogContentItem: InfoSections { info: InfoContent.awaitingPayout }
                }
            ]
        }

        LogosStatCard {
            objectName: "miningRewardsCard"
            label: qsTr("Mining Rewards (%1)").arg(Units.SYMBOL)
            value: root.powRewardsLepta.length > 0
                   ? Units.compactPlain(root.powRewardsLepta) : Units.compactPlain("0")
            flashOnChange: root.visible
            labelTrailing: [
                LogosInfoButton {
                    title: qsTr("Mining Rewards")
                    dialogContentItem: InfoSections { info: InfoContent.miningRewards }
                }
            ]
        }
    }

    // The poll's own failure, with room to be read.
    LogosNotice {
        Layout.fillWidth: true
        objectName: "claimableErrorNotice"
        shown: root.claimableError.length > 0
        severity: LogosNotice.Warning
        title: qsTr("Can't read claimable tickets")
        message: root.claimableError
    }

    // Tickets ready and nothing paying them: every one of them expires.
    LogosNotice {
        Layout.fillWidth: true
        objectName: "unpaidTicketsNotice"
        shown: root.powStatusKnown && !root.autoClaimArmed && root.claimableTickets > 0
        severity: LogosNotice.Warning
        title: qsTr("%n ticket(s) not being paid", "", root.claimableTickets)
        message: (d.expiryCaption.length > 0 ? d.expiryCaption + ". " : "")
                 + qsTr("Unpaid tickets expire. Pay them now, or keep paying from the plan below.")
        actions: [
            LogosButton {
                objectName: "payTicketsNow"
                text: root.claimBusy ? qsTr("Paying…") : qsTr("Pay them now")
                enabled: root.nodeRunning && !root.claimBusy && d.payNowAddress.length > 0
                onClicked: root.claimRequested(d.payNowAddress)
            }
        ]
    }

    LogosSelectableText {
        objectName: "payNowResultText"
        Layout.fillWidth: true
        wrapMode: TextEdit.Wrap
        visible: root.claimMessage.length > 0
        text: root.claimMessage
        font.pixelSize: Theme.typography.secondaryText
        color: root.claimSuccess ? Theme.palette.success : Theme.palette.error
    }

    LogosNotice {
        Layout.fillWidth: true
        objectName: "powRewardsDisabledNotice"
        shown: root.powStatusKnown && !root.powRewardsEnabled
        severity: LogosNotice.Info
        title: qsTr("This chain pays no mining rewards")
        message: qsTr("The node reports PoW rewards as disabled for this deployment, so "
                      + "mining here produces nothing to claim.")
    }

    // ---- Plan ----
    MiningPlanPanel {
        id: miningPlan
        objectName: "miningPlan"
        Layout.fillWidth: true
        controller: root.controller
        nodeRunning: root.nodeRunning
        accounts: root.accounts
        accountBalances: root.accountBalances
        // One account, no cap. Read when the node starts.
        onPayeeSaveRequested: function(address) {
            root.autoClaimTargetsSaveRequested([{ public_key: address, threshold: root.noCapThreshold }])
        }
        // Same accounts, every cap lifted.
        onKeepPayingRequested: root.autoClaimTargetsSaveRequested(root.claimTargets.map(function(target) {
            return { public_key: target.address, threshold: root.noCapThreshold }
        }))
    }

    // ---- Claim history ----
    RowLayout {
        Layout.fillWidth: true
        Layout.topMargin: Theme.spacing.small
        spacing: Theme.spacing.medium

        LogosText {
            text: qsTr("History")
            font.pixelSize: Theme.typography.subtitleText
            font.weight: Theme.typography.weightMedium
        }
        Item { Layout.fillWidth: true }

        LogosCheckbox {
            id: pendingOnlyCheck
            Layout.alignment: Qt.AlignVCenter
            visible: root.pendingCount > 0 || checked
            text: qsTr("Show only pending")
            font.pixelSize: Theme.typography.secondaryText
            onToggled: root.historyPendingOnlyChanged(checked)
        }

        LogosText {
            visible: claimsList.count > 0
            text: qsTr("%n claim(s)", "", claimsList.count)
            color: Theme.palette.textTertiary
            font.pixelSize: Theme.typography.secondaryText
        }
    }

    LogosText {
        Layout.fillWidth: true
        wrapMode: Text.WordWrap
        visible: claimsList.count === 0
        text: root.claimsModel === null
              ? qsTr("Loading…")
              : pendingOnlyCheck.checked
                ? qsTr("Nothing pending — every claim has reached finality.")
                : qsTr("No claims recorded yet. Rewards appear here once a claim settles.")
        color: Theme.palette.textSecondary
        font.pixelSize: Theme.typography.secondaryText
    }

    // Takes the height the list would, so the page stays at the top.
    Item {
        Layout.fillHeight: true
        visible: !claimsList.visible
    }

    ListView {
        id: claimsList
        Layout.fillWidth: true
        Layout.fillHeight: true
        Layout.minimumHeight: 120
        visible: count > 0
        clip: true
        spacing: Theme.spacing.small
        model: root.claimsModel
        ScrollBar.vertical: LogosScrollBar { policy: ScrollBar.AsNeeded }

        delegate: ClaimDelegate {
            slotDurationMs: d.slotDurationMs
            genesisTimeMs: d.genesisTimeMs
            onOpenInExplorerRequested: (id) => root.openInExplorerRequested(id)
        }
    }
}
