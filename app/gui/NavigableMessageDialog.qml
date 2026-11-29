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
    // Kept for call-site compatibility. Help text is now its own muted,
    // selectable line instead of being appended to the message.
    property string helpTextSeparator : " "

    // Initial focus is owned by NavigableDialog: it targets the affirmative
    // action, and never Help or a destructive action.

    RowLayout {
        width: dialog.availableWidth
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
            border.color: dialog.accentColor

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
                color: dialog.accentColor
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

            SelectableText {
                property string dialogText

                id: dialogLabel
                Layout.fillWidth: true
                visible: text.length > 0
                text: dialogText
                color: Theme.text
                font.pointSize: Theme.fontBody
                wrapMode: TextEdit.Wrap
            }

            SelectableText {
                id: helpLabel
                Layout.fillWidth: true
                visible: !!(dialog.helpText && dialog.helpText.length > 0
                            && (dialog.standardButtons & Dialog.Help))
                text: dialog.helpText ? dialog.helpText : ""
                color: Theme.textMuted
                font.pointSize: Theme.fontSmall
                wrapMode: TextEdit.Wrap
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
