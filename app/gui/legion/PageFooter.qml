import QtQuick 2.9
import QtQuick.Controls 2.2
import QtQuick.Layouts 1.3

import "Theme.js" as Theme

// Shared product pagination footer: compact ghost arrows around a muted
// "Страница X из Y" label. Hidden when there is only one page.
Item {
    id: footer

    property int page: 0
    property int pageCount: 1
    property int pageSize: 10
    property int total: 0

    signal previous()
    signal next()

    implicitHeight: 48
    visible: pageCount > 1

    RowLayout {
        anchors.fill: parent
        spacing: Theme.spaceM

        Item { Layout.fillWidth: true }

        LegionButton {
            kind: "ghost"
            compact: true
            text: "‹"
            enabled: footer.page > 0
            onClicked: footer.previous()
        }

        Label {
            text: qsTr("Страница %1 из %2")
                .arg(footer.page + 1)
                .arg(footer.pageCount)
            color: Theme.textMuted
            font.pointSize: Theme.fontSmall
            horizontalAlignment: Text.AlignHCenter
        }

        LegionButton {
            kind: "ghost"
            compact: true
            text: "›"
            enabled: footer.page < footer.pageCount - 1
            onClicked: footer.next()
        }
    }
}
