import QtQuick 2.0
import QtQuick.Controls 2.5

import "legion"
import "legion/Theme.js" as Theme

// Product dialog base. It keeps the native Dialog behavior (modal overlay,
// standard buttons, focus restoration) but replaces the platform/default
// Moonlight chrome with the dark/red LegionGames panel and our button style.
Dialog {
    id: dialog

    modal: true
    dim: true
    anchors.centerIn: Overlay.overlay
    width: Math.min(560, Overlay.overlay
                    ? Overlay.overlay.width - Theme.spaceXxl * 2 : 560)
    padding: Theme.spaceXl

    // Match the notification host: dim plus a blurred snapshot of the page
    // behind the dialog, with the solid scrim as the fallback.
    Overlay.modal: ModalBackdrop {
        active: true
        backgroundSource: typeof stackView !== "undefined" ? stackView : null
    }

    background: NeonFrame {
        highlighted: true
        flicker: false
    }

    header: Item {
        implicitHeight: dialog.title.length > 0
                        ? titleLabel.implicitHeight + Theme.spaceM : 0
        visible: dialog.title.length > 0

        Label {
            id: titleLabel
            anchors.left: parent.left
            anchors.right: parent.right
            text: dialog.title
            color: Theme.text
            font.pointSize: Theme.fontTitle
            font.bold: true
            elide: Text.ElideRight
        }
    }

    footer: LegionDialogButtonBox {
        width: dialog.availableWidth
        standardButtons: dialog.standardButtons
    }

    onClosed: {
        // We must force focus back to the last item. If we don't,
        // gamepad and keyboard navigation will break after a
        // dialog appears.
        stackView.forceActiveFocus()
    }
}
