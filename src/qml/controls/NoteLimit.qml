import QtQuick
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls

import "../Units.js" as Units

// One transaction spends at most 255 notes, and the wallet spends the largest first.
// Mining pays in many tiny notes, so a mined balance can be far more than one
// transfer can carry (4,795 notes on 12-02: 18.32 TestToken held, 9.35 sendable).
//
// Under Amount this says how much one transfer can carry when the account has more
// notes than that, blocks amounts above it (overLimit), and offers Combine: a
// transfer to the same account of exactly the 255 largest notes' worth, which merges
// them into one. Each round folds 254 more notes in, since the merged note is then
// the largest. A round waits for its block before the next can start.
ColumnLayout {
    id: root

    property var backend: null
    property string address: ""          // the From account
    property string amountLepta: ""      // what's being sent
    property bool enabled_: true         // node ready

    readonly property int maxInputs: 255
    // Kept back from the 255 notes' total to pay the fee; fees run ~0.00001.
    readonly property double feeMarginLepta: 1000000

    property int noteCount: 0
    property string maxOneTxLepta: ""
    readonly property bool limited: root.noteCount > root.maxInputs && root.maxOneTxLepta.length > 0
    readonly property bool overLimit: root.limited && root.amountLepta.length > 0
                                      && Units.compareLepta(root.amountLepta, root.maxOneTxLepta) > 0

    property bool combining: false
    property int countBeforeCombine: 0
    property int polls: 0
    property string message: ""

    function refresh() {
        if (!root.backend || root.address.length === 0) { root.noteCount = 0; root.maxOneTxLepta = ""; return }
        const asked = root.address
        logos.watch(root.backend.getNotes(asked, ""), function (r) {
            if (asked !== root.address || !r || !r.success) return
            let notes = []
            try { notes = JSON.parse(String(r.value)).notes || [] } catch (e) { notes = [] }
            const values = notes.map(n => Number(n.value || 0)).sort((a, b) => b - a)
            let top = 0
            for (let i = 0; i < Math.min(values.length, root.maxInputs); ++i) top += values[i]
            root.noteCount = values.length
            root.maxOneTxLepta = String(Math.max(0, Math.floor(top - root.feeMarginLepta)))
            if (root.combining) root.checkCombined()
        }, function () {})
    }
    onAddressChanged: { root.message = ""; root.refresh() }
    onBackendChanged: root.refresh()

    function combine() {
        if (!root.backend || !root.limited || root.combining) return
        root.combining = true
        root.countBeforeCombine = root.noteCount
        root.polls = 0
        root.message = qsTr("Combining %1 notes into one; waiting for a block…").arg(root.maxInputs)
        logos.watch(root.backend.transferFunds(root.address, root.address, Units.canonical(root.maxOneTxLepta)),
            function (r) {
                if (r && r.success) { combineWait.start(); return }
                root.combining = false
                root.message = qsTr("Couldn't combine: %1").arg(r && r.error ? String(r.error) : "")
            },
            function (e) { root.combining = false; root.message = qsTr("Couldn't combine: %1").arg(String(e)) })
    }
    function checkCombined() {
        if (root.noteCount <= root.countBeforeCombine - root.maxInputs + 10) {
            root.combining = false
            combineWait.stop()
            root.message = root.limited
                ? qsTr("Combined. %1 notes left; combine again to send more at once.").arg(root.noteCount)
                : qsTr("Combined. The whole balance fits in one transfer now.")
        } else if (++root.polls >= 60) {
            root.combining = false
            combineWait.stop()
            root.message = qsTr("The combining transfer hasn't reached a block after 10 minutes. Nothing is lost; try again later.")
        }
    }
    Timer { id: combineWait; interval: 10000; repeat: true; onTriggered: root.refresh() }

    spacing: Theme.spacing.tiny
    visible: root.limited || root.message.length > 0

    LogosText {
        objectName: "noteLimitLine"
        Layout.fillWidth: true
        visible: root.limited
        wrapMode: Text.WordWrap
        textFormat: Text.StyledText
        font.pixelSize: Theme.typography.secondaryText
        color: root.overLimit ? Theme.palette.error : Theme.palette.textSecondary
        text: qsTr("Up to <b>%1</b> in one transfer: this balance is in %2 small notes, and a transfer spends at most %3.")
              .arg(Units.format(root.maxOneTxLepta)).arg(root.noteCount).arg(root.maxInputs)
    }

    RowLayout {
        Layout.fillWidth: true
        visible: root.limited || root.combining
        spacing: Theme.spacing.small
        LogosButton {
            objectName: "noteLimitCombine"
            text: root.combining ? qsTr("Combining…") : qsTr("Combine notes")
            enabled: root.enabled_ && !root.combining
            onClicked: root.combine()
        }
        LogosText {
            Layout.fillWidth: true
            wrapMode: Text.WordWrap
            font.pixelSize: Theme.typography.secondaryText
            color: Theme.palette.textTertiary
            text: qsTr("Merges the %1 largest notes into one, sent to this same account.").arg(root.maxInputs)
        }
    }

    LogosText {
        objectName: "noteLimitMessage"
        Layout.fillWidth: true
        visible: root.message.length > 0
        wrapMode: Text.WordWrap
        font.pixelSize: Theme.typography.secondaryText
        color: Theme.palette.textSecondary
        text: root.message
    }
}
