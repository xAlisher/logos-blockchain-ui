import QtQuick
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls

// A subtle line of build and network facts, for testnet and test builds only: every
// screenshot then says which build and which chain it shows, and one copy puts the
// full set into a bug report. Remove it (or hide it) for 1.0.
//
// Proposed for the design system as a shared control; this copy is the reference.
//
//     BuildInfoLine {
//         items: [
//             { label: "Blockchain", value: "0.4.0 (cc4666e)" },
//             { label: "module", value: "0.4.0" },
//             { label: "tip", value: "4652868", copyOnly: true }
//         ]
//     }
//
// An item with an empty value is left out of both the line and the copy, so a fact
// the app can't read is missing rather than guessed. copyOnly items (fast-changing or
// long ones) go only into the copy. The copy ends with a UTC timestamp.
RowLayout {
    id: root

    property var items: []
    readonly property var present: (root.items || []).filter(i => i && String(i.value || "").length > 0)
    readonly property string lineText: root.present.filter(i => !i.copyOnly)
        .map(i => i.label ? i.label + " " + i.value : String(i.value)).join("  ·  ")

    function copyText() {
        // Reads `present`, so a binding that calls this re-runs when the facts change.
        const parts = root.present.map(i => i.label ? i.label + " " + i.value : String(i.value))
        parts.push(new Date().toISOString().slice(0, 16) + "Z")
        return parts.join(" · ")
    }

    spacing: Theme.spacing.tiny
    visible: root.present.length > 0

    LogosText {
        objectName: "buildInfoLine"
        // Sized to the text, with the copy button right after it; elides when narrow.
        Layout.minimumWidth: 0
        Layout.maximumWidth: Math.max(0, root.width - 24 - root.spacing)
        text: root.lineText
        color: Theme.palette.textTertiary
        font.pixelSize: Theme.typography.secondaryText
        elide: Text.ElideRight
    }

    // Re-read every 30 s and whenever the facts change, so the copy's timestamp is recent.
    property int tick: 0
    Timer { interval: 30000; running: root.visible; repeat: true; onTriggered: root.tick++ }

    LogosCopyButton {
        objectName: "buildInfoCopy"
        size: 16
        value: root.tick >= 0 ? root.copyText() : ""
    }

    Item { Layout.fillWidth: true }
}
