import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls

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
    // The review dialog follows `reviewing`; opened and closed here rather than bound,
    // since closing a popup (Esc, a click outside) would break a binding on visible.
    onReviewingChanged: {
        if (root.reviewing && root.toLez && root.lezTarget !== null)
            bridgeReviewDialog.open()
        else
            bridgeReviewDialog.close()
    }
    // Why the node cannot answer, or empty when it can.
    property string nodeOffReason: ""
    // A LogosNotice.Severity for the banner above.
    property int nodeOffSeverity: LogosNotice.Info

    signal transferRequested(string fromKeyHex, string toKeyHex, string amount)

    // --- Bridge to LEZ ---
    // The backend replica, for the deposit and the channel check, and this build's
    // LEZ channel preset (metadata lez_channel_id), to compare with the wallet's.
    property var backend: null
    property string lezChannelPreset: ""
    readonly property bool toLez: toTabs.currentIndex === 1
    // What the LEZ wallet answered to lez.deposit_target: account_id, deposit_code,
    // channel_id, … ; null until it answers.
    property var lezTarget: null
    property string lezNote: ""
    // "", "checking", "ok", "missing", or "error"
    property string channelCheck: ""
    property string channelCheckDetail: ""
    property bool reviewing: false
    property bool bridging: false
    readonly property string lezChannel: lezTarget ? String(lezTarget.channel_id || "").toLowerCase() : ""
    readonly property bool channelDiffersFromPreset: lezChannel.length > 0
        && lezChannelPreset.length > 0 && lezChannel !== lezChannelPreset.toLowerCase()

    function chooseLezAccount() {
        root.lezNote = ""
        if (typeof logos === "undefined" || !logos.request) {
            root.lezNote = qsTr("This Basecamp can't ask other apps (no intents).")
            return
        }
        logos.request("lez.deposit_target", {}, function (res) {
            const data = res && res.ok ? res.data : null
            if (data && /^[1-9A-HJ-NP-Za-km-z]+$/.test(String(data.deposit_code || ""))
                    && /^[0-9a-fA-F]{64}$/.test(String(data.channel_id || ""))) {
                root.lezTarget = data
                root.reviewing = false
                root.checkChannel(String(data.channel_id))
            } else if (res && !res.ok && res.error === "unavailable") {
                root.lezNote = qsTr("No LEZ wallet is installed to choose an account. Install LEZ Wallet from Package Manager, then try again.")
            } else if (res && !res.ok && res.error === "cancelled") {
                root.lezNote = qsTr("Cancelled in the LEZ wallet.")
            } else {
                root.lezNote = qsTr("The LEZ wallet didn't return an account. %1").arg(res && res.error ? res.error : "")
            }
        })
    }

    // --- Recipient from another app ---
    // Any app that can name a Logos Blockchain address provides
    // blockchain.receive_address (a contacts app, a chat, another wallet); Basecamp
    // shows the person every app that can answer, as with Keystore and Keycard for
    // evm.accounts.manage. "unavailable" also covers "not allowed", by design.
    property string toNote: ""
    function chooseRecipientFromApp() {
        root.toNote = ""
        if (typeof logos === "undefined" || !logos.request) {
            root.toNote = qsTr("This Basecamp can't ask other apps (no intents).")
            return
        }
        logos.request("blockchain.receive_address", {}, function (res) {
            const address = res && res.ok && res.data ? String(res.data.address || "").replace(/^0x/, "") : ""
            if (/^[0-9a-fA-F]{64}$/.test(address)) {
                transferToField.text = address.toLowerCase()
                const label = res.data.label ? String(res.data.label) : ""
                root.toNote = label.length > 0 ? qsTr("From another app: %1").arg(label) : ""
            } else if (res && res.ok) {
                root.toNote = qsTr("That app didn't return a Logos Blockchain address.")
            } else if (res && res.error === "unavailable") {
                root.toNote = qsTr("No installed app can share a Logos Blockchain address yet. Paste the key, or pick one of your accounts.")
            } else if (res && res.error !== "cancelled") {
                root.toNote = qsTr("The other app didn't answer (%1).").arg(res ? res.error : "")
            }
        })
    }

    // Does the channel exist on the network this node follows? A wallet on another
    // network names a channel this chain has never seen.
    function checkChannel(channelHex) {
        root.channelCheck = ""
        root.channelCheckDetail = ""
        if (!root.backend) return
        root.channelCheck = "checking"
        logos.watch(root.backend.getChannelState(channelHex),
            function (result) {
                if (result.success && result.value && String(result.value) !== "null") {
                    root.channelCheck = "ok"
                } else if (result.success) {
                    root.channelCheck = "missing"
                } else {
                    root.channelCheck = "error"
                    root.channelCheckDetail = String(result.error || "")
                }
            },
            function (error) { root.channelCheck = "error"; root.channelCheckDetail = String(error) })
    }

    // --- Bridging with whole notes ---
    // The amount-based deposit splits a note and deposits the new one in the same
    // tx, and leaders never include that shape (logos-blockchain#4337). So deposit
    // whole notes instead: use a note worth exactly the amount, or make one first
    // with a transfer to yourself and deposit it once it is in a block.
    property string bridgeStep: ""      // what the dialog says while bridging
    property string splitHash: ""       // the transfer that made the exact note
    property int notePolls: 0
    readonly property string bridgeMaxFee: "0.001"   // TestToken; fees run ~0.00001

    function bridgeFail(message) {
        noteWaitTimer.stop()
        root.bridging = false
        root.reviewing = false
        root.bridgeStep = ""
        root.setTransferError(message)
    }

    function bridge() {
        if (!root.backend || !root.lezTarget) return
        root.bridging = true
        root.splitHash = ""
        root.notePolls = 0
        root.bridgeStep = qsTr("Looking for a note of exactly %1…").arg(Units.format(root.amountLepta))
        root.findExactNote(true)
    }

    // Reads the account's notes and deposits one worth exactly the amount. With
    // none, either makes one (first look) or keeps waiting for the split to land.
    function findExactNote(firstLook) {
        const from = String(transferFromCombo.currentValue || "").trim()
        logos.watch(root.backend.getNotes(from, ""),
            function (result) {
                if (!root.bridging) return
                if (!result.success) {
                    root.bridgeFail(String(result.error || qsTr("Couldn't read this account's notes.")))
                    return
                }
                let notes = []
                try { notes = JSON.parse(String(result.value)).notes || [] } catch (e) { notes = [] }
                const exact = notes.find(n => String(n.value) === root.amountLepta)
                if (exact) {
                    root.depositNote(String(exact.id))
                } else if (firstLook) {
                    root.splitExactNote(from)
                } else if (++root.notePolls >= 60) {
                    root.bridgeFail(qsTr("The exact note didn't reach a block within 10 minutes (transfer %1). Nothing was deposited; try again later.").arg(root.splitHash))
                } else {
                    noteWaitTimer.start()
                }
            },
            function (error) { root.bridgeFail(String(error)) })
    }

    // Step 1 of 2: a transfer to yourself that leaves a note of exactly the amount.
    function splitExactNote(from) {
        root.bridgeStep = qsTr("Step 1 of 2: making a note of exactly %1…").arg(Units.format(root.amountLepta))
        logos.watch(root.backend.transferFunds(from, from, Units.normalizeInput(transferAmountField.text)),
            function (result) {
                if (!root.bridging) return
                if (!result.success) {
                    root.bridgeFail(String(result.error || qsTr("Couldn't prepare the exact amount.")))
                    return
                }
                root.splitHash = String(result.value)
                root.bridgeStep = qsTr("Step 1 of 2: waiting for that note to reach a block (usually a minute or two)…")
                noteWaitTimer.start()
            },
            function (error) { root.bridgeFail(String(error)) })
    }

    // Step 2 of 2 (or the only step): deposit the whole note into the channel.
    function depositNote(noteId) {
        const from = String(transferFromCombo.currentValue || "").trim()
        root.bridgeStep = root.splitHash.length > 0 ? qsTr("Step 2 of 2: depositing…") : qsTr("Depositing…")
        logos.watch(root.backend.channelDepositWithNotes(root.lezChannel, [noteId],
                                                         String(root.lezTarget.deposit_code),
                                                         from, [from], root.bridgeMaxFee, ""),
            function (result) {
                root.bridging = false
                root.reviewing = false
                root.bridgeStep = ""
                if (result.success) root.setTransferHash(String(result.value))
                else root.setTransferError(String(result.error || qsTr("The deposit failed.")))
            },
            function (error) { root.bridgeFail(String(error)) })
    }

    Timer {
        id: noteWaitTimer
        interval: 10000
        repeat: false
        onTriggered: if (root.bridging) root.findExactNote(false)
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

    // The LEZ wallet's Send pattern: a pill switcher for where the tokens go, a line
    // on what that means, then From, To and Amount each on its own panel. Centred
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

        PillTabBar {
            id: toTabs
            objectName: "transferToKind"
            Layout.fillWidth: true
            spacing: Theme.spacing.small
            enabled: !root.reviewing && !root.bridging
            onCurrentIndexChanged: { root.reviewing = false; root.resultHash = ""; root.resultError = "" }
            PillTabButton { objectName: "transferToAddress"; text: qsTr("Blockchain account") }
            PillTabButton { objectName: "transferToLez"; text: qsTr("Bridge to LEZ") }
        }

        LogosText {
            objectName: "transferToKindDescription"
            Layout.fillWidth: true
            Layout.bottomMargin: Theme.spacing.medium
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.WordWrap
            color: Theme.palette.textSecondary
            font.pixelSize: Theme.typography.secondaryText
            text: root.toLez
                  ? qsTr("Moves tokens to your LEZ account. They arrive after finality, about 10 hours.")
                  : qsTr("Sends tokens to another Logos Blockchain account. Both keys and the amount are visible on chain.")
        }

        FieldBlock {
        label: qsTr("From")
        labelPixelSize: toTabs.font.pixelSize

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
        labelPixelSize: toTabs.font.pixelSize

        // A key pasted in, one of your own accounts, or one another app hands over.
        // Own accounts are picked here, not through the intent: an app asking for an
        // intent it provides itself skips the chooser, so other apps would never show.
        GridLayout {
            id: toRow
            visible: !root.toLez
            Layout.fillWidth: true
            columns: width < 420 ? 1 : 3
            columnSpacing: Theme.spacing.small
            rowSpacing: Theme.spacing.small

            LogosTextField {
                id: transferToField
                objectName: "transferTo"
                Layout.fillWidth: true
                placeholderText: qsTr("Recipient key, 64 hex characters")
                onTextChanged: if (text.length === 0) root.toNote = ""
                Component.onCompleted: if (backgroundItem) backgroundItem.color = Theme.palette.backgroundInset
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
            visible: !root.toLez && root.toNote.length > 0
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
                        transferToField.text = String(modelData.address || "")
                        root.toNote = ""
                        ownAccountsPopup.close()
                    }
                }
            }
        }

        // Bridge: the LEZ wallet picks the account and answers with its deposit
        // code and channel, so nothing is copied by hand.
        ColumnLayout {
            visible: root.toLez
            Layout.fillWidth: true
            spacing: Theme.spacing.small

            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spacing.small
                LogosText {
                    Layout.fillWidth: true
                    wrapMode: Text.WordWrap
                    font.pixelSize: Theme.typography.secondaryText
                    color: root.lezTarget ? Theme.palette.text : Theme.palette.textSecondary
                    text: root.lezTarget
                          ? String(root.lezTarget.account_id || "")
                          : qsTr("Pick the account in your LEZ wallet. It answers with the account's deposit code and channel.")
                }
                LogosButton {
                    objectName: "chooseLezAccount"
                    text: root.lezTarget ? qsTr("Change") : qsTr("Choose LEZ account")
                    enabled: !root.reviewing && !root.bridging
                    onClicked: root.chooseLezAccount()
                }
            }

            LogosText {
                Layout.fillWidth: true
                visible: text.length > 0
                wrapMode: Text.WordWrap
                font.pixelSize: Theme.typography.secondaryText
                color: Theme.palette.error
                text: root.lezNote
            }

            LogosText {
                Layout.fillWidth: true
                visible: root.lezTarget !== null
                wrapMode: Text.WrapAnywhere
                font.pixelSize: Theme.typography.secondaryText
                color: root.channelCheck === "ok" ? Theme.palette.textSecondary : Theme.palette.error
                text: {
                    const ch = root.lezChannel.slice(0, 8) + "…" + root.lezChannel.slice(-4)
                    if (root.channelCheck === "checking") return qsTr("Checking channel %1 on this network…").arg(ch)
                    if (root.channelCheck === "ok")
                        return qsTr("Channel %1 found on this network.").arg(ch)
                               + (root.channelDiffersFromPreset ? " " + qsTr("(Not this build's LEZ testnet preset; the wallet's sequencer reads it, so it is used.)") : "")
                    if (root.channelCheck === "missing")
                        return qsTr("Channel %1 doesn't exist on the network this node follows. Is the LEZ wallet set to the same network (testnet)?").arg(ch)
                    if (root.channelCheck === "error")
                        return qsTr("Couldn't check channel %1: %2").arg(ch).arg(root.channelCheckDetail)
                    return ""
                }
            }
        }

        }

        FieldBlock {
        label: qsTr("Amount")
        labelPixelSize: toTabs.font.pixelSize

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
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spacing.small

            LogosButton {
                id: reviewBridgeButton
                objectName: "reviewBridge"
                visible: root.toLez && !root.reviewing
                Layout.fillWidth: true
                variant: LogosButton.Variant.Primary
                Layout.alignment: Qt.AlignTop
                text: qsTr("Review bridge")
                // A missing channel is a wrong network: the deposit would go nowhere.
                enabled: root.nodeReady
                         && String(transferFromCombo.currentValue || "").trim().length > 0
                         && root.lezTarget !== null
                         && root.channelCheck !== "missing"
                         && root.amountLepta.length > 0
                         && !root.overBalance
                onClicked: { root.resultHash = ""; root.resultError = ""; root.reviewing = true }
            }

            LogosButton {
                id: transferButton
                objectName: "transferSend"
                visible: !root.toLez
                Layout.fillWidth: true
                variant: LogosButton.Variant.Primary
                Layout.alignment: Qt.AlignTop
                text: qsTr("Send")
                // A transfer needs a node to build and submit it. Without one
                // the form would take the details and fail at the module.
                enabled: root.nodeReady
                         && String(transferFromCombo.currentValue || "").trim().length > 0
                         && transferToField.text.trim().length > 0
                         && root.amountLepta.length > 0
                         && !root.overBalance
                // Canonical tokens; the backend scales it to lepta.
                onClicked: root.transferRequested(
                    String(transferFromCombo.currentValue || "").trim(),
                    transferToField.text.trim(),
                    Units.normalizeInput(transferAmountField.text))
            }

        }

        // The review is a modal: on a short window the inline panel ran off the
        // bottom with no way to scroll to Confirm.
        LogosDialog {
            id: bridgeReviewDialog
            objectName: "bridgeReview"
            readonly property Item hostOverlay: Overlay.overlay
            parent: hostOverlay
            anchors.centerIn: parent
            onClosed: if (!root.bridging) root.reviewing = false
            title: qsTr("Bridge to LEZ")
            modal: true
            closePolicy: root.bridging ? Popup.NoAutoClose
                                       : Popup.CloseOnEscape | Popup.CloseOnPressOutside
            width: hostOverlay ? Math.min(560, hostOverlay.width - 2 * Theme.spacing.xxlarge) : 560
            readonly property real maxHeight:
                hostOverlay ? hostOverlay.height - 2 * Theme.spacing.xxlarge : 600
            height: Math.min(implicitHeight, maxHeight)

            contentItem: Flickable {
                implicitHeight: reviewColumn.implicitHeight
                contentHeight: reviewColumn.implicitHeight
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                ColumnLayout {
                    id: reviewColumn
                    width: parent.width
                    spacing: Theme.spacing.small

                    Repeater {
                        model: root.lezTarget ? [
                            [qsTr("From"), String(transferFromCombo.currentValue || "")],
                            [qsTr("Amount"), Units.normalizeInput(transferAmountField.text) + " " + Units.SYMBOL],
                            [qsTr("To LEZ account"), String(root.lezTarget.account_id || "")],
                            [qsTr("Deposit code"), String(root.lezTarget.deposit_code || "")],
                            [qsTr("Channel"), root.lezChannel]
                        ] : []
                        delegate: ColumnLayout {
                            required property var modelData
                            Layout.fillWidth: true
                            spacing: 0
                            LogosText {
                                text: modelData[0]
                                font.pixelSize: Theme.typography.secondaryText
                                color: Theme.palette.textSecondary
                            }
                            LogosSelectableText {
                                Layout.fillWidth: true
                                text: modelData[1]
                                wrapMode: TextEdit.WrapAnywhere
                                font.family: Theme.typography.mono
                                font.pixelSize: Theme.typography.secondaryText
                                color: Theme.palette.text
                            }
                        }
                    }
                    LogosText {
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spacing.small
                        wrapMode: Text.WordWrap
                        font.pixelSize: Theme.typography.secondaryText
                        color: Theme.palette.textSecondary
                        text: qsTr("If you don't hold a note of exactly this amount, this takes two transactions: one makes that note (change returns to the From account), the next deposits it once it's in a block. The tokens reach LEZ after the deposit is final, about 10 hours. A deposit can't be undone.")
                    }
                    LogosText {
                        objectName: "bridgeStep"
                        Layout.fillWidth: true
                        Layout.topMargin: Theme.spacing.small
                        visible: root.bridging && root.bridgeStep.length > 0
                        wrapMode: Text.WordWrap
                        font.pixelSize: Theme.typography.secondaryText
                        font.weight: Theme.typography.weightBold
                        color: Theme.palette.primary
                        text: root.bridgeStep
                    }
                }
            }

            leftActions: [
                LogosButton {
                    objectName: "bridgeBack"
                    text: qsTr("Back")
                    enabled: !root.bridging
                    onClicked: root.reviewing = false
                }
            ]
            rightActions: [
                LogosButton {
                    objectName: "bridgeConfirm"
                    variant: LogosButton.Variant.Primary
                    text: root.bridging ? qsTr("Working…") : qsTr("Confirm & bridge")
                    enabled: !root.bridging && root.nodeReady
                    onClicked: root.bridge()
                }
            ]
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
            title: sent ? (root.toLez ? qsTr("Deposit submitted. It reaches LEZ after finality (about 10 h).") : qsTr("Transaction sent"))
                        : (root.toLez ? qsTr("Bridge failed") : qsTr("Transfer failed"))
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
