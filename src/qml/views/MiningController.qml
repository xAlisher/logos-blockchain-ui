import QtQuick
import QtCore

import "../Units.js" as Units
import "powDefaults.js" as PowDefaults

// The one place that decides whether the node should be mining (#116).
//
// The user says whether they want to mine (the header button), and the plan says
// how: which account earnings go to, when to stop, and at which hours. Mining runs
// when the user wants it, the node has caught up, the hours allow it, the goal isn't
// reached, and something will pay the tickets. Tickets turn into money only when
// they are claimed, so mining with nothing to claim them is never left running.
//
// It starts and stops mining at runtime (pow start/stop): no restart, the config is
// left alone. It acts while Basecamp runs, which is when the node runs. Changing
// where earnings go is the one setting that needs a restart (auto-claim targets are
// read when the node starts).
Item {
    id: root
    visible: false

    // --- In ---
    property bool nodeRunning: false
    property bool synced: false
    property bool miningActive: false
    property bool powStatusKnown: false
    property bool autoClaimArmed: false
    property bool autoClaimSelfDisarmed: false
    // { address, thresholdLepta, balanceLepta, balanceKnown, reached, noCap }
    property var claimTargets: []
    property var accounts: []
    property string stakeLepta: ""        // this node's stake (aged leader notes)
    property var claimsModel: null        // mining claims: { value (lepta), slot }
    property string timeInfoJson: ""

    // --- Out ---
    signal startMiningRequested()
    signal stopMiningRequested()
    signal armAutoClaimRequested()

    // --- The user's choices, kept across restarts ---
    readonly property bool wanted: s.wanted
    readonly property int goalMode: s.goalMode          // 0 never, 1 share of the stake, 2 balance
    readonly property double sharePercent: s.sharePercent
    readonly property string goalBalanceLepta: s.goalBalanceLepta
    readonly property int scheduleMode: s.scheduleMode  // 0 any time, 1 between the hours
    readonly property int fromHour: s.fromHour
    readonly property int toHour: s.toHour

    // A choice the user just made applies now: it skips the wait between
    // start/stop requests, which only guards against the node's status lagging.
    function applyNow() { root.lastRequestMs = 0; root.evaluate() }
    function setWanted(on) { s.wanted = on; s.wantedKnown = true; root.applyNow() }
    function setGoalMode(mode) { s.goalMode = mode; root.applyNow() }
    function setSharePercent(p) { s.sharePercent = p; root.applyNow() }
    function setGoalBalance(lepta) { s.goalBalanceLepta = lepta; root.applyNow() }
    function setScheduleMode(mode) { s.scheduleMode = mode; root.applyNow() }
    function setHours(from, to) { s.fromHour = from; s.toHour = to; root.applyNow() }

    Settings {
        id: s
        category: "blockchain_ui/mining"
        property bool wanted: false
        // The first time this build sees the node, "wanted" takes whatever the node
        // is doing, so nobody's mining is switched off by an upgrade.
        property bool wantedKnown: false
        property int goalMode: 0
        property double sharePercent: 0.5
        property string goalBalanceLepta: "10000000000"   // 10 TestToken
        property int scheduleMode: 0
        property int fromHour: 22
        property int toHour: 7
    }

    // --- Where earnings go ---
    // The account the earnings go to: the first auto-claim target.
    readonly property string payeeAddress: root.claimTargets.length > 0 ? String(root.claimTargets[0].address || "") : ""
    readonly property string payeeName: root.nameOf(root.payeeAddress)
    readonly property bool splitPayees: root.claimTargets.length > 1
    // A target without a cap keeps every ticket paid for as long as mining runs.
    readonly property bool keepsPaying: root.claimTargets.some(function (t) { return t.noCap })
    // Capped targets (set before this build): the node stops paying once all hold
    // their threshold. How much they still take before that.
    readonly property double capRoomLepta: {
        let room = 0
        for (const t of root.claimTargets)
            room += Math.max(0, Number(t.thresholdLepta || 0) - (t.balanceKnown ? Number(t.balanceLepta || 0) : 0))
        return room
    }
    readonly property string capLepta: {
        let total = 0
        for (const t of root.claimTargets) total += Number(t.thresholdLepta || 0)
        return String(total)
    }
    readonly property bool capped: root.claimTargets.length > 0 && !root.keepsPaying
    readonly property bool capReached: root.capped && (root.capRoomLepta <= 0 || root.autoClaimSelfDisarmed)
    readonly property bool noPayee: root.powStatusKnown && root.claimTargets.length === 0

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
    // Testnet genesis stake, about 25,200 TestToken, until the node reports the live
    // total (logos-blockchain#4328).
    readonly property double networkStakeLepta: PowDefaults.networkStakeLepta
    readonly property bool networkStakeEstimated: true
    readonly property double youLepta: Number(root.stakeLepta || 0)
    readonly property double youShare: root.networkStakeLepta > 0 ? root.youLepta / root.networkStakeLepta : 0
    readonly property double goalLepta: root.goalMode === 1 ? Math.round(root.networkStakeLepta * root.sharePercent / 100)
                                      : root.goalMode === 2 ? Number(root.goalBalanceLepta || 0)
                                      : -1
    readonly property bool goalReached: root.goalLepta >= 0 && root.stakeLepta.length > 0 && root.youLepta >= root.goalLepta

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
    function minutesNow() { const d = new Date(); return d.getHours() * 60 + d.getMinutes() }
    function inSchedule() {
        if (s.scheduleMode === 0) return true
        const now = root.minutesNow(), from = s.fromHour * 60, to = s.toHour * 60
        if (from === to) return true
        return from < to ? (now >= from && now < to) : (now >= from || now < to)
    }
    function hourLabel(h) { return (h < 10 ? "0" : "") + h + ":00" }
    property bool insideHours: true

    // --- The decision ---
    // phase: off · nodeOff · noPayee · capReached · goalReached · outsideHours · catchingUp · mining
    readonly property string phase: {
        if (!s.wanted) return "off"
        if (!root.nodeRunning) return "nodeOff"
        if (root.noPayee) return "noPayee"
        if (root.capReached) return "capReached"
        if (root.goalReached) return "goalReached"
        if (!root.insideHours) return "outsideHours"
        if (!root.synced) return "catchingUp"
        return "mining"
    }
    readonly property bool shouldMine: root.phase === "mining"

    readonly property string statusText: {
        switch (root.phase) {
        case "off": return qsTr("Mining is off.")
        case "nodeOff": return qsTr("Start the node to mine.")
        case "noPayee": return qsTr("Choose where earnings go to start mining.")
        case "capReached": return qsTr("Stopped: your node stops paying at %1, an older setting. Keep paying to go on.")
                                  .arg(Units.format(root.capLepta))
        case "goalReached": return qsTr("Goal reached. Mining stopped.")
        case "outsideHours": return qsTr("Paused until %1.").arg(root.hourLabel(s.fromHour))
        case "catchingUp": return qsTr("Mining starts once the node has caught up.")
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
        case "outsideHours": return qsTr("Paused until %1").arg(root.hourLabel(s.fromHour))
        case "catchingUp": return qsTr("Starts once caught up")
        }
        return root.miningActive
               ? (root.payeeName.length > 0 ? qsTr("Paying into %1").arg(root.payeeName) : "")
               : qsTr("Starting…")
    }

    // The header button. While mining waits (hours, goal, catching up) it names
    // the wait instead of offering "Stop mining" for mining that isn't running;
    // pressing it still turns mining off, the one way to cancel the wait.
    readonly property bool waiting: s.wanted && !root.miningActive
    readonly property string buttonText: {
        if (!s.wanted) return qsTr("Start mining")
        if (root.miningActive) return qsTr("Stop mining")
        switch (root.phase) {
        case "outsideHours": return qsTr("Scheduled")
        case "goalReached": return qsTr("Goal reached")
        case "catchingUp": return qsTr("Waiting for sync")
        case "mining": return qsTr("Starting…")
        }
        return qsTr("Paused")
    }
    readonly property string buttonTip: root.waiting
        ? root.statusText + " " + qsTr("Press to turn mining off.")
        : root.statusText

    property double lastRequestMs: 0
    property double lastArmMs: 0
    function evaluate() {
        root.insideHours = root.inSchedule()
        if (!s.wantedKnown) {
            if (!root.powStatusKnown) return
            s.wanted = root.miningActive
            s.wantedKnown = true
        }
        if (!root.nodeRunning || !root.powStatusKnown) return
        // Claiming follows mining: a target that can still be paid gets auto-claim on.
        if (root.shouldMine && !root.autoClaimArmed && !root.capReached
                && Date.now() - root.lastArmMs > 30000) {
            root.lastArmMs = Date.now()
            root.armAutoClaimRequested()
        }
        if (root.shouldMine === root.miningActive) return
        if (Date.now() - root.lastRequestMs < 20000) return
        root.lastRequestMs = Date.now()
        if (root.shouldMine) root.startMiningRequested()
        else root.stopMiningRequested()
    }

    Timer {
        interval: 30000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: { root.recountRate(); root.evaluate() }
    }
    onPhaseChanged: root.evaluate()
    onMiningActiveChanged: root.evaluate()
    onPowStatusKnownChanged: root.evaluate()
    onAutoClaimArmedChanged: root.evaluate()
}
