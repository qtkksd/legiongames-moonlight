import QtQuick 2.9
import QtQuick.Controls 2.2
import QtQuick.Layouts 1.3

import "Theme.js" as Theme

// One computer row on the product "Компьютеры" page. Only the machine of the
// active club lease is streamable; every other discovered host is
// inventory-only, so a reachable PC can never bypass the session/billing flow.
// The page enforces this in activateComputer(); the card only renders it.
Rectangle {
    id: card

    property string computerName: ""
    property string uuid: ""
    property string address: ""
    property string clubName: ""
    property bool online: false
    property bool paired: false
    property bool wakeable: false
    property bool statusUnknown: false
    property bool legion: false
    property bool currentSession: false
    property bool hovered: false

    signal activated()
    signal forget()

    implicitHeight: Math.max(64, content.implicitHeight + Theme.spaceL * 2)
    height: implicitHeight
    radius: Theme.radiusM
    color: currentSession ? "#1f1414" : Theme.panel
    property color borderColor: (currentSession || hovered) ? Theme.accent : Theme.line
    border.width: currentSession ? 2 : 1
    border.color: borderColor

    Behavior on borderColor {
        ColorAnimation { duration: 180; easing.type: Easing.OutCubic }
    }

    MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onEntered: card.hovered = true
        onExited: card.hovered = false
        onClicked: card.activated()
    }

    RowLayout {
        id: content

        anchors.fill: parent
        anchors.margins: Theme.spaceL
        spacing: Theme.spaceS

        Label {
            Layout.preferredWidth: 200
            Layout.minimumWidth: 0
            text: card.computerName.length > 0
                  ? card.computerName
                  : qsTr("Компьютер")
            color: Theme.text
            font.pointSize: Theme.fontSubtitle
            font.bold: true
            elide: Text.ElideRight
        }

        Label {
            Layout.preferredWidth: 110
            text: card.legion ? qsTr("LegionGames") : qsTr("LAN")
            color: card.legion ? Theme.accent : Theme.textMuted
            font.pointSize: Theme.fontBody
            elide: Text.ElideRight
        }

        Label {
            Layout.fillWidth: true
            Layout.minimumWidth: 0
            text: {
                if (card.legion) {
                    return card.clubName.length > 0 ? card.clubName : "—"
                }
                return card.address.length > 0 ? card.address : "—"
            }
            color: Theme.textMuted
            font.pointSize: Theme.fontSmall
            elide: Text.ElideRight
        }

        StatusPill {
            Layout.preferredWidth: 90
            Layout.alignment: Qt.AlignVCenter
            text: {
                if (card.statusUnknown) {
                    return qsTr("Поиск")
                }
                return card.online ? qsTr("В сети") : qsTr("Не в сети")
            }
            tone: card.statusUnknown ? "neutral"
                                     : (card.online ? "good" : "bad")
        }

        StatusPill {
            Layout.preferredWidth: 100
            Layout.alignment: Qt.AlignVCenter
            visible: !card.statusUnknown
            text: card.paired ? qsTr("Сопряжён") : qsTr("Не сопряжён")
            tone: card.paired ? "good" : "warn"
        }

        Item {
            Layout.preferredWidth: 80
            Layout.fillHeight: true

            LegionButton {
                anchors.fill: parent
                kind: "secondary"
                compact: true
                text: qsTr("Забыть")
                onClicked: card.forget()
            }
        }
    }
}
