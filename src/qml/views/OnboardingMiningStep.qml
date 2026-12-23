import QtQuick
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls

import "../controls"
import "powDefaults.js" as PowDefaults

// Step 4: mining, which on this chain is how a fresh node funds itself. The
// node reads its whole pow section once, when its PoW service starts, so this
// is the last moment before the first start when any of it can be set without
// a restart — which is the only reason it is in the wizard at all.
ColumnLayout {
    id: root

    property var accounts: []
    property var powSection: ({})
    // The targets the config lists. The module reports a missing list and an
    // empty one alike; this step only sees a config generated moments earlier,
    // which lists none.
    readonly property var fileTargets:
        (powSection && powSection.auto_claim_targets) ? powSection.auto_claim_targets : []
    // With none listed the node pays its own default, so that is what the
    // step starts from.
    readonly property var nodeDefaultTargets: PowDefaults.nodeDefaultTargets(root.accounts)
    property bool busy: false
    property string errorMessage: ""
    readonly property bool configureMining: true
    readonly property bool autoClaimOn: true
    // One account, no cap: every ticket mining finds is paid into it (#116).
    // Moving funds to other keys is a transfer.
    property string payee: ""
    readonly property string defaultPayee: {
        const targets = root.fileTargets.length > 0 ? root.fileTargets : root.nodeDefaultTargets
        if (targets.length > 0) return String(targets[0].public_key || "")
        return root.accounts && root.accounts.length > 0 ? root.accounts[0].address : ""
    }
    readonly property string chosenPayee: root.payee.length > 0 ? root.payee : root.defaultPayee
    readonly property bool needsTarget: root.chosenPayee.length === 0
    readonly property bool valid: powForm.valid && !root.needsTarget

    signal submitted(string configJson)

    function submit() {
        var cfg = JSON.parse(powForm.configJson())
        cfg.auto_claim_targets = root.chosenPayee.length > 0
            ? [{ public_key: root.chosenPayee, threshold: "18446744073709551615" }] : []
        root.submitted(JSON.stringify(cfg))
    }

    function reset() {
        root.payee = ""
    }

    spacing: Theme.spacing.medium

    LogosText {
        text: qsTr("Mine for stake")
        color: Theme.palette.text
        font.pixelSize: OnboardingText.stepHeading
        font.weight: Theme.typography.weightBold
    }

    LogosText {
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        text: qsTr("A node needs stake before it can propose blocks. Your node can earn that "
                   + "stake itself by mining in the background — no faucet, no manual "
                   + "funding.")
        color: Theme.palette.textSecondary
        font.pixelSize: Theme.typography.secondaryText
        wrapMode: Text.WordWrap
    }

    LogosFrame {
        Layout.fillWidth: true
        padding: Theme.spacing.large
        backgroundColor: Theme.palette.surfaceRaised
        borderColor: "transparent"
        radius: Theme.spacing.radiusLarge

        contentItem: ColumnLayout {
            spacing: Theme.spacing.small

            LogosText {
                text: qsTr("Pays into")
                color: Theme.palette.text
                font.pixelSize: Theme.typography.primaryText
                font.weight: Theme.typography.weightMedium
            }

            AccountComboBox {
                objectName: "onboardingPayee"
                Layout.fillWidth: true
                enabled: !root.busy
                model: root.accounts
                address: root.chosenPayee
                onPicked: function(address) { root.payee = address }
                displayText: currentIndex >= 0 ? currentText : qsTr("Pick an account")
            }

            LogosText {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                text: qsTr("Every ticket mining finds is paid into this account automatically. "
                           + "On the node's Mining tab you start mining and choose when it runs "
                           + "and when it stops. To fund other keys, transfer from this account.")
                color: Theme.palette.textSecondary
                font.pixelSize: Theme.typography.secondaryText
                wrapMode: Text.WordWrap
            }
        }
    }

    LogosScrollView {
        id: powScroll
        Layout.fillWidth: true
        Layout.fillHeight: true

        PowConfigView {
            id: powForm
            objectName: "miningPowForm"
            width: powScroll.availableWidth
            embedded: true
            accounts: root.accounts
            busy: root.busy
        }
    }

    LogosText {
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        text: qsTr("These are defaults. You can change where earnings go later on the "
                   + "Mining tab.")
        color: Theme.palette.textTertiary
        font.pixelSize: Theme.typography.secondaryText
        wrapMode: Text.WordWrap
    }

    LogosNotice {
        objectName: "miningErrorNotice"
        Layout.fillWidth: true
        shown: root.errorMessage.length > 0
        severity: LogosNotice.Error
        title: qsTr("Could not save the mining settings")
        message: root.errorMessage
        actions: [
            LogosCopyButton { value: root.errorMessage }
        ]
    }

    Item { Layout.fillHeight: true }
}
