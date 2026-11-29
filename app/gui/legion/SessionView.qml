import QtQuick 2.9
import QtQuick.Controls 2.2
import QtQuick.Layouts 1.3

import ComputerManager 1.0
import ComputerModel 1.0

import "Api.js" as Api
import "Theme.js" as Theme
import ".."

// Session control: creating, provisioning, connecting, active, disconnected,
// expired. The stream itself is the existing StreamSegue/AppView flow; this
// page only drives the authenticated connect material and the server state.
LegionView {
    id: sessionView

    property int remaining: 0
    property string trackedSessionId: ""
    property bool connecting: false
    property int connectProgress: 0
    property string connectStage: ""
    property string connectError: ""
    property bool stopping: false
    property bool summaryVisible: false
    property bool pendingStreamLaunch: false
    property int nowTick: 0
    property ComputerModel computerModel: createModel()

    readonly property var session: shell ? shell.session : null
    readonly property string status: session ? String(session.status) : ""
    readonly property bool hasSession: session !== null
    readonly property bool active: status === "active"
    readonly property bool pending: status === "pending"
    readonly property bool disconnected: status === "disconnected"
    readonly property bool finished: status === "expired" || status === "stopped"
    readonly property bool connectPending: api ? (api.connectPending === true) : false
    readonly property string clubName: session && shell ? shell.clubName(session.club_id) : qsTr("Клуб")
    readonly property string pcName: session && session.pc && session.pc.name
                                     ? String(session.pc.name) : qsTr("Компьютер")
    readonly property var walletRow: session && shell ? shell.walletFor(session.club_id) : null
    readonly property string pcLabel: {
        if (!session || !session.pc) {
            return qsTr("Компьютер: готовится")
        }
        if (session.pc.pc_number !== undefined &&
                session.pc.pc_number !== null &&
                String(session.pc.pc_number).length > 0) {
            return qsTr("Компьютер: ПК №%1").arg(session.pc.pc_number)
        }
        if (session.pc.ip) {
            return qsTr("Компьютер: %1").arg(session.pc.ip)
        }
        return qsTr("Компьютер: готовится")
    }

    // Active-session estimate: wallet minutes from the server, capped by the
    // club's closing time when the lease has one. The server remains
    // authoritative; this is a display estimate only.
    readonly property int walletSeconds: session ? Number(session.remaining_seconds || 0) : 0
    readonly property double clubCloseMs: {
        nowTick
        var raw = ""
        if (session) {
            raw = session.club_close_at
                  ? String(session.club_close_at)
                  : (session.schedule && session.schedule.close_at
                     ? String(session.schedule.close_at) : "")
        }
        if (!raw) {
            return -1
        }
        var parsed = Date.parse(raw)
        return isNaN(parsed) ? -1 : parsed
    }
    readonly property int closeSeconds: clubCloseMs > 0
                                           ? Math.max(0, Math.floor((clubCloseMs - Date.now()) / 1000))
                                           : -1
    readonly property int playSeconds: closeSeconds >= 0
                                         ? Math.min(walletSeconds, closeSeconds)
                                         : walletSeconds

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
        if (session && session.pc) {
            address = session.pc.netbird_ip
                      ? String(session.pc.netbird_ip)
                      : (session.pc.ip ? String(session.pc.ip) : "")
        }
        return computerModel.indexOfHost(uuid, address)
    }

    function openDesktopStream() {
        if (!active) {
            return false
        }
        var index = leaseHostIndex()
        if (index < 0) {
            showError("computer_not_found",
                      qsTr("Не удалось найти ПК активной сессии. Обновите список."),
                      "session_stream")
            return false
        }
        go("qrc:/gui/legion/ComputerAppsView.qml", {
               computerIndex: index,
               computerName: pcName,
               computerUuid: "",
               leaseId: String(session.id),
               autostartDesktop: true
           })
        return true
    }

    function activate() {
        summaryVisible = false
        stopping = false
        connectError = ""
        if (shell) {
            shell.refreshSession()
            shell.refreshWallet()
        }
        syncSession()

        // An active lease is controlled from this page, never re-connected.
        // Re-issuing /connect would return connect_material_consumed and the
        // shell would stop a perfectly usable session.
        if (active) {
            connecting = false
            connectStage = ""
            pendingStreamLaunch = false
            return
        }

        // The one-shot material may have arrived while another page was open,
        // or the app restarted mid-connect. The shell is the persistent owner;
        // resuming only re-emits it there.
        if (!connecting && ComputerManager.legionConnectBusy()) {
            // The flow survived the page change; show its progress again.
            connecting = true
            connectStage = qsTr("Подключаемся…")
        }
        else if (!connecting && connectPending) {
            connecting = true
            connectProgress = 0
            connectStage = qsTr("Продолжаем подключение…")
            if (!Api.resumeConnectMaterial(api, sessionView.session ? sessionView.session.id : "")) {
                connecting = false
                connectStage = ""
            }
        }
    }

    function focusFirst() {
        if (playButton.visible) {
            playButton.forceActiveFocus()
        }
        else if (connectButton.visible) {
            connectButton.forceActiveFocus()
        }
        else if (refreshButton.visible) {
            refreshButton.forceActiveFocus()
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

    function connectNow() {
        if (!session || connecting) {
            return
        }
        if (active) {
            // Never replay /connect for an active lease; enter the stream.
            openDesktopStream()
            return
        }
        connectError = ""
        connectProgress = 0

        // Prefer the vault-backed material over a second /connect: the server
        // issues it once per lease, and a re-request returns
        // connect_material_consumed and kills the session.
        if (connectPending && !ComputerManager.legionConnectBusy()) {
            connectStage = qsTr("Продолжаем подключение…")
            if (Api.resumeConnectMaterial(api, session.id)) {
                connecting = true
                return
            }
            connectProgress = 0
        }

        connectStage = qsTr("Получаем данные подключения…")
        connecting = true
        if (!Api.connectSession(api, session.id)) {
            connecting = false
            connectStage = ""
            connectError = qsTr("Не удалось получить данные подключения.")
        }
    }

    function openComputerList() {
        // The product shell owns navigation; main.qml's StackView id is not
        // visible from this page.
        goSection("computers")
    }

    function stop() {
        if (!session || stopping) {
            return
        }
        stopping = true
        // Keep the NetBird profile until the server confirms the stop; a
        // failed request must leave the active session usable.
        Api.stopSession(api, session.id)
    }

    Connections {
        target: sessionView.shell
        ignoreUnknownSignals: true
        function onSessionChanged() {
            sessionView.syncSession()
            if (sessionView.finished) {
                sessionView.summaryVisible = true
            }
            if (sessionView.pendingStreamLaunch && sessionView.active) {
                sessionView.pendingStreamLaunch = false
                Qt.callLater(function() {
                    sessionView.openDesktopStream()
                })
            }
        }
    }

    Connections {
        target: sessionView.api
        ignoreUnknownSignals: true

        function onResponse(op, data) {
            if (op === "session_stop") {
                sessionView.stopping = false
                ComputerManager.stopLegionConnect()
                sessionView.summaryVisible = true
                if (sessionView.shell) {
                    sessionView.shell.refreshSession(true)
                    sessionView.shell.refreshWallet(true)
                }
            }
            else if (op === "session_connect") {
                // LegionShell owns the connect command and forwards the
                // material to ComputerManager. This page only renders it.
                sessionView.connecting = true
                sessionView.connectStage = qsTr("Подключаем NetBird…")
            }
            else if (op === "session_reconnect") {
                sessionView.connectError = ""
                // Reconnect issues a fresh server-side cycle; the one-shot
                // material must be requested again (the old one is consumed or
                // stale).
                sessionView.connectNow()
            }
        }

        function onFailed(op, code, message) {
            if (op === "session_stop") {
                sessionView.stopping = false
                sessionView.showError(code, message, op)
                if (sessionView.shell) {
                    sessionView.shell.refreshSession(true)
                }
            }
            else if (op === "session_connect") {
                sessionView.connecting = false
                sessionView.connectStage = ""
                // connect_material_consumed is handled by LegionShell: it
                // clears the material and ends the unusable lease.
                sessionView.showError(code, message, op)
            }
            else if (op === "session_reconnect" || op === "session_current") {
                sessionView.showError(code, message, op)
            }
        }
    }

    Connections {
        target: ComputerManager

        function onLegionConnectStatus(message) {
            sessionView.connectStage = message
        }

        function onLegionConnectProgress(percent) {
            sessionView.connectProgress = percent
        }

        function onLegionConnectFailed(error) {
            sessionView.connecting = false
            sessionView.connectError = error
        }

        function onLegionConnectSucceeded() {
            sessionView.connecting = false
            sessionView.connectProgress = 100
            sessionView.connectStage = qsTr("Подключено")
            sessionView.pendingStreamLaunch = true
            if (sessionView.shell) {
                // The PIN relay activated the lease server-side; refresh so the
                // session is active before the desktop app is launched.
                sessionView.shell.refreshSession(true)
                sessionView.shell.refreshWallet(true)
                if (sessionView.shell.notifications) {
                    sessionView.shell.notifications.notifySuccess(
                        qsTr("Подключено"),
                        qsTr("Компьютер готов к игре."),
                        "")
                }
            }
            if (sessionView.active) {
                sessionView.pendingStreamLaunch = false
                Qt.callLater(function() {
                    sessionView.openDesktopStream()
                })
            }
            else {
                streamLaunchFallback.restart()
            }
        }
    }

    Timer {
        id: streamLaunchFallback
        interval: 4000
        repeat: false
        onTriggered: {
            if (!sessionView.pendingStreamLaunch) {
                return
            }
            sessionView.pendingStreamLaunch = false
            if (sessionView.active) {
                sessionView.openDesktopStream()
            }
        }
    }

    Timer {
        interval: 1000
        repeat: true
        running: sessionView.remaining > 0
        onTriggered: sessionView.remaining = Math.max(0, sessionView.remaining - 1)
    }

    Timer {
        interval: 1000
        repeat: true
        running: sessionView.active
        onTriggered: sessionView.nowTick = sessionView.nowTick + 1
    }

    // Pending sessions must not spin forever without an explanation.
    property int pendingSeconds: 0
    Timer {
        interval: 1000
        repeat: true
        running: sessionView.pending
        onTriggered: sessionView.pendingSeconds = sessionView.pendingSeconds + 1
    }
    onStatusChanged: pendingSeconds = 0

    PageHeader {
        id: header
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: Theme.spaceXl
        showBack: true
        backText: qsTr("Главная")
        title: qsTr("Сессия")
        subtitle: sessionView.hasSession
                  ? qsTr("%1 · %2").arg(sessionView.clubName).arg(Api.sessionStatusText(sessionView.status))
                  : qsTr("Нет активной сессии")
        onBack: sessionView.goBack()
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

            // ---- no session ---------------------------------------------
            NeonFrame {
                width: parent.width
                height: 220
                visible: !sessionView.hasSession
                highlighted: true
                flicker: true

                EmptyState {
                    anchors.fill: parent
                    anchors.margins: Theme.spaceXl
                    title: qsTr("Пока нет активной сессии")
                    text: qsTr("Выберите клуб, пополните баланс и запустите игру. " +
                               "Время начнёт списываться после запуска.")
                    actionText: qsTr("Выбрать клуб")
                    onAction: sessionView.goSection("clubs")
                }
            }

            // ---- session panel ------------------------------------------
            NeonFrame {
                width: parent.width
                height: panelColumn.implicitHeight + Theme.spaceXl * 2
                visible: sessionView.hasSession
                highlighted: true
                flicker: true

                ColumnLayout {
                    id: panelColumn
                    anchors.fill: parent
                    anchors.margins: Theme.spaceXl
                    spacing: Theme.spaceM

                    RowLayout {
                        Layout.fillWidth: true

                        Label {
                            Layout.fillWidth: true
                            text: sessionView.clubName
                            color: Theme.text
                            font.pointSize: Theme.fontHero
                            font.bold: true
                            elide: Text.ElideRight
                        }

                        StatusPill {
                            text: Api.sessionStatusText(sessionView.status)
                            tone: Api.sessionTone(sessionView.status)
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceXxl

                        ColumnLayout {
                            spacing: 0

                            Label {
                                text: sessionView.active
                                      ? Theme.clock(sessionView.playSeconds)
                                      : Theme.clock(sessionView.remaining)
                                color: Theme.text
                                font.pointSize: Theme.fontIcon
                                font.bold: true
                            }

                            Label {
                                text: sessionView.active
                                      ? qsTr("примерно по балансу и закрытию клуба")
                                      : qsTr("осталось по данным сервера")
                                color: Theme.textMuted
                                font.pointSize: Theme.fontSmall
                            }
                        }

                        ColumnLayout {
                            spacing: Theme.spaceXs

                            Label {
                                text: sessionView.pcLabel
                                color: Theme.text
                                font.pointSize: Theme.fontBody
                            }

                            Label {
                                visible: sessionView.walletRow !== null
                                text: sessionView.walletRow
                                      ? qsTr("Баланс клуба: %1").arg(Theme.money(sessionView.walletRow.balance))
                                      : ""
                                color: Theme.textMuted
                                font.pointSize: Theme.fontSmall
                            }
                        }

                        Item { Layout.fillWidth: true }
                    }

                    // Provisioning
                    ColumnLayout {
                        Layout.fillWidth: true
                        visible: sessionView.pending
                        spacing: Theme.spaceS

                        RowLayout {
                            spacing: Theme.spaceM

                            BusyIndicator {
                                running: visible
                                visible: sessionView.pending && !sessionView.connecting
                                Layout.preferredWidth: 28
                                Layout.preferredHeight: 28
                            }

                            Label {
                                Layout.fillWidth: true
                                text: qsTr("Готовим компьютер. Обычно это занимает до минуты.")
                                color: Theme.text
                                font.pointSize: Theme.fontBody
                                wrapMode: Text.Wrap
                            }
                        }

                        Label {
                            Layout.fillWidth: true
                            visible: sessionView.pendingSeconds > 120
                            text: qsTr("Компьютер долго не отвечает. Попробуйте повторить или завершите сессию.")
                            color: Theme.warning
                            font.pointSize: Theme.fontSmall
                            wrapMode: Text.Wrap
                        }
                    }

                    // Connecting progress
                    ColumnLayout {
                        Layout.fillWidth: true
                        visible: sessionView.connecting
                        spacing: Theme.spaceS

                        Label {
                            Layout.fillWidth: true
                            text: sessionView.connectStage.length > 0
                                  ? sessionView.connectStage
                                  : qsTr("Подключаемся…")
                            color: Theme.text
                            font.pointSize: Theme.fontBody
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            height: 8
                            radius: 4
                            color: Theme.panelAlt
                            border.width: 1
                            border.color: Theme.lineStrong

                            Rectangle {
                                width: parent.width * Math.max(0, Math.min(100, sessionView.connectProgress)) / 100
                                height: parent.height
                                radius: 4
                                color: Theme.accent
                            }
                        }

                        Label {
                            Layout.fillWidth: true
                            text: qsTr("Подключение NetBird и Sunshine. После подключения откроется " +
                                       "список игр клуба.")
                            color: Theme.textMuted
                            font.pointSize: Theme.fontSmall
                            wrapMode: Text.Wrap
                        }
                    }

                    Label {
                        Layout.fillWidth: true
                        visible: sessionView.disconnected
                        text: qsTr("Соединение прервано. Время может продолжать списываться — " +
                                   "подключитесь снова или завершите сессию.")
                        color: Theme.warning
                        font.pointSize: Theme.fontBody
                        wrapMode: Text.Wrap
                    }

                    Label {
                        Layout.fillWidth: true
                        visible: sessionView.finished
                        text: qsTr("Сессия завершена. Итоговое списание считает сервер.")
                        color: Theme.textMuted
                        font.pointSize: Theme.fontBody
                        wrapMode: Text.Wrap
                    }

                    ErrorBanner {
                        Layout.fillWidth: true
                        visible: sessionView.connectError.length > 0
                        text: qsTr("Не удалось подключиться")
                        detail: sessionView.connectError
                        canRetry: true
                        onRetry: {
                            Api.retryFailedStep(sessionView.api)
                            sessionView.connectNow()
                        }
                    }

                    ErrorBanner {
                        Layout.fillWidth: true
                        visible: sessionView.hasInlineError
                        tone: sessionView.errorTone
                        text: sessionView.errorText
                        detail: sessionView.serverError
                        canRetry: true
                        onRetry: sessionView.activate()
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceM

                        LegionButton {
                            id: playButton
                            kind: "primary"
                            visible: sessionView.active
                            enabled: !sessionView.connecting && !sessionView.stopping
                            focus: visible
                            text: qsTr("Играть")
                            onClicked: sessionView.openDesktopStream()
                        }

                        LegionButton {
                            id: connectButton
                            kind: "primary"
                            visible: sessionView.disconnected || sessionView.pending
                            enabled: !sessionView.connecting && !sessionView.stopping
                            focus: visible
                            text: sessionView.disconnected ? qsTr("Подключиться снова")
                                                           : qsTr("Подключиться")
                            onClicked: sessionView.connectNow()
                        }

                        LegionButton {
                            kind: "secondary"
                            visible: sessionView.disconnected
                            enabled: !sessionView.connecting
                            text: qsTr("Повторить")
                            onClicked: {
                                Api.reconnectSession(sessionView.api, sessionView.session.id)
                            }
                        }

                        LegionButton {
                            kind: "secondary"
                            visible: sessionView.connectPending && !sessionView.connecting &&
                                     !sessionView.active
                            text: qsTr("Продолжить подключение")
                            onClicked: {
                                if (ComputerManager.legionConnectBusy()) {
                                    return
                                }
                                if (Api.resumeConnectMaterial(sessionView.api,
                                                              sessionView.session.id)) {
                                    sessionView.connecting = true
                                    sessionView.connectProgress = 0
                                    sessionView.connectStage = qsTr("Продолжаем подключение…")
                                }
                            }
                        }

                        LegionButton {
                            kind: "secondary"
                            visible: sessionView.hasSession && !sessionView.finished
                            enabled: !sessionView.stopping
                            text: sessionView.stopping
                                  ? qsTr("Завершаем…")
                                  : (sessionView.active
                                     ? qsTr("Отключиться")
                                     : (sessionView.pending
                                        ? qsTr("Отмена")
                                        : qsTr("Завершить")))
                            onClicked: stopDialog.open()
                        }

                        Item { Layout.fillWidth: true }

                        LegionButton {
                            kind: "ghost"
                            visible: sessionView.finished || !sessionView.hasSession
                            text: qsTr("К клубам")
                            onClicked: sessionView.goSection("clubs")
                        }

                        LegionButton {
                            id: refreshButton
                            kind: "ghost"
                            text: qsTr("Обновить")
                            onClicked: {
                                if (sessionView.shell) {
                                    sessionView.shell.refreshSession(true)
                                    sessionView.shell.refreshWallet(true)
                                }
                            }
                        }
                    }

                }
            }

            // ---- summary -------------------------------------------------
            NeonFrame {
                width: parent.width
                height: summaryColumn.implicitHeight + Theme.spaceXl * 2
                visible: sessionView.summaryVisible && sessionView.finished

                ColumnLayout {
                    id: summaryColumn
                    anchors.fill: parent
                    anchors.margins: Theme.spaceXl
                    spacing: Theme.spaceS

                    Label {
                        text: qsTr("Итоги сессии")
                        color: Theme.text
                        font.pointSize: Theme.fontTitle
                        font.bold: true
                    }

                    Label {
                        Layout.fillWidth: true
                        text: qsTr("Сессия завершена. Остаток баланса и итоговое списание " +
                                   "показаны по данным сервера.")
                        color: Theme.textMuted
                        font.pointSize: Theme.fontBody
                        wrapMode: Text.Wrap
                    }

                    BalancePanel {
                        Layout.fillWidth: true
                        Layout.preferredHeight: 88
                        clubName: sessionView.clubName
                        balance: sessionView.walletRow ? sessionView.walletRow.balance : "0"
                        bonus: sessionView.walletRow ? sessionView.walletRow.bonus : "0"
                        minutes: sessionView.walletRow ? Number(sessionView.walletRow.minutes || 0) : -1
                    }
                }
            }
        }
    }

    NavigableMessageDialog {
        id: stopDialog
        standardButtons: Dialog.Yes | Dialog.No
        text: qsTr("Завершить сессию? Списание остановится, остаток баланса сохранится.")
        onAccepted: sessionView.stop()
    }
}
