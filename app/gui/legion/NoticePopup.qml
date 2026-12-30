import QtQuick 2.9
import QtQuick.Controls 2.2
import QtQuick.Layouts 1.3

import "Theme.js" as Theme

// Modal product notice for decisions or outcomes that need an explicit
// acknowledgement. Routine connectivity failures stay in the banner host.
// The dark/blurred backdrop is provided by ModalBackdrop; this component owns
// only the centered panel so it can grow with its content.
Dialog {
    id: dialog

    property var notice: null
    readonly property string tone: notice && notice.tone ? String(notice.tone) : "danger"
    readonly property color accent: Theme.noticeColor(tone)

    // Size from the host that owns the notification center, not from the
    // popup's visual parent. On the first open Qt reparents the popup into
    // the overlay before that item has a size, so parent.width can be 0.
    // The content then lays out at a negative width and the first frame is
    // oversized; reopening is normal because the overlay is already sized.
    property real hostWidth: 0
    // Prefer the host width. Before the host has been laid out (hostWidth 0),
    // use the popup's parent if it is sized; the parent is the overlay, which
    // is normally the full window. The remaining 650 fallback is only for an
    // isolated popup with no host and no sized parent.
    readonly property real panelWidth: Math.min(650, Math.max(320,
        hostWidth > 0 ? hostWidth - Theme.spaceXl * 2
                      : (parent && parent.width > 0
                         ? parent.width - Theme.spaceXl * 2
                         : 650)))
    readonly property real panelContentWidth: Math.max(0,
        panelWidth - leftPadding - rightPadding)

    signal dismissed()

    modal: true
    // Do not use the platform dim: NotificationCenter renders the product
    // scrim/blur behind this dialog.
    dim: false
    width: panelWidth
    padding: Theme.spaceXl
    closePolicy: Popup.CloseOnEscape
    transformOrigin: Item.Center

    enter: Transition {
        NumberAnimation {
            property: "opacity"
            from: 0
            to: 1
            duration: 160
        }
        NumberAnimation {
            property: "scale"
            from: 0.96
            to: 1
            duration: 220
            easing.type: Easing.OutCubic
        }
    }

    exit: Transition {
        NumberAnimation {
            property: "opacity"
            to: 0
            duration: 120
        }
    }

    function centerInParent() {
        if (!parent) {
            return
        }
        x = Math.round((parent.width - width) / 2)
        y = Math.round((parent.height - height) / 2)
    }

    onOpened: {
        centerInParent()
        if (typeof notificationSound !== "undefined") {
            notificationSound.play(tone === "danger" ? "critical"
                                  : (tone === "warning" ? "warning" : "info"))
        }
        if (actionButton.visible) {
            actionButton.forceActiveFocus(Qt.OtherFocusReason)
        }
        else {
            closeButton.forceActiveFocus(Qt.OtherFocusReason)
        }
    }
    onWidthChanged: if (visible) centerInParent()
    onHeightChanged: if (visible) centerInParent()

    background: Rectangle {
        color: Theme.panel
        radius: Theme.radiusM
        border.width: 2
        border.color: dialog.accent
    }

    contentItem: ColumnLayout {
        width: dialog.panelContentWidth
        spacing: Theme.spaceM

        RowLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceM

            Label {
                text: Theme.noticeIcon(dialog.tone)
                color: dialog.accent
                font.pointSize: Theme.fontTitle
                font.bold: true
            }

            Label {
                Layout.fillWidth: true
                text: dialog.notice && dialog.notice.title
                      ? String(dialog.notice.title) : ""
                color: dialog.accent
                font.pointSize: Theme.fontTitle
                font.bold: true
                wrapMode: Text.Wrap
            }
        }

        SelectableText {
            Layout.fillWidth: true
            visible: !!(dialog.notice && dialog.notice.text)
            text: dialog.notice && dialog.notice.text
                  ? String(dialog.notice.text) : ""
            color: Theme.text
            font.pointSize: Theme.fontBody
            wrapMode: TextEdit.Wrap
        }

        SelectableText {
            Layout.fillWidth: true
            visible: !!(dialog.notice && dialog.notice.detail)
            text: dialog.notice && dialog.notice.detail
                  ? String(dialog.notice.detail) : ""
            color: Theme.textMuted
            font.pointSize: Theme.fontSmall
            wrapMode: TextEdit.Wrap
        }
    }

    footer: Item {
        width: dialog.panelContentWidth
        implicitHeight: footerRow.implicitHeight + Theme.spaceM * 2

        RowLayout {
            id: footerRow
            anchors.fill: parent
            anchors.leftMargin: Theme.spaceM
            anchors.topMargin: Theme.spaceM
            anchors.bottomMargin: Theme.spaceM
            anchors.rightMargin: Theme.spaceXl
            spacing: Theme.spaceM

            Item { Layout.fillWidth: true }

            LegionButton {
                id: closeButton
                kind: "secondary"
                text: qsTr("Закрыть")
                onClicked: dialog.close()
            }

            LegionButton {
                id: actionButton
                visible: !!(dialog.notice && dialog.notice.actionText)
                kind: "primary"
                text: dialog.notice && dialog.notice.actionText
                      ? String(dialog.notice.actionText) : ""
                onClicked: {
                    var action = dialog.notice ? dialog.notice.action : null
                    dialog.close()
                    if (typeof action === "function") {
                        action()
                    }
                }
            }
        }
    }

    onClosed: dismissed()
}
