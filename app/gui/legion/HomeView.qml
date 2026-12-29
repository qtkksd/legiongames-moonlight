import QtQuick 2.9
import QtQuick.Controls 2.2
import QtQuick.Layouts 1.3

import AutoUpdateChecker 1.0

import "Api.js" as Api
import "Theme.js" as Theme
import ".."

// Status root: the active session, the queue, or "выберите клуб".
LegionView {
    id: home

    property int remaining: 0
    property string trackedSessionId: ""

    readonly property var session: shell ? shell.session : null
    readonly property var queueEntry: shell ? shell.queueEntry : null
    readonly property var wallet: shell ? shell.wallet : []
    readonly property var catalog: shell ? shell.catalog : []
    readonly property string updatedAt: shell ? shell.catalogAt : ""
    readonly property bool stale: Theme.isStale(updatedAt.length > 0 ? updatedAt : catalogUpdatedAt)
    readonly property bool offline: appState === "offline"
    readonly property var freeClubs: {
        var result = []
        for (var i = 0; i < catalog.length && result.length < 3; i++) {
            if (Api.isClubOpen(catalog[i]) && Number(catalog[i].free_units || 0) > 0) {
                result.push(catalog[i])
            }
        }
        return result
    }

    function activate() {
        if (shell) {
            shell.refreshSession()
            shell.refreshQueue()
            shell.refreshWallet()
            if (shell.catalog.length === 0) {
                shell.loadCatalog(false)
            }
        }
        syncSession()
    }

    function focusFirst() {
        if (queueButton.visible) {
            queueButton.forceActiveFocus()
        }
        else if (openSessionButton.visible) {
            openSessionButton.forceActiveFocus()
        }
        else if (primaryAction.visible) {
            primaryAction.forceActiveFocus()
        }
    }

    function syncSession() {
        if (!session) {
            remaining = 0
            trackedSessionId = ""
            return
        }
        if (String(session.id) !== trackedSessionId) {
            trackedSessionId = String(session.id)
            remaining = Number(session.remaining_seconds || 0)
        }
    }

    Connections {
        target: home.shell
        ignoreUnknownSignals: true
        function onSessionChanged() {
            home.syncSession()
        }
    }

    Timer {
        interval: 1000
        repeat: true
        running: home.remaining > 0
        onTriggered: home.remaining = Math.max(0, home.remaining - 1)
    }

    PageHeader {
        id: header
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: Theme.spaceXl
        title: qsTr("Главная")
        subtitle: home.handle.length > 0 ? qsTr("Аккаунт %1").arg(home.handle) : qsTr("Аккаунт")
    }

    ScrollView {
        anchors.top: header.bottom
        anchors.topMargin: Theme.spaceL
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.leftMargin: Theme.spaceXl
        anchors.rightMargin: Theme.spaceXl
        anchors.bottomMargin: Theme.spaceL
        clip: true
        ScrollBar.horizontal.policy: ScrollBar.AlwaysOff

        Column {
            id: body
            width: parent.width
            spacing: Theme.spaceL

            // ---- update notice ------------------------------------------
            NeonFrame {
                width: parent.width
                visible: AutoUpdateChecker.updateAvailable ||
                         AutoUpdateChecker.netbirdUpdateAvailable
                height: updateNotice.implicitHeight + Theme.spaceXl * 2
                highlighted: true
                flicker: true

                ColumnLayout {
                    id: updateNotice
                    anchors.fill: parent
                    anchors.margins: Theme.spaceXl
                    spacing: Theme.spaceS

                    Label {
                        Layout.fillWidth: true
                        text: qsTr("Доступны обновления")
                        color: Theme.text
                        font.pointSize: Theme.fontTitle
                        font.bold: true
                    }

                    Label {
                        Layout.fillWidth: true
                        visible: AutoUpdateChecker.streamActive
                        text: qsTr("Обновления можно установить только после завершения игры.")
                        color: Theme.warning
                        font.pointSize: Theme.fontSmall
                        wrapMode: Text.Wrap
                    }

                    Label {
                        Layout.fillWidth: true
                        visible: AutoUpdateChecker.updateAvailable
                        text: AutoUpdateChecker.updateVersion.length > 0
                              ? qsTr("Moonlight: версия %1 уже готова к установке.")
                                    .arg(AutoUpdateChecker.updateVersion)
                              : qsTr("Moonlight: новая версия уже готова к установке.")
                        color: Theme.textMuted
                        font.pointSize: Theme.fontBody
                        wrapMode: Text.Wrap
                    }

                    Label {
                        Layout.fillWidth: true
                        visible: AutoUpdateChecker.updateAvailable &&
                                 AutoUpdateChecker.moonlightInstalling
                        text: qsTr("Загрузка и установка Moonlight…")
                        color: Theme.text
                        font.pointSize: Theme.fontSmall
                    }

                    Label {
                        Layout.fillWidth: true
                        visible: AutoUpdateChecker.updateAvailable &&
                                 AutoUpdateChecker.moonlightUpdateError.length > 0
                        text: AutoUpdateChecker.moonlightUpdateError
                        color: Theme.warning
                        font.pointSize: Theme.fontSmall
                        wrapMode: Text.Wrap
                    }

                    LegionButton {
                        kind: "primary"
                        visible: AutoUpdateChecker.updateAvailable
                        enabled: !AutoUpdateChecker.streamActive &&
                                 !AutoUpdateChecker.moonlightInstalling
                        text: AutoUpdateChecker.moonlightInstalling
                              ? qsTr("Установка…")
                              : (AutoUpdateChecker.updateVersion.length > 0
                                 ? qsTr("Обновить Moonlight %1")
                                       .arg(AutoUpdateChecker.updateVersion)
                                 : qsTr("Обновить Moonlight"))
                        onClicked: AutoUpdateChecker.installUpdate(AutoUpdateChecker.updateUrl)
                    }

                    Label {
                        Layout.fillWidth: true
                        visible: AutoUpdateChecker.netbirdUpdateAvailable
                        text: {
                            var current = String(AutoUpdateChecker.netbirdCurrentVersion || "—")
                            var latest = String(AutoUpdateChecker.netbirdLatestVersion || "")
                            var line = latest.length > 0
                                    ? qsTr("NetBird: установлено %1, доступно %2.")
                                          .arg(current).arg(latest)
                                    : qsTr("NetBird: установлено %1.").arg(current)
                            if (AutoUpdateChecker.netbirdUpdateRequired) {
                                line = qsTr("Требуется обновление NetBird. ") + line
                            }
                            return line
                        }
                        color: Theme.textMuted
                        font.pointSize: Theme.fontBody
                        wrapMode: Text.Wrap
                    }

                    Label {
                        Layout.fillWidth: true
                        visible: AutoUpdateChecker.netbirdUpdateAvailable &&
                                 AutoUpdateChecker.netbirdInstalling
                        text: AutoUpdateChecker.netbirdMessage.length > 0
                              ? AutoUpdateChecker.netbirdMessage
                              : qsTr("Установка NetBird…")
                        color: Theme.text
                        font.pointSize: Theme.fontSmall
                        wrapMode: Text.Wrap
                    }

                    Label {
                        Layout.fillWidth: true
                        visible: AutoUpdateChecker.netbirdUpdateAvailable &&
                                 AutoUpdateChecker.netbirdError.length > 0
                        text: AutoUpdateChecker.netbirdError
                        color: Theme.warning
                        font.pointSize: Theme.fontSmall
                        wrapMode: Text.Wrap
                    }

                    LegionButton {
                        kind: "primary"
                        visible: AutoUpdateChecker.netbirdUpdateAvailable
                        enabled: !AutoUpdateChecker.streamActive &&
                                 !AutoUpdateChecker.netbirdInstalling
                        text: AutoUpdateChecker.netbirdInstalling
                              ? qsTr("Установка…")
                              : qsTr("Обновить NetBird")
                        onClicked: AutoUpdateChecker.installNetbirdUpdate()
                    }
                }
            }

            // ---- primary panel ------------------------------------------
            NeonFrame {
                width: parent.width
                height: primaryColumn.implicitHeight + Theme.spaceXl * 2
                highlighted: true
                flicker: true

                ColumnLayout {
                    id: primaryColumn
                    anchors.fill: parent
                    anchors.margins: Theme.spaceXl
                    spacing: Theme.spaceM

                    RowLayout {
                        Layout.fillWidth: true

                        Label {
                            Layout.fillWidth: true
                            text: {
                                if (home.session) {
                                    return home.clubLabel(home.session.club_id)
                                }
                                if (home.queueEntry) {
                                    return home.clubLabel(home.queueEntry.club_id)
                                }
                                return qsTr("Выберите клуб, чтобы начать")
                            }
                            color: Theme.text
                            font.pointSize: Theme.fontHeader
                            font.bold: true
                            elide: Text.ElideRight
                        }

                        StatusPill {
                            visible: home.session !== null
                            text: Api.sessionStatusText(home.session ? home.session.status : "")
                            tone: Api.sessionTone(home.session ? home.session.status : "")
                        }

                        StatusPill {
                            visible: home.session === null && home.queueEntry !== null
                            text: Api.queueStatusText(home.queueEntry)
                            tone: Api.queueTone(home.queueEntry)
                        }
                    }

                    // Active session
                    ColumnLayout {
                        Layout.fillWidth: true
                        visible: home.session !== null
                        spacing: Theme.spaceS

                        RowLayout {
                            spacing: Theme.spaceXl

                            ColumnLayout {
                                spacing: 0

                                Label {
                                    text: Theme.clock(home.remaining)
                                    color: Theme.text
                                    font.pointSize: 40
                                    font.bold: true
                                }

                                Label {
                                    text: qsTr("осталось")
                                    color: Theme.textMuted
                                    font.pointSize: Theme.fontSmall
                                }
                            }

                            ColumnLayout {
                                spacing: 2

                                Label {
                                    text: home.session && home.session.pc && home.session.pc.name
                                          ? qsTr("Компьютер: %1").arg(home.session.pc.name)
                                          : qsTr("Компьютер готовится")
                                    color: Theme.text
                                    font.pointSize: Theme.fontBody
                                }

                                Label {
                                    text: qsTr("Остаток времени и списание считает сервер.")
                                    color: Theme.textMuted
                                    font.pointSize: Theme.fontSmall
                                }

                                Label {
                                    visible: home.session && home.session.code
                                    text: home.session && home.session.code
                                          ? qsTr("Код подключения: %1").arg(home.session.code)
                                          : ""
                                    color: Theme.textDim
                                    font.pointSize: Theme.fontSmall
                                }
                            }
                        }
                    }

                    // Queue
                    ColumnLayout {
                        Layout.fillWidth: true
                        visible: home.session === null && home.queueEntry !== null
                        spacing: Theme.spaceS

                        Label {
                            text: home.queueEntry
                                  ? qsTr("Место в очереди: %1").arg(home.queueEntry.position || "—")
                                  : ""
                            color: Theme.text
                            font.pointSize: Theme.fontTitle
                            font.bold: true
                        }

                        Label {
                            text: home.queueEntry && home.queueEntry.status === "notified"
                                  ? qsTr("Слот готов. Успейте подключиться, пока не истекло время.")
                                  : qsTr("Когда слот освободится, у вас будет 10 минут на подключение.")
                            color: Theme.textMuted
                            font.pointSize: Theme.fontBody
                            wrapMode: Text.Wrap
                        }
                    }

                    // No session, no queue
                    ColumnLayout {
                        Layout.fillWidth: true
                        visible: home.session === null && home.queueEntry === null
                        spacing: Theme.spaceS

                        Label {
                            text: qsTr("Свободные клубы обновлены %1").arg(Theme.ageText(home.updatedAt))
                            color: home.stale ? Theme.warning : Theme.textMuted
                            font.pointSize: Theme.fontBody
                        }

                        Column {
                            Layout.fillWidth: true
                            spacing: Theme.spaceS

                            Repeater {
                                model: home.freeClubs

                                delegate: Rectangle {
                                    width: parent.width
                                    height: 54
                                    radius: Theme.radiusS
                                    color: Theme.panelAlt
                                    border.width: 1
                                    border.color: Theme.line

                                    RowLayout {
                                        anchors.fill: parent
                                        anchors.leftMargin: Theme.spaceL
                                        anchors.rightMargin: Theme.spaceL
                                        spacing: Theme.spaceM

                                        Label {
                                            Layout.fillWidth: true
                                            text: modelData.name
                                            color: Theme.text
                                            font.pointSize: Theme.fontSubtitle
                                            font.bold: true
                                            elide: Text.ElideRight
                                        }

                                        Label {
                                            text: Theme.pricePerHour(modelData.price_per_hour)
                                            color: Theme.text
                                            font.pointSize: Theme.fontBody
                                        }

                                        StatusPill {
                                            text: Api.clubAvailabilityText(modelData)
                                            tone: Api.clubTone(modelData)
                                        }
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: home.openClub(modelData)
                                    }
                                }
                            }
                        }

                        EmptyState {
                            Layout.fillWidth: true
                            Layout.preferredHeight: implicitHeight
                            visible: home.freeClubs.length === 0
                            title: home.offline ? qsTr("Нет соединения")
                                                : qsTr("Пока нет свободных клубов")
                            text: home.offline
                                  ? qsTr("Список клубов обновится после подключения к сети.")
                                  : qsTr("Откройте список клубов, чтобы встать в очередь.")
                            actionText: qsTr("Все клубы")
                            onAction: home.goSection("clubs")
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceM

                        Item { Layout.fillWidth: true }

                        LegionButton {
                            visible: home.queueEntry !== null && home.session === null
                            kind: "secondary"
                            text: qsTr("Покинуть очередь")
                            onClicked: Api.leaveQueue(home.api, home.queueEntry.id)
                        }

                        LegionButton {
                            id: queueButton
                            visible: home.queueEntry !== null && home.session === null
                            kind: "primary"
                            text: home.queueEntry && home.queueEntry.status === "notified"
                                  ? qsTr("Подключиться")
                                  : qsTr("Открыть очередь")
                            onClicked: home.go("qrc:/gui/legion/QueueView.qml", {})
                        }

                        LegionButton {
                            visible: home.session !== null
                            kind: "secondary"
                            text: qsTr("Завершить")
                            onClicked: stopDialog.open()
                        }

                        LegionButton {
                            id: primaryAction
                            visible: home.session === null && home.queueEntry === null
                            kind: "primary"
                            focus: visible
                            text: qsTr("Все клубы")
                            onClicked: home.goSection("clubs")
                        }

                        LegionButton {
                            id: openSessionButton
                            visible: home.session !== null
                            kind: "primary"
                            text: home.session && home.session.status === "disconnected"
                                  ? qsTr("Подключиться снова")
                                  : qsTr("Открыть сессию")
                            onClicked: home.go("qrc:/gui/legion/SessionView.qml", {})
                        }
                    }
                }
            }

            // ---- wallet -------------------------------------------------
            Row {
                width: parent.width
                spacing: Theme.spaceL

                BalancePanel {
                    width: (parent.width - Theme.spaceL) / 3
                    title: qsTr("Всего на балансе")
                    balance: Api.totalBalance(home.wallet)
                    bonus: "0"
                    minutes: -1
                }

                NeonFrame {
                    width: parent.width - ((parent.width - Theme.spaceL) / 3) - Theme.spaceL
                    height: 88

                    RowLayout {
                        anchors.fill: parent
                        anchors.margins: Theme.spaceL
                        spacing: Theme.spaceM

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 2

                            Label {
                                text: qsTr("Кошелёк")
                                color: Theme.textMuted
                                font.pointSize: Theme.fontSmall
                            }

                            Label {
                                text: qsTr("Пополнение — в браузере, игра — сразу после оплаты")
                                color: Theme.text
                                font.pointSize: Theme.fontBody
                                wrapMode: Text.Wrap
                                Layout.fillWidth: true
                            }
                        }

                        LegionButton {
                            kind: "secondary"
                            text: qsTr("Пополнить")
                            onClicked: home.goSection("wallet")
                        }
                    }
                }
            }

            ErrorBanner {
                width: parent.width
                visible: home.stale && home.catalog.length > 0
                text: qsTr("Данные устарели. Обновите список.")
                detail: qsTr("Цены и доступность показаны по состоянию на %1.").arg(Theme.timeText(home.updatedAt))
                canRetry: true
                onRetry: {
                    if (home.shell) {
                        home.shell.loadCatalog(false)
                    }
                }
            }
        }
    }

    NavigableMessageDialog {
        id: stopDialog
        standardButtons: Dialog.Yes | Dialog.No
        text: qsTr("Завершить сессию? Списание остановится, остаток баланса сохранится.")
        onAccepted: {
            if (home.session) {
                Api.stopSession(home.api, home.session.id)
            }
        }
    }

    function clubLabel(clubId) {
        var name = shell ? shell.clubName(clubId) : ""
        return name.length > 0 ? name : qsTr("Клуб")
    }

    function openClub(club) {
        if (!club) {
            return
        }
        home.go("qrc:/gui/legion/ClubDetailView.qml",
                { slug: club.slug, clubId: club.id, name: club.name })
    }
}
