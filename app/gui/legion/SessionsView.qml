import QtQuick 2.9
import QtQuick.Controls 2.2
import QtQuick.Layouts 1.3

import "Api.js" as Api
import "Notice.js" as Notice
import "Theme.js" as Theme
import ".."

import ComputerManager 1.0
import ComputerModel 1.0

// Sessions: the live session/queue at the top and the finished-session history
// below it. History is read-only and comes from /app/v1/sessions/history.
LegionView {
    id: sessions

    readonly property var session: shell ? shell.session : null
    readonly property var queueEntry: shell ? shell.queueEntry : null
    readonly property bool hasLiveSession: session !== null &&
                                           session.status !== "expired" &&
                                           session.status !== "stopped"

    readonly property var history: shell ? shell.sessionHistory : []
    readonly property bool historyLoading: shell ? shell.sessionHistoryLoading : false
    readonly property string historyError: shell ? shell.sessionHistoryError : ""
    readonly property bool historyDjangoDown: Notice.isDjangoDown(historyError)

    property ComputerModel computerModel: createModel()

    function createModel() {
        var model = Qt.createQmlObject(
            'import ComputerModel 1.0; ComputerModel {}', parent, '')
        model.initialize(ComputerManager)
        return model
    }

    function leaseHostIndex() {
        var uuid = ""
        try {
            uuid = ComputerManager.legionLeaseHostUuid
                   ? String(ComputerManager.legionLeaseHostUuid()) : ""
        }
        catch (error) {
            uuid = ""
        }
        var address = ""
        if (sessions.session && sessions.session.pc) {
            address = sessions.session.pc.netbird_ip
                      ? String(sessions.session.pc.netbird_ip)
                      : (sessions.session.pc.ip ? String(sessions.session.pc.ip) : "")
        }
        return computerModel.indexOfHost(uuid, address)
    }

    function openActiveStream() {
        if (!sessions.session || sessions.session.status !== "active") {
            return
        }
        var index = leaseHostIndex()
        if (index < 0) {
            sessions.go("qrc:/gui/legion/SessionView.qml", {})
            return
        }
        sessions.go("qrc:/gui/legion/ComputerAppsView.qml", {
                        computerIndex: index,
                        computerName: sessions.session.pc && sessions.session.pc.name
                                      ? String(sessions.session.pc.name) : qsTr("Компьютер"),
                        computerUuid: "",
                        leaseId: String(sessions.session.id),
                        autostartDesktop: true
                    })
    }

    function stopActive() {
        if (!sessions.session) {
            return
        }
        // The server confirms the stop first; LegionShell tears the NetBird
        // profile down only after the session_stop response.
        Api.stopSession(sessions.api, sessions.session.id)
    }

    function activate() {
        if (shell) {
            shell.refreshSession()
            shell.refreshQueue()
        }
        loadHistory(false)
    }

    function loadHistory(force) {
        if (shell) {
            shell.refreshSessionHistory(force === true)
        }
    }

    function focusFirst() {
        if (openSessionButton.visible) {
            openSessionButton.forceActiveFocus()
        }
        else if (openQueueButton.visible) {
            openQueueButton.forceActiveFocus()
        }
        else {
            chooseClubButton.forceActiveFocus()
        }
    }

    PageHeader {
        id: header
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: Theme.spaceXl
        title: qsTr("Сессии")
        subtitle: qsTr("Текущая сессия, очередь и история")
    }

    LegionScrollView {
        anchors.top: header.bottom
        anchors.topMargin: Theme.spaceL
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.leftMargin: Theme.spaceXl
        anchors.rightMargin: Theme.spaceXl
        anchors.bottomMargin: Theme.spaceL

        Column {
            width: parent.width
            spacing: Theme.spaceL

            // ---- live state ----------------------------------------------
            NeonFrame {
                width: parent.width
                height: liveColumn.implicitHeight + Theme.spaceXl * 2
                highlighted: sessions.hasLiveSession || sessions.queueEntry !== null

                ColumnLayout {
                    id: liveColumn
                    anchors.fill: parent
                    anchors.margins: Theme.spaceXl
                    spacing: Theme.spaceS

                    Label {
                        Layout.fillWidth: true
                        text: sessions.hasLiveSession
                              ? qsTr("Активная сессия")
                              : (sessions.queueEntry !== null
                                 ? qsTr("Очередь")
                                 : qsTr("Нет активных сессий"))
                        color: Theme.text
                        font.pointSize: Theme.fontTitle
                        font.bold: true
                    }

                    Label {
                        Layout.fillWidth: true
                        visible: sessions.hasLiveSession
                        text: sessions.session
                              ? qsTr("%1 · %2")
                                    .arg(sessions.shell
                                         ? sessions.shell.clubName(sessions.session.club_id)
                                         : qsTr("Клуб"))
                                    .arg(Api.sessionStatusText(sessions.session.status))
                              : ""
                        color: Theme.textMuted
                        font.pointSize: Theme.fontBody
                        wrapMode: Text.Wrap
                    }

                    Label {
                        Layout.fillWidth: true
                        visible: sessions.hasLiveSession === false && sessions.queueEntry !== null
                        text: sessions.queueEntry
                              ? qsTr("%1 · место %2")
                                    .arg(sessions.shell
                                         ? sessions.shell.clubName(sessions.queueEntry.club_id)
                                         : qsTr("Клуб"))
                                    .arg(sessions.queueEntry.position || "—")
                              : ""
                        color: Theme.textMuted
                        font.pointSize: Theme.fontBody
                        wrapMode: Text.Wrap
                    }

                    Label {
                        Layout.fillWidth: true
                        visible: sessions.hasLiveSession === false && sessions.queueEntry === null
                        text: qsTr("Когда вы начнёте игру или встанете в очередь, " +
                                   "они появятся здесь.")
                        color: Theme.textMuted
                        font.pointSize: Theme.fontBody
                        wrapMode: Text.Wrap
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceM

                        LegionButton {
                            id: openSessionButton
                            visible: sessions.hasLiveSession
                            kind: "primary"
                            text: sessions.session && sessions.session.status === "active"
                                  ? qsTr("Открыть трансляцию")
                                  : (sessions.session && sessions.session.status === "disconnected"
                                     ? qsTr("Переподключиться")
                                     : qsTr("Открыть сессию"))
                            onClicked: {
                                if (sessions.session && sessions.session.status === "active") {
                                    sessions.openActiveStream()
                                }
                                else {
                                    sessions.go("qrc:/gui/legion/SessionView.qml", {})
                                }
                            }
                        }

                        LegionButton {
                            visible: sessions.session && sessions.session.status === "active"
                            kind: "secondary"
                            text: qsTr("Отключиться")
                            onClicked: stopDialog.open()
                        }

                        LegionButton {
                            id: openQueueButton
                            visible: sessions.hasLiveSession === false && sessions.queueEntry !== null
                            kind: "primary"
                            text: qsTr("Открыть очередь")
                            onClicked: sessions.go("qrc:/gui/legion/QueueView.qml", {})
                        }

                        LegionButton {
                            id: chooseClubButton
                            visible: sessions.hasLiveSession === false && sessions.queueEntry === null
                            kind: "primary"
                            text: qsTr("Выбрать клуб")
                            onClicked: sessions.goSection("clubs")
                        }

                        Item { Layout.fillWidth: true }
                    }
                }
            }

            // ---- history -------------------------------------------------
            NeonFrame {
                width: parent.width
                height: historyColumn.implicitHeight + Theme.spaceXl * 2

                ColumnLayout {
                    id: historyColumn
                    anchors.fill: parent
                    anchors.margins: Theme.spaceXl
                    spacing: Theme.spaceS

                    Label {
                        Layout.fillWidth: true
                        text: qsTr("История сессий")
                        color: Theme.text
                        font.pointSize: Theme.fontTitle
                        font.bold: true
                    }

                    BusyIndicator {
                        Layout.alignment: Qt.AlignHCenter
                        running: sessions.historyLoading
                        visible: running
                    }

                    Label {
                        Layout.fillWidth: true
                        visible: !sessions.historyLoading && sessions.history.length === 0
                        text: qsTr("История пока пуста.")
                        color: Theme.textMuted
                        font.pointSize: Theme.fontBody
                        wrapMode: Text.Wrap
                    }

                    Item {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 24
                        visible: sessions.history.length > 0

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: Theme.spaceM
                            anchors.rightMargin: Theme.spaceM
                            spacing: Theme.spaceM

                            Label {
                                Layout.fillWidth: true
                                text: qsTr("Клуб")
                                color: Theme.textDim
                                font.pointSize: Theme.fontSmall
                                font.bold: true
                            }

                            Label {
                                Layout.preferredWidth: 64
                                text: qsTr("Дата")
                                color: Theme.textDim
                                font.pointSize: Theme.fontSmall
                                font.bold: true
                            }

                            Label {
                                Layout.preferredWidth: 128
                                text: qsTr("Начало – конец")
                                color: Theme.textDim
                                font.pointSize: Theme.fontSmall
                                font.bold: true
                                elide: Text.ElideRight
                            }

                            Label {
                                Layout.preferredWidth: 110
                                text: qsTr("Длительность")
                                color: Theme.textDim
                                font.pointSize: Theme.fontSmall
                                font.bold: true
                                horizontalAlignment: Text.AlignRight
                                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                            }

                            Label {
                                Layout.preferredWidth: 100
                                text: qsTr("Стоимость")
                                color: Theme.textDim
                                font.pointSize: Theme.fontSmall
                                font.bold: true
                                horizontalAlignment: Text.AlignRight
                                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                            }
                        }
                    }

                    Repeater {
                        model: sessions.history

                        delegate: Rectangle {
                            Layout.fillWidth: true
                            height: 48
                            color: "transparent"

                            Rectangle {
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.bottom: parent.bottom
                                height: 1
                                color: Theme.line
                            }

                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: Theme.spaceM
                                anchors.rightMargin: Theme.spaceM
                                spacing: Theme.spaceM

                                Label {
                                    Layout.fillWidth: true
                                    text: modelData.club && modelData.club.name
                                          ? modelData.club.name
                                          : qsTr("Клуб")
                                    color: Theme.text
                                    font.pointSize: Theme.fontBody
                                    font.bold: true
                                    elide: Text.ElideRight
                                }

                                Label {
                                    Layout.preferredWidth: 64
                                    text: Theme.dateText(modelData.started_at)
                                    color: Theme.textMuted
                                    font.pointSize: Theme.fontSmall
                                }

                                Label {
                                    Layout.preferredWidth: 128
                                    text: Theme.timeRangeText(modelData.started_at,
                                                             modelData.ended_at)
                                    color: Theme.textMuted
                                    font.pointSize: Theme.fontSmall
                                    elide: Text.ElideRight
                                }

                                Label {
                                    Layout.preferredWidth: 110
                                    text: Theme.duration(Number(modelData.duration_seconds || 0))
                                    color: Theme.textMuted
                                    font.pointSize: Theme.fontSmall
                                    horizontalAlignment: Text.AlignRight
                                    Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                                }

                                Label {
                                    Layout.preferredWidth: 100
                                    text: modelData.spent !== null && modelData.spent !== undefined
                                          ? Theme.money(modelData.spent)
                                          : "—"
                                    color: Theme.text
                                    font.pointSize: Theme.fontBody
                                    font.bold: true
                                    horizontalAlignment: Text.AlignRight
                                    Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                                }
                            }
                        }
                    }

                    ErrorBanner {
                        Layout.fillWidth: true
                        visible: sessions.historyError.length > 0 &&
                                 !sessions.historyDjangoDown
                        text: Api.errorText(sessions.historyError, sessions.serverError)
                        detail: sessions.serverError
                        canRetry: true
                        onRetry: sessions.loadHistory(true)
                    }
                }
            }
        }
    }

    NavigableMessageDialog {
        id: stopDialog
        standardButtons: Dialog.Yes | Dialog.No
        text: qsTr("Отключиться от сессии? Списание остановится, остаток баланса " +
                   "сохранится.")
        onAccepted: sessions.stopActive()
    }
}
