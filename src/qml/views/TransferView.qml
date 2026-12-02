import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls
import Logos.Icons

import "../controls"
import "../Units.js" as Units

// Transfer funds panel. Extracted from the former WalletView.
ColumnLayout {
    id: root

    // Rows, not the remoted model: the replica lands count-first, and a combo's
    // currentValue reads at currentIndex — so a quick Send could transfer from
    // an empty key. A QVariantList lands whole.
    required property var accountRows
    // Lepta by lowercase address without 0x. The rows aren't rebuilt when a balance
    // moves (that would reset the picker), so balances are read from here.
    property var accountBalances: ({})
    function balanceOf(address) {
        const key = String(address || "").toLowerCase().replace(/^0x/, "")
        const v = root.accountBalances ? root.accountBalances[key] : undefined
        return v !== undefined && v !== null ? String(v) : ""
    }

    property bool nodeRunning: false
    // Running AND caught up: nodeOffReason is empty only then. A node still catching
    // up reports zero balances and may put a transaction on a branch that loses (the
    // 12-01 deposit), so the whole form waits for this.
    readonly property bool nodeReady: nodeRunning && nodeOffReason.length === 0
    // Why the node cannot answer, or empty when it can.
    property string nodeOffReason: ""
    // A LogosNotice.Severity for the banner above.
    property int nodeOffSeverity: LogosNotice.Info

    signal transferRequested(string fromKeyHex, string toKeyHex, string amount)
    // For reading the From account's notes (how much one transfer can carry).
    property var backend: null

    // What the LEZ wallet answered to lez.deposit_target: account_id, deposit_code,
    // channel_id, … ; null until it answers.
    // "", "checking", "ok", "missing", or "error"

    // --- Recipient from another app ---
    // Any app that can name a Logos Blockchain address provides
    // blockchain.receive_address (a contacts app, a chat, another wallet); Basecamp
    // shows the person every app that can answer, as with Keystore and Keycard for
    // evm.accounts.manage. "unavailable" also covers "not allowed", by design.
    property string toNote: ""

    // A recipient picked from your accounts or another app shows in the field as
    // "Name · 8552fc20…87c02a", read-only, with a round x to clear it (the LEZ
    // wallet's pattern); the full key is kept here. A typed key is used as typed.
    property string pickedAddress: ""
    readonly property string typedKey: String(transferToField.text || "").trim().toLowerCase().replace(/^0x/, "")
    readonly property string recipientKey: root.pickedAddress.length > 0 ? root.pickedAddress : root.typedKey
    readonly property bool recipientValid: /^[0-9a-f]{64}$/.test(root.recipientKey)
    function pickRecipient(address, name) {
        root.pickedAddress = String(address).toLowerCase()
        transferToField.text = (name ? name + "  ·  " : "") + root.shortKey(root.pickedAddress)
        transferToField.readOnly = true
        root.toNote = ""
    }
    function clearRecipient() {
        root.pickedAddress = ""
        transferToField.readOnly = false
        transferToField.text = ""
        root.toNote = ""
    }
    function chooseRecipientFromApp() {
        root.toNote = ""
        if (typeof logos === "undefined" || !logos.request) {
            root.toNote = qsTr("This Basecamp can't ask other apps (no intents).")
            return
        }
        logos.request("blockchain.receive_address", {}, function (res) {
            const address = res && res.ok && res.data ? String(res.data.address || "").replace(/^0x/, "") : ""
            if (/^[0-9a-fA-F]{64}$/.test(address)) {
                root.pickRecipient(address, res.data.label ? String(res.data.label) : "")
            } else if (res && res.ok) {
                root.toNote = qsTr("That app didn't return a Logos Blockchain address.")
            } else if (res && res.error === "unavailable") {
                root.toNote = qsTr("No installed app can share a Logos Blockchain address yet. Paste the key, or pick one of your accounts.")
            } else if (res && res.error !== "cancelled") {
                root.toNote = qsTr("The other app didn't answer (%1).").arg(res ? res.error : "")
            }
        })
    }

    // The account to send from, as picked; nothing until the user picks.
    property string fromAddress: ""
    signal copyToClipboard(string text)

    // The selected source's balance, for the availability check below. Reading
    // the row rather than currentValue: currentValue is the address.
    readonly property var fromRow:
        transferFromCombo.currentIndex >= 0
        && transferFromCombo.currentIndex < accountRows.length
            ? accountRows[transferFromCombo.currentIndex] : null
    // An account missing from the balance map holds nothing: show 0, not a blank.
    readonly property string fromBalance: fromRow ? (root.balanceOf(fromRow.address) || "0") : ""

    readonly property string amountLepta:
        Units.toLepta(Units.normalizeInput(transferAmountField.text))
    // NaN when either side is not a figure — an unfetched balance cannot say
    // anything about affordability, so it must not read as "insufficient".
    readonly property bool overBalance:
        Units.compareLepta(amountLepta, fromBalance) > 0

    property string resultHash: ""
    property string resultError: ""

    function shortKey(key) {
        return key.length > 16 ? key.slice(0, 8) + "…" + key.slice(-6) : key
    }

    function setTransferHash(hash) {
        noteLimit.refresh()
        root.resultHash = hash
        root.resultError = ""
    }

    function setTransferError(message) {
        root.resultError = message
        root.resultHash = ""
    }

    spacing: Theme.spacing.large
    // Fill the wallet stack explicitly: the form below doesn't fill, so this layout
    // wouldn't either, and the stack would then shrink it to 560 at the left edge.
    Layout.fillWidth: true
    Layout.fillHeight: true
    Layout.minimumWidth: 0

    NodeOffNotice {
        reason: root.nodeOffReason
        reasonSeverity: root.nodeOffSeverity
    }

    // The LEZ wallet's Send pattern: From, To and Amount each on its own panel. Centred
    // and capped so the form doesn't stretch across a wide window.
    ColumnLayout {
        // At most 560 wide and centred. fillWidth must be off explicitly: a nested
        // layout fills by default when its children do, and a filling item is laid
        // out across the whole column (or from its left edge when capped).
        Layout.fillWidth: false
        Layout.minimumWidth: 0
        Layout.preferredWidth: Math.min(560, root.width)
        Layout.maximumWidth: 560
        Layout.alignment: Qt.AlignHCenter
        spacing: Theme.spacing.medium
        // Greyed and inert until the node can answer; the notice above says why.
        enabled: root.nodeReady
        opacity: root.nodeReady ? 1 : 0.4

        FieldBlock {
        label: qsTr("From")
        labelPixelSize: Theme.typography.primaryText

        AccountComboBox {
            id: transferFromCombo
            objectName: "transferFromCombo"
            Layout.fillWidth: true
            implicitHeight: 40
            background: Rectangle {
                radius: Theme.spacing.radiusSmall
                color: Theme.palette.backgroundInset
                border.width: 1
                border.color: transferFromCombo.activeFocus
                              ? Theme.palette.overlayOrange
                              : "transparent"
            }
            model: root.accountRows
            address: root.fromAddress
            onPicked: function(address) { root.fromAddress = address }
            placeholderText: qsTr("From account")
            editable: false

            delegate: LogosItemDelegate {
                required property var modelData
                required property int index
                width: transferFromCombo.width
                implicitHeight: Math.max(
                    36, implicitContentHeight + topPadding + bottomPadding)
                highlighted: transferFromCombo.highlightedIndex === index
                // A shortened key, so the balance on the right always has room;
                // an account with nothing reads 0 rather than blank.
                contentItem: AccountSummary {
                    keyName: modelData.name || ""
                    roleLabel: modelData.roleLabel || ""
                    address: root.shortKey(modelData.address || "")
                    balance: root.nodeReady ? (root.balanceOf(modelData.address) || "0") : ""
                    balanceColor: Theme.palette.primary
                }
            }
        }

        }

        FieldBlock {
        label: qsTr("To")
        labelPixelSize: Theme.typography.primaryText

        // A key pasted in, one of your own accounts, or one another app hands over.
        // Own accounts are picked here, not through the intent: an app asking for an
        // intent it provides itself skips the chooser, so other apps would never show.
        GridLayout {
            id: toRow
            Layout.fillWidth: true
            columns: width < 420 ? 1 : 3
            columnSpacing: Theme.spacing.small
            rowSpacing: Theme.spacing.small

            LogosTextField {
                id: transferToField
                objectName: "transferTo"
                Layout.fillWidth: true
                placeholderText: qsTr("Recipient key, 64 hex characters")
                rightPadding: clearTo.visible ? clearTo.width + 16 : 12
                onTextChanged: if (text.length === 0) root.toNote = ""
                Component.onCompleted: if (backgroundItem) backgroundItem.color = Theme.palette.backgroundInset

                // The round x: back to an empty field you can type in.
                Rectangle {
                    id: clearTo
                    objectName: "transferToClear"
                    visible: transferToField.text.length > 0
                    anchors.right: parent.right
                    anchors.rightMargin: 10
                    anchors.verticalCenter: parent.verticalCenter
                    width: 20; height: 20; radius: 10
                    color: clearHover.hovered ? Theme.palette.backgroundButton : Theme.palette.backgroundTertiary
                    LogosIcon {
                        anchors.centerIn: parent
                        width: 10; height: 10
                        source: LogosIcons.close
                        color: Theme.palette.text
                    }
                    HoverHandler { id: clearHover; cursorShape: Qt.PointingHandCursor }
                    TapHandler { onTapped: root.clearRecipient() }
                }
            }
            LogosButton {
                objectName: "transferToMyAccounts"
                Layout.fillWidth: toRow.columns === 1
                text: qsTr("My accounts")
                enabled: root.accountRows.length > 1
                onClicked: ownAccountsPopup.open()
            }
            LogosButton {
                objectName: "transferToOtherApp"
                Layout.fillWidth: toRow.columns === 1
                text: qsTr("Other app")
                onClicked: root.chooseRecipientFromApp()
            }
        }

        LogosText {
            Layout.fillWidth: true
            visible: root.pickedAddress.length === 0 && root.typedKey.length > 0 && !root.recipientValid
            wrapMode: Text.WordWrap
            font.pixelSize: Theme.typography.secondaryText
            color: Theme.palette.error
            text: qsTr("A recipient key is 64 hex characters.")
        }

        LogosText {
            Layout.fillWidth: true
            visible: root.toNote.length > 0
            wrapMode: Text.WordWrap
            font.pixelSize: Theme.typography.secondaryText
            color: Theme.palette.textSecondary
            text: root.toNote
        }

        // Your other accounts, without the one sending.
        Popup {
            id: ownAccountsPopup
            parent: toRow
            y: toRow.height + 4
            width: toRow.width
            padding: 4
            background: Rectangle {
                radius: 6
                color: Theme.palette.backgroundSecondary
                border.color: Theme.palette.border
            }
            contentItem: ListView {
                implicitHeight: Math.min(contentHeight, 300)
                clip: true
                model: root.accountRows
                delegate: LogosItemDelegate {
                    required property var modelData
                    readonly property bool isSender: String(modelData.address || "") === String(transferFromCombo.currentValue || "")
                    width: ListView.view.width
                    visible: !isSender
                    height: isSender ? 0 : Math.max(36, implicitContentHeight + topPadding + bottomPadding)
                    contentItem: AccountSummary {
                        keyName: modelData.name || ""
                        roleLabel: modelData.roleLabel || ""
                        address: root.shortKey(modelData.address || "")
                        balance: root.balanceOf(modelData.address) || "0"
                        balanceColor: Theme.palette.primary
                    }
                    onClicked: {
                        root.pickRecipient(String(modelData.address || ""), modelData.name || modelData.roleLabel || "")
                        ownAccountsPopup.close()
                    }
                }
            }
        }

        }

        FieldBlock {
        label: qsTr("Amount")
        labelPixelSize: Theme.typography.primaryText

        LogosTextField {
            id: transferAmountField
            objectName: "transferAmount"
            Layout.fillWidth: true
            rightPadding: unitLabel.width + 24
            placeholderText: "0" + Qt.locale().decimalPoint + "00"
            validator: RegularExpressionValidator {
                regularExpression: Units.inputRegExp(Qt.locale())
            }
            Component.onCompleted: if (backgroundItem) backgroundItem.color = Theme.palette.backgroundInset

            LogosText {
                id: unitLabel
                anchors.right: parent.right
                anchors.rightMargin: 12
                anchors.verticalCenter: parent.verticalCenter
                text: Units.SYMBOL
                font.pixelSize: Theme.typography.secondaryText
                color: Theme.palette.text
            }
        }

        LogosText {
            Layout.fillWidth: true
            visible: root.nodeReady && Units.format(root.fromBalance).length > 0
            textFormat: Text.StyledText
            text: qsTr("<font color=\"%1\">%2</font> available")
                  .arg(Theme.palette.primary).arg(Units.format(root.fromBalance))
            font.pixelSize: Theme.typography.secondaryText
            color: Theme.palette.textSecondary
        }

        LogosText {
            Layout.fillWidth: true
            visible: root.overBalance
            text: qsTr("More than this account holds.")
            font.pixelSize: Theme.typography.secondaryText
            color: Theme.palette.error
            wrapMode: Text.WordWrap
        }

        NoteLimit {
            id: noteLimit
            Layout.fillWidth: true
            backend: root.backend
            address: String(transferFromCombo.currentValue || "")
            amountLepta: root.amountLepta
            enabled_: root.nodeReady
        }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spacing.small

            LogosButton {
                id: transferButton
                objectName: "transferSend"
                Layout.fillWidth: true
                variant: LogosButton.Variant.Primary
                Layout.alignment: Qt.AlignTop
                text: qsTr("Send")
                // A transfer needs a node to build and submit it. Without one
                // the form would take the details and fail at the module.
                enabled: root.nodeReady
                         && String(transferFromCombo.currentValue || "").trim().length > 0
                         && root.recipientValid
                         && root.amountLepta.length > 0
                         && !root.overBalance
                         && !noteLimit.overLimit
                // Canonical tokens; the backend scales it to lepta.
                onClicked: root.transferRequested(
                    String(transferFromCombo.currentValue || "").trim(),
                    root.recipientKey,
                    Units.normalizeInput(transferAmountField.text))
            }

        }

        LogosNotice {
            id: resultNotice
            Layout.fillWidth: true
            Layout.topMargin: Theme.spacing.medium

            readonly property bool sent: root.resultHash.length > 0

            // The hash sits in the actions row with its copy button beside it, so
            // the notice's own message line is hidden when there is no message.
            Binding {
                target: resultNotice.messageItem
                property: "visible"
                value: resultNotice.message.length > 0
            }

            severity: sent ? LogosNotice.Success : LogosNotice.Error
            title: sent ? qsTr("Transaction sent") : qsTr("Transfer failed")
            message: sent ? "" : root.resultError
            shown: sent || root.resultError.length > 0
            closable: false

            actions: [
                Row {
                    visible: root.resultHash.length > 0
                    spacing: Theme.spacing.small
                    LogosSelectableText {
                        anchors.verticalCenter: parent.verticalCenter
                        // Room for the copy button and the notice's icon and padding.
                        width: Math.min(implicitWidth, Math.max(0, resultNotice.width - 120))
                        text: root.resultHash
                        wrapMode: TextEdit.WrapAnywhere
                        color: Theme.palette.textSecondary
                        font.pixelSize: Theme.typography.secondaryText
                    }
                    LogosCopyButton {
                        anchors.verticalCenter: parent.verticalCenter
                        value: root.resultHash
                    }
                }
            ]
        }
    }

    // Fills the width as well: a layout is only as wide as its widest visible child
    // allows, and with the notice hidden the 560 form alone would cap this view.
    Item { Layout.fillHeight: true; Layout.fillWidth: true }

    component FieldLabel: LogosText {
        Layout.fillWidth: true
        font.pixelSize: Theme.typography.secondaryText
        color: Theme.palette.textSecondary
    }
}
