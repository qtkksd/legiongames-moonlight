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

    // The base dialog renders its own header above the body. The message body
    // owns the heading here so the title, body and help text share one column
    // and one spacing rhythm, like the product notice popup.
    header: null

    contentItem: ColumnLayout {
        width: dialog.availableWidth
        spacing: Theme.spaceM

        Label {
            id: dialogTitle
            Layout.fillWidth: true
            visible: dialog.title.length > 0
            text: dialog.title
            color: dialog.accentColor
            font.pointSize: Theme.fontTitle
            font.bold: true
            wrapMode: Text.Wrap
        }

        // No placeholder badge and no reserved space: the spinner occupies a
        // row only while a long operation is actually running.
        BusyIndicator {
            id: dialogSpinner
            visible: false
            running: visible
            Layout.alignment: Qt.AlignLeft
            Layout.preferredWidth: 36
            Layout.preferredHeight: 36
        }

        // Optional result image (network test outcome). Sits on its own row,
        // left aligned, and disappears with no gap when no source is set.
        Image {
            id: dialogImage
            Layout.alignment: Qt.AlignLeft
            Layout.preferredWidth: 36
            Layout.preferredHeight: 36
            fillMode: Image.PreserveAspectFit
            visible: source.toString().length > 0
        }

        SelectableText {
            property string dialogText

            id: dialogLabel
            Layout.fillWidth: true
            visible: dialogText.length > 0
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
