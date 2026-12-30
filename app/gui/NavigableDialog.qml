import QtQuick 2.0
import QtQuick.Controls 2.5

import "legion"
import "legion/Theme.js" as Theme

// Product dialog base. It keeps the native Dialog behavior (modal overlay,
// standard buttons, accept/reject, focus restoration) but renders the same
// panel as the product notice popup: one blurred backdrop per open, the
// LegionGames frame with a tone-colored outline, a colored heading and the
// product footer.
Dialog {
    id: dialog

    // Panel tone. Empty means the brand accent; danger/warning/success/info
    // reuse the notice palette so an error dialog has the same outline as a
    // danger notice.
    property string tone: ""

    // A destructive confirmation focuses the safe button instead of the
    // affirmative one, so Enter cannot delete or revoke anything by accident.
    property bool destructive: false

    readonly property color accentColor: tone.length > 0 ? Theme.noticeColor(tone)
                                                        : Theme.accent

    // Stable width source. Sizing from Overlay.overlay races the first open:
    // the popup is reparented into an overlay that is not laid out yet, so the
    // width binding reads 0, falls back to 650, and only the second open gets
    // the real size. That is the same first-frame bug fixed for NoticePopup in
    // 77907005 ("fix(ui): size notification popups without the overlay race"),
    // which switched that panel to a stable width supplied by its host.
    // stackView is the shell content host and is already sized when a dialog
    // opens; parent.width is only used when stackView is unavailable (classic
    // Moonlight contexts and isolated component tests) and is actually sized.
    readonly property real hostWidth: (typeof stackView !== "undefined"
                                       && stackView && stackView.width > 0)
                                      ? stackView.width
                                      : (parent && parent.width > 0
                                         ? parent.width
                                         : 0)
    readonly property real panelWidth: hostWidth > 0
                                       ? Math.min(650, Math.max(320,
                                           hostWidth - Theme.spaceXxl * 2))
                                       : 650
    readonly property real panelContentWidth: Math.max(0,
                                        panelWidth - leftPadding - rightPadding)

    modal: true
    // The custom ModalBackdrop below is only shown while the platform dim is
    // enabled; dim: false hides the whole Overlay.modal item on Qt 5/6.
    dim: true
    // Centering still follows the overlay; only the width comes from hostWidth.
    anchors.centerIn: Overlay.overlay
    width: panelWidth
    padding: Theme.spaceXl
    // Confirmations dismiss on Escape only, like the notice popup. A stray
    // click on the scrim must not cancel a confirmation.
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

    // One backdrop owned by the base dialog, active while the dialog is on
    // screen so the snapshot is taken on every open. Keyed on visible rather
    // than opened: "opened" only becomes true after the enter transition has
    // finished, which would fade the scrim in 220 ms late.
    Overlay.modal: ModalBackdrop {
        active: dialog.visible
        backgroundSource: typeof stackView !== "undefined" ? stackView : null
    }

    background: NeonFrame {
        highlighted: true
        flicker: false
        borderColor: dialog.accentColor
    }

    header: Item {
        implicitHeight: dialog.title.length > 0
                        ? Theme.spaceXl + titleLabel.implicitHeight + Theme.spaceM : 0
        visible: dialog.title.length > 0

        Label {
            id: titleLabel
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.leftMargin: Theme.spaceXl
            anchors.rightMargin: Theme.spaceXl
            anchors.topMargin: Theme.spaceXl
            text: dialog.title
            color: dialog.accentColor
            font.pointSize: Theme.fontTitle
            font.bold: true
            wrapMode: Text.Wrap
        }
    }

    footer: LegionDialogButtonBox {
        width: dialog.panelContentWidth
        standardButtons: dialog.standardButtons
    }

    function standardButtonOrNull(role) {
        if (!dialog.standardButton) {
            return null
        }
        return dialog.standardButton(role)
    }

    function affirmativeButton() {
        return standardButtonOrNull(Dialog.Yes) || standardButtonOrNull(Dialog.Ok)
    }

    function safeButton() {
        return standardButtonOrNull(Dialog.No) || standardButtonOrNull(Dialog.Cancel)
    }

    // The dialog body must share the panel width; a body declared by a call
    // site is otherwise laid out at its own implicit width.
    function applyContentWidth() {
        if (dialog.contentItem) {
            dialog.contentItem.width = dialog.panelContentWidth
        }
    }

    // One filled primary action (the affirmative one), the rest secondary.
    // Help is never a primary action.
    function styleFooter() {
        var affirmative = affirmativeButton()
        if (affirmative) {
            affirmative.kind = "primary"
        }
    }

    function focusInitialButton() {
        var target = dialog.destructive ? safeButton() : affirmativeButton()
        if (!target) {
            target = safeButton() || affirmativeButton()
        }
        if (target) {
            target.forceActiveFocus(Qt.OtherFocusReason)
        }
    }

    // Styling runs on aboutToShow and again on opened: a call site may override
    // either handler (custom input focus, spinner setup), and neither override
    // may skip the footer kind or the body width. Both calls are idempotent.
    // Styling also runs as soon as the dialog becomes visible: a call site may
    // override aboutToShow (the network-test dialog does), and the footer and
    // body width must still be correct on the first frame.
    onVisibleChanged: {
        if (visible) {
            applyContentWidth()
            styleFooter()
        }
    }

    onAboutToShow: {
        applyContentWidth()
        styleFooter()
    }

    onOpened: {
        applyContentWidth()
        styleFooter()
        focusInitialButton()
    }

    // hostWidth can still settle after aboutToShow (the host or the parent is
    // laid out later on the very first frame), so the panel width, and with it
    // the body width, is recomputed whenever it changes.
    onWidthChanged: if (visible) applyContentWidth()

    // We must force focus back to the last item. If we don't,
    // gamepad and keyboard navigation will break after a
    // dialog appears.
    onClosed: {
        if (typeof stackView !== "undefined") {
            stackView.forceActiveFocus()
        }
    }
}
