import QtQuick
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls
import Logos.Layouts

import "../Units.js" as Units

// One transfer spends at most 32 notes (MAX_ZK_SIGNING_KEYS). Mining pays in many tiny
// notes, so a mined balance can be far more than one transfer can carry. Under Amount
// this says how much one transfer can carry, blocks amounts above it (overLimit), and
// offers Combine: the backend merges the 32 largest notes with a transfer to the same
// account. The reading and the combining live in BlockchainBackend (noteLimits,
// combineState); this only shows them.
ColumnLayout {
    id: root

    // noteLimits[address] from the backend: {noteCount, maxOneTxLepta, limited}.
    property var limit: ({})
    // The backend's combineState when it is about this account, else {}.
    property var combine: ({})
    property string amountLepta: ""
    property bool ready: true
    // Another account is combining: one combine runs at a time.
    property bool otherAccountCombining: false
    // This account is combining: Send and Bridge from it wait (the backend refuses them).
    readonly property bool combining: d.combining

    signal combineRequested
    signal combineUntilFitsRequested
    signal cancelCombineRequested

    readonly property int maxInputs: 32
    readonly property bool limited: !!root.limit.limited
    readonly property string maxOneTxLepta: String(root.limit.maxOneTxLepta || "")
    readonly property bool overLimit: root.limited && root.amountLepta.length > 0 && Units.compareLepta(root.amountLepta, root.maxOneTxLepta) > 0
    // Combine rounds the amount needs, from the backend's simulation on this account's notes
    // (limit.limitsByRound): 0 fits now, -1 can't fit even with every note merged, -2 needs
    // more rounds than the simulation ran (limit.planComplete false, and not above
    // limit.ceilingLepta, more than any number of rounds makes one transfer carry).
    readonly property int roundsNeeded: {
        const plan = root.limit.limitsByRound || [];
        if (root.amountLepta.length === 0 || plan.length === 0)
            return 0;
        for (let k = 0; k < plan.length; ++k)
            if (Units.compareLepta(String(plan[k]), root.amountLepta) >= 0)
                return k;
        if (root.limit.planComplete !== false)
            return -1;
        const ceiling = String(root.limit.ceilingLepta || "");
        return ceiling.length > 0 && Units.compareLepta(root.amountLepta, ceiling) > 0 ? -1 : -2;
    }
    // A plan cut short doesn't reach every note merged: its ceiling bounds it instead.
    readonly property string mostEverLepta: {
        const plan = root.limit.limitsByRound || [];
        if (root.limit.planComplete === false && root.limit.ceilingLepta)
            return String(root.limit.ceilingLepta);
        return plan.length > 0 ? String(plan[plan.length - 1]) : "";
    }

    QtObject {
        id: d
        readonly property bool combining: !!root.combine.active
        readonly property bool untilOffered: root.overLimit && (root.roundsNeeded > 1 || root.roundsNeeded === -2)

        // The buttons, placed by the row under the limit while they are on show.
        readonly property LogosButton combineButton: LogosButton {
            objectName: "noteLimitCombine"
            text: d.combining && !d.until ? qsTr("Combining…") : qsTr("Combine notes")
            enabled: root.ready && !d.combining && !root.otherAccountCombining
            onClicked: root.combineRequested()
        }
        readonly property LogosButton untilButton: LogosButton {
            objectName: "noteLimitCombineUntil"
            text: d.combining && d.until ? d.progress + "…" : qsTr("Combine until it fits")
            enabled: root.ready && !d.combining && !root.otherAccountCombining
            onClicked: root.combineUntilFitsRequested()
        }
        readonly property LogosButton stopButton: LogosButton {
            objectName: "noteLimitCancel"
            text: qsTr("Stop after this round")
            enabled: !root.combine.cancelRequested
            onClicked: root.cancelCombineRequested()
        }
        readonly property bool until: !!root.combine.until
        readonly property int round: Number(root.combine.round || 0)
        // 0 while the loop needs more rounds than the backend's plan simulated.
        readonly property int rounds: Number(root.combine.rounds || 0)
        readonly property string progress: d.rounds > 0 ? qsTr("Combining %1 of %2").arg(d.round).arg(d.rounds) : qsTr("Combining round %1").arg(d.round)
        // Elapsed time of "Combine until it fits", ticking while it runs.
        property double now: Date.now()
        readonly property string elapsed: {
            const started = Number(root.combine.startedAtMs || 0);
            if (!started)
                return "";
            const s = Math.max(0, Math.floor((d.now - started) / 1000));
            return Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0");
        }
        readonly property string moved: {
            const before = String(root.combine.limitBeforeLepta || "");
            const after = String(root.combine.limitAfterLepta || "");
            return before.length > 0 && after.length > 0 ? qsTr("Up from %1 to %2.").arg(Units.format(before)).arg(Units.format(after)) : "";
        }
        readonly property string message: {
            if (d.combining) {
                if (!d.until)
                    return qsTr("Combining %1 notes into one; waiting for a block…").arg(root.maxInputs);
                return (root.combine.cancelRequested ? qsTr("%1… %2. Stopping after this round.") : qsTr("%1… %2. Each round waits for a block.")).arg(d.progress).arg(d.elapsed);
            }
            switch (String(root.combine.outcome || "")) {
            case "combined":
                return root.limited ? d.moved + " " + qsTr("%1 notes left.").arg(root.limit.noteCount) : qsTr("Combined. The whole balance fits in one transfer now.");
            case "fits":
                return d.until ? qsTr("Done in %1 rounds (%2): one transfer can carry the amount now.").arg(d.round).arg(d.elapsed) : qsTr("It fits in one transfer now.");
            case "cancelled":
                return (d.rounds > 0 ? qsTr("Stopped after round %1 of %2, as asked. %3").arg(d.round).arg(d.rounds) : qsTr("Stopped after round %1, as asked. %2").arg(d.round)).arg(d.moved);
            case "cantfit":
                return qsTr("Even with every note merged, one transfer can carry at most %1.").arg(Units.format(root.mostEverLepta));
            case "timeout":
                return d.until ? qsTr("Stopped: round %1's transfer hasn't reached a block after 10 minutes. Nothing is lost; try again later.").arg(d.round) : qsTr("The combining transfer hasn't reached a block after 10 minutes. Nothing is lost; try again later.");
            case "error":
                return d.until ? qsTr("Stopped at round %1: %2").arg(d.round).arg(String(root.combine.error || "")) : qsTr("Couldn't combine: %1").arg(String(root.combine.error || ""));
            }
            return "";
        }
        // What the amount entered still needs, shown while it doesn't fit and nothing runs.
        readonly property string plan: {
            if (d.combining || !root.overLimit)
                return "";
            if (root.roundsNeeded === -2)
                return qsTr("More than %1 rounds of Combine make this amount fit.").arg((root.limit.limitsByRound || []).length - 1);
            if (root.roundsNeeded < 0)
                // A loop that ended as cantfit says this already (d.message).
                return root.combine.outcome === "cantfit" ? "" : qsTr("Even with every note merged, one transfer can carry at most %1.").arg(Units.format(root.mostEverLepta));
            return root.roundsNeeded === 1 ? qsTr("1 round of Combine makes this amount fit.") : qsTr("%1 rounds of Combine make this amount fit.").arg(root.roundsNeeded);
        }
    }

    Timer {
        interval: 1000
        repeat: true
        running: d.combining && d.until
        triggeredOnStart: true
        onTriggered: d.now = Date.now()
    }

    spacing: Theme.spacing.tiny
    visible: root.limited || d.message.length > 0 || d.plan.length > 0

    LogosText {
        objectName: "noteLimitLine"
        Layout.fillWidth: true
        visible: root.limited
        wrapMode: Text.WordWrap
        textFormat: Text.StyledText
        font.pixelSize: Theme.typography.secondaryText
        color: root.overLimit ? Theme.palette.error : Theme.palette.textSecondary
        text: qsTr("Up to <b>%1</b> in one transfer: this balance is in %2 small notes, and a transfer spends at most %3.").arg(Units.format(root.maxOneTxLepta)).arg(root.limit.noteCount).arg(root.maxInputs)
    }

    // The buttons, and beside them while there's room the note on what Combine does. On a
    // narrow page the note moves under them, and they stack once they don't fit side by side.
    LogosItemLayout {
        id: actions
        Layout.fillWidth: true
        visible: root.limited || d.combining
        spacing: Theme.spacing.small
        minimumContentWidth: buttons.implicitWidth

        LogosButtonRow {
            id: buttons
            // In a form: one row while they fit, whatever the width class.
            stackOnPhone: false
            alignment: Qt.AlignLeft
            // Only the buttons on show: the row measures every button it holds, shown or not.
            leftActions: d.combining && d.until ? [d.combineButton, d.untilButton, d.stopButton]
                       : d.untilOffered ? [d.combineButton, d.untilButton] : [d.combineButton]
        }

        meta: LogosText {
            objectName: "noteLimitCombineNote"
            // The room the buttons leave on the line (the line is as wide as this column). Too
            // little for the note in three lines, and it goes under them.
            readonly property real room: Math.floor(root.width - buttons.implicitWidth - actions.spacing)
            Layout.fillWidth: true
            Layout.preferredWidth: room >= implicitWidth / 3 ? room : root.width
            visible: !d.combining
            wrapMode: Text.WordWrap
            font.pixelSize: Theme.typography.secondaryText
            color: Theme.palette.textTertiary
            text: root.otherAccountCombining ? qsTr("Another account is combining notes; one combine runs at a time.") : qsTr("Merges the %1 largest notes into one, sent to this same account.").arg(root.maxInputs)
        }
    }

    LogosText {
        objectName: "noteLimitPlan"
        Layout.fillWidth: true
        visible: d.plan.length > 0
        wrapMode: Text.WordWrap
        font.pixelSize: Theme.typography.secondaryText
        color: Theme.palette.textSecondary
        text: d.plan
    }

    LogosText {
        objectName: "noteLimitMessage"
        Layout.fillWidth: true
        visible: d.message.length > 0
        wrapMode: Text.WordWrap
        font.pixelSize: Theme.typography.secondaryText
        color: Theme.palette.textSecondary
        text: d.message
    }
}
