import QtQuick
import QtQuick.Layouts

import Logos.Theme
import Logos.Controls

// blockchain.allow_voucher_access: another app asks that its module may read this node's voucher
// secrets (blockchain_module.voucher_secrets), e.g. to claim participation points for them. The
// person says yes or no here; only a yes grants, in blockchain_module, and Settings takes it back.
// The app is named as Basecamp names it (host-attested), never as the app calls itself. Cancel,
// Esc or a click outside answer "cancelled". Each answer carries its request, so a newer request
// that reopened the dialog is never answered with a choice made for the one before.
LogosDialog {
    id: root

    readonly property string requestId: d.requestId

    signal allowed(string requestId)
    signal cancelled(string requestId)

    function ask(requestId, requesterName, moduleName) {
        d.requestId = requestId;
        d.requesterName = requesterName;
        d.moduleName = moduleName;
        d.answered = false;
        root.open();
    }

    // The request is answered or gone: closes without answering it.
    function dismiss() {
        d.answered = true;
        root.close();
    }

    QtObject {
        id: d
        property string requestId: ""
        property string requesterName: ""
        property string moduleName: ""
        property bool answered: false
        readonly property string app: requesterName.length > 0 ? requesterName : qsTr("Another app")
    }

    modal: true
    preferredWidth: 480
    title: qsTr("Allow %1 to read your node's vouchers?").arg(d.app)

    onAboutToHide: if (!d.answered) {
        d.answered = true;
        root.cancelled(d.requestId);
    }

    body: ColumnLayout {
        objectName: "voucherAccessBody"
        readonly property var dialog: root
        spacing: Theme.spacing.medium

        LogosText {
            objectName: "voucherAccessText"
            Layout.fillWidth: true
            text: qsTr("%1 can then claim points for your node's vouchers. It never sees the key "
                       + "behind them, but with a voucher it could also claim that voucher's "
                       + "block reward, if you haven't claimed it yet. Allow only an app you "
                       + "trust; you can take this back in Settings.").arg(d.app)
            wrapMode: Text.WordWrap
            color: Theme.palette.textSecondary
            font.pixelSize: Theme.typography.secondaryText
        }

        LogosText {
            objectName: "voucherAccessModule"
            Layout.fillWidth: true
            text: qsTr("Module: %1").arg(d.moduleName)
            wrapMode: Text.WrapAnywhere
            color: Theme.palette.textTertiary
            font.pixelSize: Theme.typography.secondaryText
        }
    }

    leftActions: [
        LogosButton {
            objectName: "voucherAccessCancel"
            text: qsTr("Don't allow")
            onClicked: root.close()
        }
    ]
    rightActions: [
        LogosButton {
            objectName: "voucherAccessAllow"
            variant: LogosButton.Variant.Primary
            text: qsTr("Allow")
            onClicked: root.allowed(d.requestId)
        }
    ]
}
