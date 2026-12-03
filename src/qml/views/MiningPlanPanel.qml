pragma ComponentBehavior: Bound

import QtCore
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls

import "../Units.js" as Units

// Mining plan (logos-blockchain-ui#116, v1, app side): mine until this node holds a
// chosen share of the network's stake, optionally only between two times of day.
//
// The plan only starts and stops mining (pow start/stop), so it needs no restart and
// leaves the node's config alone. It acts only while the app runs, which is when the
// node runs. A v2 in the node itself would make a headless node behave the same.
//
// The network's total stake isn't exposed yet (logos-blockchain#4328), so the amount a
// share means is estimated from the genesis stake until it is; the panel says so.
ColumnLayout {
    id: root

    // --- In ---
    property bool nodeRunning: false
    property bool synced: false
    property bool miningActive: false
    property string stakeLepta: ""        // this node's stake (aged leader notes), lepta
    property var claimsModel: null        // mining claims: { value (lepta), slot }
    property string timeInfoJson: ""      // for the current slot
    // Auto-claim's targets, as MiningView has them: { thresholdLepta, balanceLepta,
    // balanceKnown, reached, noCap }. Mined tickets reach the stake only through claims,
    // so the plan checks the claims don't stop before it does.
    property var claimTargets: []

    // --- Out ---
    signal startMiningRequested()
    signal stopMiningRequested()
    signal changeTargetsRequested()

    // The plan's target: a share of the stake, or none (mine until the schedule or
    // the user stops it).
    readonly property bool noLimit: plan.targetMode === 1

    // Testnet genesis stake, about 25,200 TestToken; replaced by the live total once
    // the node reports it.
    readonly property double networkStakeLepta: 25200 * 1e9
    readonly property bool networkStakeEstimated: true

    readonly property double share: plan.sharePercent / 100
    readonly property double targetLepta: Math.round(root.networkStakeLepta * root.share)
    readonly property double youLepta: Number(root.stakeLepta || 0)
    readonly property double youShare: root.networkStakeLepta > 0 ? root.youLepta / root.networkStakeLepta : 0
    readonly property bool reached: !root.noLimit && root.youLepta >= root.targetLepta

    // How much more auto-claim pays before every target holds its threshold; -1 when
    // a target has no cap. Unknown balances count as empty.
    readonly property double claimRoomLepta: {
        let room = 0
        for (const t of (root.claimTargets || [])) {
            if (t.noCap) return -1
            room += Math.max(0, Number(t.thresholdLepta || 0) - (t.balanceKnown ? Number(t.balanceLepta || 0) : 0))
        }
        return room
    }
    // The plan wants more mined than auto-claim will pay out: the rest would expire.
    readonly property bool claimsStopFirst: plan.enabled && !root.reached && root.claimRoomLepta >= 0
        && (root.noLimit || root.claimRoomLepta < root.targetLepta - root.youLepta)

    readonly property double currentSlot: {
        try { return Number(JSON.parse(root.timeInfoJson || "{}").current_slot || 0) } catch (e) { return 0 }
    }

    // Mined in the last 7 days (slots are seconds), from the claims history.
    readonly property int rateWindowSlots: 7 * 24 * 3600
    property double minedInWindowLepta: 0
    function recountRate() {
        let sum = 0
        for (let i = 0; i < claimRows.count; ++i) {
            const row = claimRows.objectAt(i)
            if (row && root.currentSlot > 0 && root.currentSlot - Number(row.slot) <= root.rateWindowSlots)
                sum += Number(row.value || 0)
        }
        root.minedInWindowLepta = sum
    }
    readonly property double perDayLepta: root.minedInWindowLepta / 7

    readonly property string reachText: {
        if (root.reached)
            return qsTr("Reached. Mining pauses until the target moves past your stake.")
        if (root.perDayLepta <= 0)
            return qsTr("Not enough mining in the last 7 days to estimate how long this takes.")
        const days = (root.targetLepta - root.youLepta) / root.perDayLepta
        const rate = Units.format(String(Math.round(root.perDayLepta)))
        if (days > 365)
            return qsTr("At your recent rate (%1 a day) this is more than a year away.").arg(rate)
        return qsTr("At your recent rate (%1 a day): about %n day(s).", "", Math.max(1, Math.ceil(days))).arg(rate)
    }

    // --- Schedule ---
    function minutesNow() { const d = new Date(); return d.getHours() * 60 + d.getMinutes() }
    function inSchedule() {
        if (plan.scheduleMode === 0) return true
        const now = root.minutesNow(), from = plan.fromHour * 60, to = plan.toHour * 60
        if (from === to) return true
        return from < to ? (now >= from && now < to) : (now >= from || now < to)
    }
    function hourLabel(h) { return (h < 10 ? "0" : "") + h + ":00" }

    property double lastRequestMs: 0
    property string statusText: ""
    // Decides once a minute (and on any change) whether mining should run, and asks
    // only when that differs from what the node is doing. Starting waits for the node
    // to catch up; stopping never waits.
    function evaluate() {
        if (!plan.enabled) { root.statusText = ""; return }
        if (!root.nodeRunning) { root.statusText = qsTr("Waiting for the node to start."); return }
        const want = root.inSchedule() && !root.reached
        root.statusText = root.reached ? qsTr("Paused: target reached.")
                        : !root.inSchedule() ? qsTr("Paused until %1.").arg(root.hourLabel(plan.fromHour))
                        : root.synced ? (root.noLimit ? qsTr("Mining.") : qsTr("Mining toward the target."))
                        : qsTr("Will start once the node has caught up.")
        if (want === root.miningActive) return
        if (Date.now() - root.lastRequestMs < 60000) return
        if (want && !root.synced) return
        root.lastRequestMs = Date.now()
        if (want) root.startMiningRequested()
        else root.stopMiningRequested()
    }

    Settings {
        id: plan
        category: "blockchain_ui/miningPlan"
        property bool enabled: false
        property double sharePercent: 0.5
        property int targetMode: 0        // 0 a share of the stake, 1 no limit
        property int scheduleMode: 0      // 0 any time, 1 between fromHour and toHour
        property int fromHour: 22
        property int toHour: 7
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

    Timer {
        interval: 60000
        running: plan.enabled
        repeat: true
        triggeredOnStart: true
        onTriggered: { root.recountRate(); root.evaluate() }
    }
    Connections {
        target: plan
        function onEnabledChanged() { root.lastRequestMs = 0; root.evaluate() }
        function onSharePercentChanged() { root.evaluate() }
        function onTargetModeChanged() { root.evaluate() }
        function onScheduleModeChanged() { root.evaluate() }
        function onFromHourChanged() { root.evaluate() }
        function onToHourChanged() { root.evaluate() }
    }
    onSyncedChanged: root.evaluate()
    onNodeRunningChanged: root.evaluate()
    onYouLeptaChanged: root.evaluate()

    spacing: Theme.spacing.small

    // ---- Header ----
    RowLayout {
        Layout.fillWidth: true
        Layout.topMargin: Theme.spacing.small
        spacing: Theme.spacing.small

        LogosText {
            text: qsTr("Mining plan")
            font.pixelSize: Theme.typography.subtitleText
            font.weight: Theme.typography.weightMedium
        }
        Item { Layout.fillWidth: true }
        LogosText {
            visible: plan.enabled && root.statusText.length > 0
            text: root.statusText
            color: Theme.palette.textTertiary
            font.pixelSize: Theme.typography.secondaryText
            elide: Text.ElideRight
            Layout.minimumWidth: 0
            Layout.maximumWidth: root.width * 0.5
        }
        LogosSwitch {
            objectName: "miningPlanSwitch"
            checked: plan.enabled
            onToggled: plan.enabled = checked
        }
    }

    LogosText {
        Layout.fillWidth: true
        wrapMode: Text.WordWrap
        color: Theme.palette.textSecondary
        font.pixelSize: Theme.typography.secondaryText
        text: qsTr("Mine until this node holds a share of the network's stake, and optionally only at certain hours. With the plan on, it starts and stops mining for you while Basecamp runs.")
    }

    // ---- Target ----
    LogosFrame {
        Layout.fillWidth: true
        padding: Theme.spacing.medium
        backgroundColor: Theme.palette.backgroundSecondary
        borderColor: "transparent"
        radius: Theme.spacing.radiusMedium

        contentItem: ColumnLayout {
            spacing: Theme.spacing.small

            LogosComboBox {
                objectName: "miningPlanTargetMode"
                Layout.fillWidth: true
                model: [qsTr("Until I hold a share of the stake"), qsTr("No limit: until I stop it")]
                currentIndex: plan.targetMode
                onActivated: plan.targetMode = currentIndex
            }

            LogosText {
                Layout.fillWidth: true
                visible: root.noLimit
                wrapMode: Text.WordWrap
                color: Theme.palette.textSecondary
                font.pixelSize: Theme.typography.secondaryText
                text: qsTr("Mining runs whenever the schedule allows, with no target to stop at.")
            }

            // Label and amount side by side; stacked when narrow.
            GridLayout {
                id: targetRow
                visible: !root.noLimit
                Layout.fillWidth: true
                columns: width < 420 ? 1 : 2
                rowSpacing: Theme.spacing.tiny
                LogosText {
                    Layout.fillWidth: true
                    text: qsTr("Mine until I hold")
                    font.weight: Theme.typography.weightBold
                }
                LogosText {
                    objectName: "miningPlanTarget"
                    Layout.fillWidth: targetRow.columns === 1
                    Layout.minimumWidth: 0
                    wrapMode: Text.WordWrap
                    textFormat: Text.StyledText
                    text: qsTr("<b>%1 %</b> of the stake = <font color=\"%2\">%3</font>")
                          .arg(plan.sharePercent.toFixed(2))
                          .arg(Theme.palette.primary)
                          .arg(Units.format(String(root.targetLepta)))
                }
            }

            LogosSlider {
                id: shareSlider
                objectName: "miningPlanShare"
                visible: !root.noLimit
                Layout.fillWidth: true
                from: 0.01
                to: 2
                stepSize: 0.01
                // The default track matches this card's colour and vanishes on it.
                trackColor: Theme.palette.backgroundInset
                value: plan.sharePercent
                onMoved: plan.sharePercent = Math.round(value * 100) / 100
            }

            LogosText {
                objectName: "miningPlanYou"
                Layout.fillWidth: true
                textFormat: Text.StyledText
                color: Theme.palette.textSecondary
                font.pixelSize: Theme.typography.secondaryText
                text: root.stakeLepta.length > 0
                      ? qsTr("You: <font color=\"%1\">%2</font> (%3 %)")
                            .arg(Theme.palette.primary)
                            .arg(Units.format(root.stakeLepta))
                            .arg((root.youShare * 100).toFixed(2))
                      : qsTr("You: shown once the node is running.")
            }

            LogosText {
                objectName: "miningPlanReach"
                visible: !root.noLimit
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                font.pixelSize: Theme.typography.secondaryText
                text: root.reachText
            }

            LogosText {
                Layout.fillWidth: true
                visible: root.networkStakeEstimated && !root.noLimit
                wrapMode: Text.WordWrap
                color: Theme.palette.textTertiary
                font.pixelSize: Theme.typography.secondaryText
                text: qsTr("Amounts use the genesis stake (about 25,200 TestToken) until the node reports the live total, which grows as everyone mines.")
            }
        }
    }

    // Tickets turn into stake only when claimed; auto-claim stops once every target
    // holds its threshold, and anything mined after that expires.
    LogosNotice {
        objectName: "miningPlanClaimsStop"
        Layout.fillWidth: true
        shown: root.claimsStopFirst
        severity: LogosNotice.Warning
        title: qsTr("Auto-claim stops before this plan does")
        message: root.claimTargets.length === 0
                 ? qsTr("Nothing auto-claims what this plan mines, so tickets expire unclaimed. Choose an account to pay.")
                 : root.claimRoomLepta <= 0
                 ? qsTr("Every account it pays already holds its threshold, so tickets this plan mines expire unclaimed. Raise a threshold or set No cap.")
                 : root.noLimit
                 ? qsTr("Its targets take %1 more, then tickets expire unclaimed. Raise a threshold or set No cap.")
                       .arg(Units.format(String(root.claimRoomLepta)))
                 : qsTr("Its targets take %1 more; this plan needs %2. Raise a threshold or set No cap.")
                       .arg(Units.format(String(root.claimRoomLepta)))
                       .arg(Units.format(String(Math.max(0, root.targetLepta - root.youLepta))))
        actions: [
            LogosButton {
                objectName: "miningPlanChangeTargets"
                text: qsTr("Change targets")
                onClicked: root.changeTargetsRequested()
            }
        ]
    }

    // ---- Schedule ----
    LogosFrame {
        Layout.fillWidth: true
        padding: Theme.spacing.medium
        backgroundColor: Theme.palette.backgroundSecondary
        borderColor: "transparent"
        radius: Theme.spacing.radiusMedium

        contentItem: GridLayout {
            id: scheduleGrid
            columns: width < 520 ? 1 : 4
            columnSpacing: Theme.spacing.small
            rowSpacing: Theme.spacing.small

            LogosText {
                Layout.fillWidth: scheduleGrid.columns === 1
                text: qsTr("When")
                font.weight: Theme.typography.weightBold
            }
            LogosComboBox {
                objectName: "miningPlanScheduleMode"
                Layout.fillWidth: true
                model: [qsTr("Any time"), qsTr("Only between")]
                currentIndex: plan.scheduleMode
                onActivated: plan.scheduleMode = currentIndex
            }
            LogosComboBox {
                objectName: "miningPlanFrom"
                Layout.fillWidth: true
                visible: plan.scheduleMode === 1
                model: [...Array(24).keys()].map(h => root.hourLabel(h))
                currentIndex: plan.fromHour
                onActivated: plan.fromHour = currentIndex
            }
            LogosComboBox {
                objectName: "miningPlanTo"
                Layout.fillWidth: true
                visible: plan.scheduleMode === 1
                model: [...Array(24).keys()].map(h => qsTr("to %1").arg(root.hourLabel(h)))
                currentIndex: plan.toHour
                onActivated: plan.toHour = currentIndex
            }
        }
    }
}
