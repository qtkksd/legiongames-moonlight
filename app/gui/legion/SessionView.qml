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
    // Bumped by a slow timer only so elapsedSeconds re-evaluates.
    property int elapsedTick: 0
    // Last displayed elapsed minute that triggered a wallet refresh. The 1s
    // tick only calls the API when this changes, so the balance follows the
    // visible clock instead of an independent 60s timer.
    property int lastWalletMinute: -1
    property bool startRequested: false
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
    readonly property int expectedMinutes: {
        if (session && session.minutes !== undefined && session.minutes !== null) {
            return Number(session.minutes)
        }
        return pendingMinutes
    }

    // Pre-session confirmation. The club page navigates here with an intent;
    // no lease exists and no PC is claimed until the user presses Play.
    readonly property int pendingClubId: params && params.clubId !== undefined
                                         ? Number(params.clubId) : -1
    readonly property string pendingClubName: params && params.name
                                               ? String(params.name)
                                               : (shell && pendingClubId > 0
                                                  ? shell.clubName(pendingClubId)
                                                  : qsTr("Клуб"))
    readonly property var pendingWalletRow: shell && pendingClubId > 0
                                             ? shell.walletFor(pendingClubId) : null
    readonly property int pendingMinutes: pendingWalletRow
                                          ? Number(pendingWalletRow.minutes || 0) : -1
    readonly property real pendingBalance: pendingWalletRow
                                           ? Number(pendingWalletRow.balance || 0) : 0

    // Availability for the local confirmation page. The shell catalog is the
    // only source; -1 means "not known yet" and must not be treated as full.
    property int pendingCatalogTick: 0
    property bool clearingPending: false
    property string clearingPendingId: ""
    property bool joiningQueue: false
    property bool playedThisPage: false
    // Set when the server reports the club full after Play; keeps the queue
    // state visible even if the cached catalog still showed a free PC.
    property bool queueFallback: false

    readonly property var pendingClub: {
        pendingCatalogTick
        return shell && pendingClubId > 0 ? shell.clubById(pendingClubId) : null
    }
    readonly property int pendingFreeUnits: pendingClub ? Number(pendingClub.free_units || 0) : -1
    readonly property int pendingTotalUnits: pendingClub ? Number(pendingClub.total_units || 0) : -1
    readonly property bool pendingAvailabilityKnown: pendingFreeUnits >= 0
    readonly property bool pendingQueueRequired: pendingAvailabilityKnown && pendingFreeUnits <= 0
    readonly property string pendingAvailabilityText: {
        if (!pendingAvailabilityKnown) {
            return qsTr("ПК: —")
        }
        if (pendingTotalUnits <= 0) {
            return qsTr("Свободно %1").arg(pendingFreeUnits)
        }
        return qsTr("%1/%2 ПК").arg(pendingFreeUnits).arg(pendingTotalUnits)
    }
    readonly property string pendingAvailabilityTone: {
        if (!pendingAvailabilityKnown) {
            return "neutral"
        }
        if (pendingFreeUnits <= 0) {
            return "bad"
        }
        if (pendingFreeUnits === 1) {
            return "warn"
        }
        return "good"
    }
    // An open entry for *this* club from the shared snapshot: the user must
    // see the queue action, not a second join request. An entry at another
    // club must not change this page's primary action.
    readonly property var pendingQueueEntry: {
        if (!shell || !shell.queueEntry) {
            return null
        }
        var entry = shell.queueEntry
        var entryStatus = String(entry.status || "")
        if (entryStatus !== "waiting" && entryStatus !== "notified") {
            return null
        }
        if (entry.club_id === undefined || entry.club_id === null ||
                !(pendingClubId > 0)) {
            return null
        }
        if (String(entry.club_id) !== String(pendingClubId)) {
            return null
        }
        return entry
    }
    readonly property bool pendingNeedsQueue: !startRequested &&
                                             (pendingQueueRequired || pendingQueueEntry !== null ||
                                              queueFallback)

    readonly property bool confirmingStart: params && params.startPending === true
                                            && !hasSession

    // Actual running time of the session, measured from the authoritative
    // server payload. Billing stays server-side; this is display only.
    readonly property double sessionStartMs: {
        if (!session) {
            return -1
        }
        var fields = [session.billable_since, session.connected_at, session.created_at]
        for (var i = 0; i < fields.length; ++i) {
            var parsed = Theme.parseDate(fields[i])
            if (parsed !== null) {
                return parsed.getTime()
            }
        }
        return -1
    }
    readonly property int elapsedSeconds: {
        elapsedTick
        if (sessionStartMs < 0) {
            return 0
        }
        return Math.max(0, Math.floor((Date.now() - sessionStartMs) / 1000))
    }

    // A new session (or any status change) starts a new refresh cadence: the
    // first active tick refreshes the wallet, then once per displayed minute.
    onStatusChanged: lastWalletMinute = -1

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
               legionGames: true,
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
            if (params && params.startPending === true) {
                // Fresh availability and an existing queue entry before the
                // local confirmation page decides what the primary action is.
                shell.refreshQueue()
                if (pendingClub && pendingClub.slug) {
                    shell.refreshClub(String(pendingClub.slug), false)
                }
                else {
                    shell.loadCatalog(false, false)
                }
            }
        }
        syncSession()

        // Leaving a stale pending attempt behind would keep the provisioning
        // panel and its spinner visible on a page that is still local.
        if (clearStalePendingIfNeeded()) {
            return
        }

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
        if (confirmingStart) {
            if (queueButton.visible) {
                queueButton.forceActiveFocus()
            }
            else {
                startButton.forceActiveFocus()
            }
        }
        else if (playButton.visible) {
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

    // A pending lease left over from an earlier attempt must not block the
    // local confirmation page. Stop it once; the stopped update removes the
    // session and reveals the local panel. An active session is never stopped
    // here, and a session created by Play on this page is never touched.
    function clearStalePendingIfNeeded() {
        if (!params || params.startPending !== true || playedThisPage) {
            return false
        }
        if (startRequested || clearingPending || !session || status !== "pending") {
            return false
        }
        // A connect flow that is already running is not stale.
        if (connectPending || ComputerManager.legionConnectBusy()) {
            return false
        }
        if (session.id === undefined || session.id === null) {
            return false
        }
        clearingPending = true
        clearingPendingId = String(session.id)
        connectStage = qsTr("Завершаем предыдущую попытку…")
        if (!Api.stopSession(api, session.id)) {
            clearingPending = false
            clearingPendingId = ""
            connectStage = ""
            return false
        }
        return true
    }

    function goToQueue() {
        go("qrc:/gui/legion/QueueView.qml", { clubId: pendingClubId })
    }

    // Explicit queue arrival: never called on page entry, only from the
    // queue button or after the server reports the club full.
    function joinQueueForPendingClub() {
        if (joiningQueue || startRequested) {
            return
        }
        if (pendingQueueEntry !== null) {
            goToQueue()
            return
        }
        if (!(pendingClubId > 0)) {
            showError("offline", "", "queue_join")
            return
        }
        clearError()
        joiningQueue = true
        if (!Api.joinQueue(api, pendingClubId)) {
            joiningQueue = false
            showError("offline", "", "queue_join")
        }
    }

    function startPendingSession() {
        if (startRequested || joiningQueue || !(pendingClubId > 0)) {
            return
        }
        if (pendingNeedsQueue) {
            joinQueueForPendingClub()
            return
        }
        playedThisPage = true
        startRequested = true
        connectError = ""
        connectProgress = 0
        connectStage = qsTr("Готовим компьютер…")
        if (!Api.startSession(api, pendingClubId)) {
            startRequested = false
            connectStage = ""
            showError("offline", "")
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
            if (sessionView.clearingPending &&
                    (!sessionView.session ||
                     String(sessionView.session.status || "") !== "pending")) {
                // The stale lease is gone (or changed state) without a stop
                // reply arriving on this page.
                sessionView.clearingPending = false
                sessionView.clearingPendingId = ""
                sessionView.connectStage = ""
            }
            if (!sessionView.playedThisPage) {
                // A read that started before Play can land with an old pending
                // lease; clear it the same way activate() does.
                sessionView.clearStalePendingIfNeeded()
            }
            if (sessionView.startRequested && sessionView.session) {
                // The Play request created the lease. Wait for NetBird to move
                // it to awaiting_client, then start the normal connect
                // sequence inside the same loading flow.
                var leaseState = String(sessionView.session.lease_state || "")
                if (leaseState === "awaiting_client" || leaseState === "active") {
                    sessionView.startRequested = false
                    sessionView.connectNow()
                }
                else if (leaseState === "failed" || leaseState === "closed" ||
                         leaseState === "draining" || leaseState === "cleaning") {
                    sessionView.startRequested = false
                }
            }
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
        function onCatalogChanged() {
            // Force the availability badge and the queue fallback to
            // re-evaluate when the shared catalog is refreshed.
            sessionView.pendingCatalogTick += 1
            if (sessionView.pendingFreeUnits > 0) {
                // Capacity came back: restore the local Play state.
                sessionView.queueFallback = false
            }
        }
    }

    Connections {
        target: sessionView.api
        ignoreUnknownSignals: true

        function onResponse(op, data) {
            if (op === "session_stop") {
                sessionView.stopping = false
                if (sessionView.clearingPendingId.length > 0) {
                    sessionView.clearingPending = false
                    sessionView.clearingPendingId = ""
                    sessionView.connectStage = ""
                }
                ComputerManager.stopLegionConnect()
                sessionView.summaryVisible = true
                if (sessionView.shell) {
                    sessionView.shell.refreshSession(true)
                    sessionView.shell.refreshWallet(true)
                }
            }
            else if (op === "queue_join") {
                sessionView.joiningQueue = false
                sessionView.goToQueue()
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
                sessionView.clearingPending = false
                sessionView.clearingPendingId = ""
                sessionView.connectStage = ""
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
            else if (op === "session_start") {
                sessionView.startRequested = false
                sessionView.connecting = false
                sessionView.connectStage = ""
                if (code === "club_full") {
                    // The club filled between the local check and the start.
                    // Send the user to the queue instead of a dead error.
                    sessionView.queueFallback = true
                    sessionView.clearError()
                    sessionView.joinQueueForPendingClub()
                }
                else {
                    sessionView.showError(code, message, op)
                }
            }
            else if (op === "queue_join") {
                sessionView.joiningQueue = false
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
        onTriggered: {
            sessionView.elapsedTick++

            // Balance is authoritative on the server. Poll it only when the
            // displayed elapsed minute changes (and once at session start),
            // so the wallet and the big clock always agree. Never per second.
            var minute = Math.floor(sessionView.elapsedSeconds / 60)
            if (minute !== sessionView.lastWalletMinute) {
                sessionView.lastWalletMinute = minute
                if (sessionView.shell) {
                    sessionView.shell.refreshWallet(true)
                }
            }
        }
    }

    // While the Play request is preparing the lease, poll the authoritative
    // session until NetBird reaches awaiting_client. The timer stops as soon
    // as the connect sequence starts.
    Timer {
        interval: 2000
        repeat: true
        running: sessionView.startRequested && sessionView.session !== null
        onTriggered: {
            if (sessionView.shell) {
                sessionView.shell.refreshSession(true)
            }
        }
    }

    // ---- big clock column ---------------------------------------------
    // The elapsed clock and the club balance share a row. Digits have
    // different widths, so the timer column is measured once from a full
    // "00:00:00" string and then pinned; the balance never slides sideways
    // when the clock ticks. The metrics font mirrors the window font
    // (main.qml) and the timer Label so a theme change cannot make it narrow.
    TextMetrics {
        id: elapsedClockMetrics
        font.family: "Manrope"
        font.pointSize: Theme.fontIcon
        font.bold: true
        text: "00:00:00"
    }
    // Measured widest clock plus a small allowance for bounding-rect vs
    // advance-width differences between Qt versions.
    readonly property int clockColumnWidth: Math.ceil(elapsedClockMetrics.width) + Theme.spaceL

    PageHeader {
        id: header
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: Theme.spaceXl
        title: qsTr("Сессия")
        subtitle: sessionView.hasSession
                  ? qsTr("%1 · %2").arg(sessionView.clubName).arg(Api.sessionStatusText(sessionView.status))
                  : (sessionView.confirmingStart
                     ? qsTr("Подтверждение запуска")
                     : qsTr("Нет активной сессии"))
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
                visible: !sessionView.hasSession && !sessionView.confirmingStart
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

            // ---- pre-session confirmation --------------------------------
            NeonFrame {
                width: parent.width
                height: startConfirmColumn.implicitHeight + Theme.spaceXl * 2
                visible: sessionView.confirmingStart
                highlighted: true
                flicker: true

                ColumnLayout {
                    id: startConfirmColumn
                    anchors.fill: parent
                    anchors.margins: Theme.spaceXl
                    spacing: Theme.spaceL

                    Label {
                        Layout.fillWidth: true
                        text: sessionView.pendingClubName
                        color: Theme.text
                        font.pointSize: Theme.fontHero
                        font.bold: true
                        elide: Text.ElideRight
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceM

                        StatusPill {
                            visible: sessionView.pendingAvailabilityKnown
                            text: sessionView.pendingAvailabilityText
                            tone: sessionView.pendingAvailabilityTone
                        }

                        Label {
                            Layout.fillWidth: true
                            text: qsTr("Ожидаем вашего решения")
                            color: Theme.text
                            font.pointSize: Theme.fontTitle
                            font.bold: true
                            wrapMode: Text.Wrap
                        }
                    }

                    Label {
                        Layout.fillWidth: true
                        text: qsTr("Компьютер не занимается до нажатия «Играть».")
                        color: Theme.textMuted
                        font.pointSize: Theme.fontBody
                        wrapMode: Text.Wrap
                    }

                    ErrorBanner {
                        Layout.fillWidth: true
                        visible: sessionView.hasInlineError
                        tone: sessionView.errorTone
                        text: sessionView.errorText
                        detail: sessionView.serverError
                        canRetry: false
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceXxl

                        ColumnLayout {
                            spacing: 0

                            Label {
                                text: sessionView.pendingMinutes >= 0
                                      ? qsTr("%1 мин").arg(sessionView.pendingMinutes)
                                      : "—"
                                color: Theme.text
                                font.pointSize: Theme.fontIcon
                                font.bold: true
                            }

                            Label {
                                text: qsTr("ожидаемое время")
                                color: Theme.textMuted
                                font.pointSize: Theme.fontSmall
                            }
                        }

                        ColumnLayout {
                            spacing: 0

                            Label {
                                text: Theme.money(sessionView.pendingBalance)
                                color: sessionView.pendingBalance > 0 ? Theme.text : Theme.warning
                                font.pointSize: Theme.fontHeader
                                font.bold: true
                            }

                            Label {
                                text: qsTr("баланс клуба")
                                color: Theme.textMuted
                                font.pointSize: Theme.fontSmall
                            }
                        }

                        Item { Layout.fillWidth: true }
                    }

                    // No PC left while the user is still deciding: keep the
                    // local page, but make the queue the explicit next step.
                    ColumnLayout {
                        Layout.fillWidth: true
                        visible: sessionView.pendingNeedsQueue
                        spacing: Theme.spaceS

                        Label {
                            Layout.fillWidth: true
                            text: sessionView.pendingQueueEntry !== null
                                  ? qsTr("Вы уже в очереди. Слот резервируется при подключении.")
                                  : qsTr("Свободных ПК нет. Встаньте в очередь — место резервируется только при подключении.")
                            color: Theme.warning
                            font.pointSize: Theme.fontBody
                            wrapMode: Text.Wrap
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        visible: sessionView.startRequested
                        spacing: Theme.spaceS

                        RowLayout {
                            spacing: Theme.spaceM

                            BusyIndicator {
                                running: visible
                                visible: sessionView.startRequested
                                Layout.preferredWidth: 28
                                Layout.preferredHeight: 28
                            }

                            Label {
                                Layout.fillWidth: true
                                text: sessionView.connectStage.length > 0
                                      ? sessionView.connectStage
                                      : qsTr("Готовим компьютер…")
                                color: Theme.text
                                font.pointSize: Theme.fontBody
                                wrapMode: Text.Wrap
                            }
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
                            text: qsTr("Бронируем ПК, готовим NetBird и Sunshine. После подключения откроется " +
                                       "список игр клуба.")
                            color: Theme.textMuted
                            font.pointSize: Theme.fontSmall
                            wrapMode: Text.Wrap
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceM

                        LegionButton {
                            id: startButton
                            kind: "primary"
                            visible: !sessionView.pendingNeedsQueue
                            text: qsTr("Играть")
                            enabled: !sessionView.startRequested && !sessionView.serverBusy
                            onClicked: sessionView.startPendingSession()
                        }

                        LegionButton {
                            id: queueButton
                            kind: "primary"
                            visible: sessionView.pendingNeedsQueue
                            enabled: !sessionView.joiningQueue && !sessionView.serverBusy
                            text: sessionView.pendingQueueEntry !== null
                                  ? qsTr("К очереди")
                                  : (sessionView.joiningQueue
                                     ? qsTr("Встаём в очередь…")
                                     : qsTr("Встать в очередь"))
                            onClicked: {
                                if (sessionView.pendingQueueEntry !== null) {
                                    sessionView.goToQueue()
                                }
                                else {
                                    sessionView.joinQueueForPendingClub()
                                }
                            }
                        }

                        LegionButton {
                            kind: "secondary"
                            text: qsTr("Отмена")
                            onClicked: sessionView.goSection("clubs")
                        }

                        Item { Layout.fillWidth: true }
                    }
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

                        // Fixed-width timer column. The balance column sits
                        // immediately after it, so the timer text must not
                        // stretch or shrink the row as digits change.
                        ColumnLayout {
                            spacing: 0
                            Layout.preferredWidth: sessionView.clockColumnWidth
                            Layout.minimumWidth: sessionView.clockColumnWidth

                            Label {
                                Layout.fillWidth: true
                                horizontalAlignment: Text.AlignLeft
                                text: sessionView.active
                                      ? Theme.clock(sessionView.elapsedSeconds)
                                      : (sessionView.pending
                                         ? (sessionView.expectedMinutes >= 0
                                            ? qsTr("%1 мин").arg(sessionView.expectedMinutes)
                                            : "—")
                                         : Theme.clock(sessionView.remaining))
                                color: Theme.text
                                font.pointSize: Theme.fontIcon
                                font.bold: true
                            }

                            Label {
                                text: sessionView.active
                                      ? qsTr("идёт с начала сессии")
                                      : (sessionView.pending
                                         ? qsTr("ожидаемое время")
                                         : qsTr("осталось по данным сервера"))
                                color: Theme.textMuted
                                font.pointSize: Theme.fontSmall
                            }
                        }

                        ColumnLayout {
                            spacing: 0

                            Label {
                                text: sessionView.walletRow
                                      ? Theme.money(sessionView.walletRow.balance)
                                      : "—"
                                color: sessionView.walletRow &&
                                       Number(sessionView.walletRow.balance) > 0
                                       ? Theme.text : Theme.warning
                                font.pointSize: Theme.fontHeader
                                font.bold: true
                            }

                            Label {
                                text: qsTr("баланс клуба")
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
                                visible: sessionView.pending && !sessionView.connecting &&
                                         !sessionView.clearingPending
                                Layout.preferredWidth: 28
                                Layout.preferredHeight: 28
                            }

                            Label {
                                Layout.fillWidth: true
                                text: sessionView.clearingPending
                                      ? qsTr("Завершаем предыдущую попытку…")
                                      : qsTr("Готовим компьютер. Обычно это занимает до минуты.")
                                color: Theme.text
                                font.pointSize: Theme.fontBody
                                wrapMode: Text.Wrap
                            }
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
        title: qsTr("Завершить сессию")
        standardButtons: Dialog.Yes | Dialog.No
        text: qsTr("Завершить сессию? Списание остановится, остаток баланса сохранится.")
        onAccepted: sessionView.stop()
    }
}
