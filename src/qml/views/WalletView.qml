import QtQuick
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls

import "../controls"

// Wallet section: Accounts, Transfer, Bridge and Channel Deposit behind a left menu.
RowLayout {
    id: root

    property var accountsModel: null
    property var accountRows: []
    // Lepta by lowercase address without 0x (backend.accountBalances).
    property var accountBalances: ({})
    property bool nodeRunning: false
    // Why the node cannot answer, or empty when it can. Passed down rather
    // than re-derived: "start the node" is wrong advice for a node that is
    // already running and merely catching up.
    property string nodeOffReason: ""
    // A LogosNotice.Severity for the banner above.
    property int nodeOffSeverity: LogosNotice.Info
    // The LEZ channel a deposit can be pre-filled with, or empty when this
    // build carries none.
    property string lezChannelId: ""
    property var backend: null

    // ---- Requests out (the host orchestrates these) ----
    signal refreshAccountsRequested()
    signal transferRequested(string fromKeyHex, string toKeyHex, string amount)
    signal getNotesRequested(string addressHex, string optionalTipHex)
    signal submitRequested(string channelIdHex, var inputNoteIdHexes,
                           string metadataBase58, string changePublicKeyHex,
                           var fundingPublicKeyHexes, string maxTxFee,
                           string optionalTipHex)
    signal copyToClipboard(string text)

    // ---- Results back in ----
    function setTransferHash(hash) { transferView.setTransferHash(hash) }
    function setTransferError(message) { transferView.setTransferError(message) }
    function setNotes(value) { channelDepositView.setNotes(value) }
    function setNotesError(message) { channelDepositView.setNotesError(message) }
    function setSubmitResult(success, value) {
        channelDepositView.setSubmitResult(success, value)
    }

    spacing: Theme.spacing.large

    SectionNav {
        objectName: "walletNav"
        // Index-for-index with walletStack's children below.
        sections: [
            // No needsNode: every section states why it cannot answer
            // rather than being unreachable, same as the tabs above.
            { label: qsTr("Accounts"), icon: "" },
            { label: qsTr("Transfer"), icon: "" },
            { label: qsTr("Bridge"), icon: "" },
            { label: qsTr("Channel Deposit"), icon: "" }
        ]
        nodeRunning: root.nodeRunning
        currentIndex: walletStack.currentIndex
        onSectionActivated: (index) => walletStack.currentIndex = index
    }

    LogosFrame {
        Layout.fillWidth: true
        Layout.fillHeight: true
        padding: Theme.spacing.large
        // Transfer draws its fields on their own panels, as the LEZ wallet's Send
        // does, so it sits on the page background instead of this surface.
        backgroundColor: walletStack.currentIndex === 1 || walletStack.currentIndex === 2
                         ? "transparent" : Theme.palette.surfaceRaised
        borderColor: "transparent"
        radius: Theme.spacing.radiusLarge

        contentItem: StackLayout {
            id: walletStack

            AccountsView {
                id: accountsView
                nodeOffSeverity: root.nodeOffSeverity
                nodeOffReason: root.nodeOffReason
                accountsModel: root.accountsModel
                onRefreshAccountsRequested: root.refreshAccountsRequested()
                onCopyToClipboard: (text) => root.copyToClipboard(text)
            }

            TransferView {
                id: transferView
                nodeOffSeverity: root.nodeOffSeverity
                nodeRunning: root.nodeRunning
                nodeOffReason: root.nodeOffReason
                accountRows: root.accountRows
                accountBalances: root.accountBalances
                backend: root.backend
                onTransferRequested: (fromKeyHex, toKeyHex, amount) =>
                    root.transferRequested(fromKeyHex, toKeyHex, amount)
                onCopyToClipboard: (text) => root.copyToClipboard(text)
            }

            // Bridge to LEZ, apart from Transfer: its own flow (an intent, a deposit,
            // about 10 hours to finality), with room for the way back later.
            BridgeView {
                id: bridgeView
                nodeOffSeverity: root.nodeOffSeverity
                nodeRunning: root.nodeRunning
                nodeOffReason: root.nodeOffReason
                accountRows: root.accountRows
                accountBalances: root.accountBalances
                backend: root.backend
                lezChannelPreset: root.lezChannelId
                onCopyToClipboard: (text) => root.copyToClipboard(text)
            }

            ChannelDepositView {
                id: channelDepositView
                nodeOffSeverity: root.nodeOffSeverity
                nodeOffReason: root.nodeOffReason
                accountRows: root.accountRows
                nodeRunning: root.nodeRunning
                lezChannelId: root.lezChannelId
                onGetNotesRequested: (addressHex, optionalTipHex) =>
                    root.getNotesRequested(addressHex, optionalTipHex)
                onSubmitRequested: (channelIdHex, inputNoteIdHexes, metadataBase58,
                                    changePublicKeyHex, fundingPublicKeyHexes,
                                    maxTxFee, optionalTipHex) =>
                    root.submitRequested(channelIdHex, inputNoteIdHexes, metadataBase58,
                                         changePublicKeyHex, fundingPublicKeyHexes,
                                         maxTxFee, optionalTipHex)
                onCopyToClipboard: (text) => root.copyToClipboard(text)
            }
        }
    }
}
