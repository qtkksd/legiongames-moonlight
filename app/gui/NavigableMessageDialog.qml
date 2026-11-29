import QtQuick 2.0
import QtQuick.Controls 2.2
import QtQuick.Layouts 1.2

import "legion"
import "legion/Theme.js" as Theme

NavigableDialog {
    id: dialog

    property alias text: dialogLabel.dialogText
    property alias showSpinner: dialogSpinner.visible
    property alias imageSrc: dialogImage.source

    property string helpText
    property string helpUrl : "https://github.com/moonlight-stream/moonlight-docs/wiki/Troubleshooting"
    property string helpTextSeparator : " "

    onOpened: {
        // Keep keyboard focus usable without painting the Tab-style focus ring
        // on the initial button; the ring appears only after real Tab focus.
        if (dialogButtonBox.count > 0) {
            dialogButtonBox.itemAt(dialogButtonBox.count - 1)
                .forceActiveFocus(Qt.OtherFocusReason)
        }
    }

    RowLayout {
        spacing: Theme.spaceL

        BusyIndicator {
            id: dialogSpinner
            visible: false
            running: visible
            Layout.preferredWidth: 44
            Layout.preferredHeight: 44
        }

        Rectangle {
            id: dialogBadge
            visible: !dialog.showSpinner
            Layout.preferredWidth: 44
            Layout.preferredHeight: 44
            radius: width / 2
            color: Theme.panelAlt
            border.width: 1
            border.color: Theme.accent

            Image {
                id: dialogImage
                anchors.fill: parent
                anchors.margins: 8
                fillMode: Image.PreserveAspectFit
                visible: source.toString().length > 0
            }

            Label {
                anchors.centerIn: parent
                visible: !dialogImage.visible
                text: (dialog.standardButtons & Dialog.Yes) ? "?" : "!"
                color: Theme.accent
                font.pointSize: Theme.fontTitle
                font.bold: true
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: Theme.spaceXs

            Label {
                text: qsTr("LEGIONGAMES")
                color: Theme.accent
                font.pointSize: Theme.fontSmall
                font.bold: true
                font.letterSpacing: 1.5
            }

            Label {
                property string dialogText

                id: dialogLabel
                text: dialogText + ((dialog.helpText && (dialog.standardButtons & Dialog.Help))
                                    ? (dialog.helpTextSeparator + dialog.helpText) : "")
                color: Theme.text
                font.pointSize: Theme.fontBody
                wrapMode: Text.Wrap
                elide: Label.ElideRight

                // Cap the width so the dialog doesn't grow horizontally forever.
                // This will cause word wrap to kick in.
                Layout.fillWidth: true
                Layout.maximumWidth: 420
                Layout.maximumHeight: 400
            }
        }
    }

    footer: LegionDialogButtonBox {
        id: dialogButtonBox
        width: dialog.availableWidth
        standardButtons: dialog.standardButtons

        onHelpRequested: {
            Qt.openUrlExternally(dialog.helpUrl)
            dialog.close()
        }
    }
}
