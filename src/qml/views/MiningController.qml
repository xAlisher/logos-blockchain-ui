import QtQuick

import "../Units.js" as Units

// What the mining plan (#116) looks like: the backend decides and acts
// (BlockchainBackend::evaluateMiningPlan, from its miningPlan property), this
// turns its answer into words for the header button, the Mining card and the
// plan panel, and passes the user's changes back as planChangeRequested.
//
// The plan: whether the user wants to mine (the header button), which account
// earnings go to, when to stop, and at which hours. Mining runs when the user
// wants it, the node has caught up, the hours allow it, the goal isn't reached,
// and something will pay the tickets. It starts and stops mining at runtime (pow
// start/stop): no restart. Changing where earnings go is the one setting that
// needs a restart (auto-claim targets are read when the node starts).

Item {
    id: root
    visible: false

    // --- In ---
    // BlockchainBackend.miningPlan:
    // { wanted, goalMode, sharePercent, goalBalanceLepta, scheduleMode, fromHour,
    //   toHour, networkStakeLepta, goalLepta, phase }
    property var plan: ({})
    property bool miningActive: false
    property bool powStatusKnown: false
    // { address, thresholdLepta, balanceLepta, balanceKnown, reached, noCap }
    property var claimTargets: []
    property var accounts: []
    property string stakeLepta: ""        // this node's stake (aged leader notes)
    property var claimsModel: null        // mining claims: { value (lepta), slot }
    property string timeInfoJson: ""

    // --- Out ---
    // Keys as BlockchainBackend.changeMiningPlan takes them.
    signal planChangeRequested(var changes)

    // --- The user's choices, as the backend keeps them ---
    readonly property bool wanted: root.plan.wanted === true
    readonly property int goalMode: root.plan.goalMode || 0          // 0 never, 1 share of the stake, 2 balance
    readonly property double sharePercent: root.plan.sharePercent || 0
    readonly property string goalBalanceLepta: root.plan.goalBalanceLepta || ""
    readonly property int scheduleMode: root.plan.scheduleMode || 0  // 0 any time, 1 between the hours
    readonly property int fromHour: root.plan.fromHour || 0
    readonly property int toHour: root.plan.toHour || 0
    // off · nodeOff · unknown · noPayee · capReached · goalUnknown · goalReached ·
    // outsideHours · catchingUp · mining
    readonly property string phase: root.plan.phase || "unknown"

    function setWanted(on) { root.planChangeRequested({ wanted: on }) }
    function setGoalMode(mode) { root.planChangeRequested({ goalMode: mode }) }
    function setSharePercent(p) { root.planChangeRequested({ sharePercent: p }) }
    function setGoalBalance(lepta) { root.planChangeRequested({ goalBalanceLepta: lepta }) }
    function setScheduleMode(mode) { root.planChangeRequested({ scheduleMode: mode }) }
    function setHours(from, to) { root.planChangeRequested({ fromHour: from, toHour: to }) }

    // --- Where earnings go ---
    // The account the earnings go to: the first auto-claim target.
    readonly property string payeeAddress: root.claimTargets.length > 0 ? String(root.claimTargets[0].address || "") : ""
    readonly property string payeeName: root.nameOf(root.payeeAddress)
    readonly property bool splitPayees: root.claimTargets.length > 1
    readonly property string capLepta: {
        let total = 0
        for (const t of root.claimTargets) total += Number(t.thresholdLepta || 0)
        return String(total)
    }
    // Capped targets (set before this build): the node stops paying once all hold
    // their threshold. A target without a cap keeps every ticket paid.
    readonly property bool capped: root.claimTargets.length > 0
                                   && !root.claimTargets.some(function (t) { return t.noCap })
    readonly property bool capReached: root.phase === "capReached"
    readonly property bool noPayee: root.phase === "noPayee"

    function nameOf(address) {
        for (const a of (root.accounts || []))
            if (a.address === address) return a.name || a.roleLabel || ""
        return ""
    }
    // PoWClaim, the node's own default, for the first choice.
    readonly property string defaultPayeeAddress: {
        for (const a of (root.accounts || []))
            if (a.name === "PoWClaim") return a.address
        return root.accounts && root.accounts.length > 0 ? root.accounts[0].address : ""
    }

    // --- The goal ---
    // Testnet genesis stake until the node reports the live total
    // (logos-blockchain#4328); the backend holds the figure.
    readonly property double networkStakeLepta: Number(root.plan.networkStakeLepta || 0)
    readonly property bool networkStakeEstimated: true
    readonly property double youLepta: Number(root.stakeLepta || 0)
    readonly property double goalLepta: String(root.plan.goalLepta || "").length > 0 ? Number(root.plan.goalLepta) : -1
    readonly property bool goalReached: root.phase === "goalReached"

    // Mined in the last 7 days (slots are seconds), from the claims history.
    readonly property double currentSlot: {
        try { return Number(JSON.parse(root.timeInfoJson || "{}").current_slot || 0) } catch (e) { return 0 }
    }
    property double minedInWindowLepta: 0
    function recountRate() {
        let sum = 0
        for (let i = 0; i < claimRows.count; ++i) {
            const row = claimRows.objectAt(i)
            if (row && root.currentSlot > 0 && root.currentSlot - Number(row.slot) <= 7 * 24 * 3600)
                sum += Number(row.value || 0)
        }
        root.minedInWindowLepta = sum
    }
    readonly property double perDayLepta: root.minedInWindowLepta / 7
    readonly property string etaText: {
        if (root.goalLepta < 0 || root.goalReached) return ""
        if (root.perDayLepta <= 0) return qsTr("not enough mining in the last 7 days to estimate")
        const days = (root.goalLepta - root.youLepta) / root.perDayLepta
        if (days > 365) return qsTr("more than a year at your rate")
        return qsTr("about %n day(s) at your rate", "", Math.max(1, Math.ceil(days)))
    }

    Instantiator {
        id: claimRows
        model: root.claimsModel
        delegate: QtObject {
            required property var value
            required property var slot
        }
        onObjectAdded: Qt.callLater(root.recountRate)
        onObjectRemoved: Qt.callLater(root.recountRate)
    }

    // --- The schedule ---
    function hourLabel(h) { return (h < 10 ? "0" : "") + h + ":00" }

    // --- The words ---
    readonly property string statusText: {
        switch (root.phase) {
        case "off": return qsTr("Mining is off.")
        case "nodeOff": return qsTr("Start the node to mine.")
        case "noPayee": return qsTr("Choose where earnings go to start mining.")
        case "capReached": return qsTr("Stopped: your node stops paying at %1, an older setting. Keep paying to go on.")
                                  .arg(Units.format(root.capLepta))
        case "goalReached": return qsTr("Goal reached. Mining stopped.")
        case "outsideHours": return qsTr("Paused until %1.").arg(root.hourLabel(root.fromHour))
        case "catchingUp": return qsTr("Mining starts once the node has caught up.")
        case "unknown": return qsTr("Waiting for the node to report its mining.")
        case "goalUnknown": return qsTr("Waiting to read your stake before going on.")
        }
        return root.miningActive
               ? (root.payeeName.length > 0 ? qsTr("Mining · paying into %1").arg(root.payeeName) : qsTr("Mining"))
               : qsTr("Starting mining…")
    }

    // The Mining card: a word, and why in a few more.
    readonly property string cardValue: root.miningActive ? qsTr("Active") : qsTr("Stopped")
    readonly property string cardCaption: {
        switch (root.phase) {
        case "off": return qsTr("Start mining at the top")
        case "nodeOff": return qsTr("The node is stopped")
        case "noPayee": return qsTr("Choose where earnings go")
        case "capReached": return qsTr("Node stops paying at %1").arg(Units.format(root.capLepta))
        case "goalReached": return qsTr("Goal reached")
        case "outsideHours": return qsTr("Paused until %1").arg(root.hourLabel(root.fromHour))
        case "catchingUp": return qsTr("Starts once caught up")
        case "unknown": return qsTr("Waiting for the node")
        case "goalUnknown": return qsTr("Reading your stake")
        }
        return root.miningActive
               ? (root.payeeName.length > 0 ? qsTr("Paying into %1").arg(root.payeeName) : "")
               : qsTr("Starting…")
    }

    // The header button. While mining waits (hours, goal, catching up) it names
    // the wait instead of offering "Stop mining" for mining that isn't running;
    // pressing it still turns mining off, the one way to cancel the wait.
    readonly property bool waiting: root.wanted && !root.miningActive
    readonly property string buttonText: {
        if (!root.wanted) return qsTr("Start mining")
        if (root.miningActive) return qsTr("Stop mining")
        switch (root.phase) {
        case "outsideHours": return qsTr("Scheduled")
        case "goalReached": return qsTr("Goal reached")
        case "catchingUp": return qsTr("Waiting for sync")
        case "unknown":
        case "goalUnknown": return qsTr("Waiting")
        case "mining": return qsTr("Starting…")
        }
        return qsTr("Paused")
    }
    readonly property string buttonTip: root.waiting
        ? root.statusText + " " + qsTr("Press to turn mining off.")
        : root.statusText

    Timer {
        // The 7-day rate moves with the clock as well as with new claims.
        interval: 60000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: root.recountRate()
    }
}
