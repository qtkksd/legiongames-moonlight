import QtQuick 2.9
import QtQuick.Controls 2.2
import QtQuick.Layouts 1.3

import ComputerManager 1.0
import ComputerModel 1.0

import "Api.js" as Api
import "Theme.js" as Theme
import ".."

// Session control: the selected club before a lease exists, then the pending,
// connecting, active, disconnected and expired states. The stream itself is the
// existing StreamSegue/AppView flow; this page only drives the authenticated
// connect material and the server state.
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
    // Set when QueueView navigates here after a queue claim: the pending lease
    // already exists, so this page only runs the connect sequence and must
    // never POST /sessions again.
    property bool autoConnectStarted: false
    property ComputerModel computerModel: createModel()

    readonly property var session: shell ? shell.session : null
    readonly property string status: session ? String(session.status) : ""
    readonly property bool hasSession: session !== null
    readonly property bool active: status === "active"
    readonly property bool pending: status === "pending"
    readonly property bool disconnected: status === "disconnected"
    readonly property bool finished: status === "expired" || status === "stopped"
    readonly property bool connectPending: api ? (api.connectPending === true) : false
    readonly property string pcName: session && session.pc && session.pc.name
                                     ? String(session.pc.name) : qsTr("Компьютер")
    readonly property var walletRow: session && shell ? shell.walletFor(session.club_id) : null
    readonly property bool autoConnect: params && params.autoConnect === true

    // One page covers two situations: a selected club without a lease, and a
    // lease that is pending or active. The club id comes from the route first
    // and from the server lease second.
    readonly property int selectedClubId: {
        // A lease is authoritative for its own club; the route id only applies
        // when the page has no session yet.
        if (session && session.club_id !== undefined && session.club_id !== null) {
            return Number(session.club_id)
        }
        if (params && params.clubId !== undefined && params.clubId !== null) {
            return Number(params.clubId)
        }
        return -1
    }
    // Bumped by the catalog signal only so the availability binding re-evaluates.
    property int catalogTick: 0
    readonly property var selectedClub: {
        catalogTick
        return shell && selectedClubId > 0 ? shell.clubById(selectedClubId) : null
    }
    readonly property var selectedWalletRow: shell && selectedClubId > 0
                                               ? shell.walletFor(selectedClubId) : null
    readonly property bool preSession: !hasSession && selectedClubId > 0

    readonly property string clubName: {
        if (session && shell) {
            var sessionName = shell.clubName(session.club_id)
            if (sessionName && sessionName.length > 0) {
                return sessionName
            }
        }
        if (params && params.name) {
            return String(params.name)
        }
        if (shell && selectedClubId > 0) {
            var routeName = shell.clubName(selectedClubId)
            if (routeName && routeName.length > 0) {
                return routeName
            }
        }
        return qsTr("Клуб")
    }

    readonly property int selectedMinutes: selectedWalletRow
                                           ? Number(selectedWalletRow.minutes || 0) : -1
    readonly property real selectedBalance: selectedWalletRow
                                            ? Number(selectedWalletRow.balance || 0) : 0
    readonly property int expectedMinutes: {
        if (session && session.minutes !== undefined && session.minutes !== null) {
            return Number(session.minutes)
        }
        return selectedMinutes
    }

    // Availability for the selected club. The shell catalog is the only
    // source; -1 means "not known yet" and is never treated as full.
    readonly property int freeUnits: {
        if (!selectedClub || selectedClub.free_units === undefined ||
                selectedClub.free_units === null) {
            return -1
        }
        return Number(selectedClub.free_units)
    }
    readonly property int totalUnits: {
        if (!selectedClub || selectedClub.total_units === undefined ||
                selectedClub.total_units === null) {
            return -1
        }
        return Number(selectedClub.total_units)
    }
    readonly property bool availabilityKnown: freeUnits >= 0
    readonly property bool queueRequired: availabilityKnown && freeUnits <= 0
    readonly property string availabilityText: {
        if (!availabilityKnown) {
            return qsTr("ПК: —")
        }
        if (totalUnits <= 0) {
            return qsTr("Свободно %1").arg(freeUnits)
        }
        return qsTr("%1/%2 ПК").arg(freeUnits).arg(totalUnits)
    }
    readonly property string availabilityTone: {
        if (!availabilityKnown) {
            return "neutral"
        }
        if (freeUnits <= 0) {
            return "bad"
        }
        if (freeUnits === 1) {
            return "warn"
        }
        return "good"
    }

    // "pending" is a lease the user already asked for; it is never described
    // as the server preparing a computer.
    readonly property string sessionStatusLabel: {
        if (!hasSession) {
            return ""
        }
        if (pending) {
            return qsTr("Ожидает подключения")
        }
        return Api.sessionStatusText(status)
    }

    property bool joiningQueue: false
    // Set when the server reports the club full after Connect; keeps the queue
    // state visible even if the cached catalog still showed a free PC.
    property bool queueFallback: false

    // An open entry for *this* club from the shared snapshot: the user must
    // see the queue action, not a second join request. An entry at another
    // club must not change this page's primary action.
    readonly property var queueEntry: {
        if (!shell || !shell.queueEntry) {
            return null
        }
        var entry = shell.queueEntry
        var entryStatus = String(entry.status || "")
        if (entryStatus !== "waiting" && entryStatus !== "notified") {
            return null
        }
        if (entry.club_id === undefined || entry.club_id === null ||
                !(selectedClubId > 0)) {
            return null
        }
        if (String(entry.club_id) !== String(selectedClubId)) {
            return null
        }
        return entry
    }
    readonly property bool queueNeeded: !startRequested &&
                                       (queueRequired || queueEntry !== null ||
                                        queueFallback)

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
            if (preSession) {
                // Fresh availability and an existing queue entry decide the
                // primary action on the no-session club panel.
                shell.refreshQueue()
                if (selectedClub && selectedClub.slug) {
                    shell.refreshClub(String(selectedClub.slug), false)
                }
                else {
                    shell.loadCatalog(false, false)
                }
            }
        }
        syncSession()

        // A queue claim already created the lease; only the connect sequence
        // is left. A pending lease opened from elsewhere is never stopped
        // just because this page was entered.
        startAutoConnectIfNeeded()
        if (startRequested) {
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
        if (preSession) {
            if (queueButton.visible) {
                queueButton.forceActiveFocus()
            }
            else if (startButton.visible) {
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

    // The queue claim response navigated here: a pending lease already exists,
    // so the page behaves as if "Подключиться" was pressed. Runs once and
    // never creates a second lease.
    function startAutoConnectIfNeeded() {
        if (!autoConnect || autoConnectStarted || !session || status !== "pending") {
            return false
        }
        autoConnectStarted = true
        startRequested = true
        connectError = ""
        connectProgress = 0
        connectStage = qsTr("Подключаемся…")
        // The lease may already be ready when the page opens; otherwise the
        // start poll waits for awaiting_client.
        var leaseState = String(session.lease_state || "")
        if (leaseState === "awaiting_client" || leaseState === "active") {
            startRequested = false
            connectNow()
        }
        return true
    }

    function goToQueue() {
        go("qrc:/gui/legion/QueueView.qml", { clubId: selectedClubId })
    }

    // Explicit queue arrival: never called on page entry, only from the queue
    // button or after the server reports the club full.
    function joinQueueForClub() {
        if (joiningQueue || startRequested) {
            return
        }
        if (queueEntry !== null) {
            goToQueue()
            return
        }
        if (!(selectedClubId > 0)) {
            showError("offline", "", "queue_join")
            return
        }
        clearError()
        joiningQueue = true
        if (!Api.joinQueue(api, selectedClubId)) {
            joiningQueue = false
            showError("offline", "", "queue_join")
        }
    }

    // First and only lease request on this page. A queue claim never reaches
    // here; it goes through startAutoConnectIfNeeded instead.
    function startSessionFromClub() {
        if (startRequested || joiningQueue || !(selectedClubId > 0)) {
            return
        }
        if (queueNeeded) {
            joinQueueForClub()
            return
        }
        startRequested = true
        connectError = ""
        connectProgress = 0
        connectStage = qsTr("Подключаемся…")
        if (!Api.startSession(api, selectedClubId)) {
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
            sessionView.startAutoConnectIfNeeded()
            if (sessionView.startRequested && sessionView.session) {
                // The Connect request created the lease. Wait for NetBird to
                // move it to awaiting_client, then start the normal connect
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
            sessionView.catalogTick += 1
            if (sessionView.freeUnits > 0) {
                // Capacity came back: restore the connect state.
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
                    sessionView.joinQueueForClub()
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

    // While the Connect request is preparing the lease, poll the
    // authoritative session until NetBird reaches awaiting_client. The timer
    // stops as soon as the connect sequence starts.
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
                  ? qsTr("%1 · %2").arg(sessionView.clubName).arg(sessionView.sessionStatusLabel)
                  : (sessionView.preSession
                     ? qsTr("%1 · %2").arg(sessionView.clubName).arg(sessionView.availabilityText)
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
                visible: !sessionView.hasSession && !sessionView.preSession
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

            // ---- pre-session club panel ---------------------------------
            // The club was selected on the previous page; no lease exists
            // until "Подключиться" is pressed.
            NeonFrame {
                width: parent.width
                height: preSessionColumn.implicitHeight + Theme.spaceXl * 2
                visible: sessionView.preSession
                highlighted: true
                flicker: true

                ColumnLayout {
                    id: preSessionColumn
                    anchors.fill: parent
                    anchors.margins: Theme.spaceXl
                    spacing: Theme.spaceL

                    Label {
                        Layout.fillWidth: true
                        text: sessionView.clubName
                        color: Theme.text
                        font.pointSize: Theme.fontHero
                        font.bold: true
                        elide: Text.ElideRight
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceM

                        StatusPill {
                            text: sessionView.availabilityText
                            tone: sessionView.availabilityTone
                        }

                        Label {
                            Layout.fillWidth: true
                            text: sessionView.queueRequired
                                  ? qsTr("Свободных ПК нет")
                                  : qsTr("Можно подключиться")
                            color: sessionView.queueRequired ? Theme.warning : Theme.text
                            font.pointSize: Theme.fontTitle
                            font.bold: true
                            wrapMode: Text.Wrap
                        }
                    }

                    Label {
                        Layout.fillWidth: true
                        text: qsTr("Компьютер занимается после нажатия «Подключиться».")
                        color: Theme.textMuted
                        font.pointSize: Theme.fontBody
                        wrapMode: Text.Wrap
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceXxl

                        ColumnLayout {
                            spacing: 0

                            Label {
                                text: sessionView.selectedMinutes >= 0
                                      ? qsTr("%1 мин").arg(sessionView.selectedMinutes)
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
                                text: Theme.money(sessionView.selectedBalance)
                                color: sessionView.selectedBalance > 0 ? Theme.text : Theme.warning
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

                    // No PC left: keep the panel, make the queue the explicit
                    // next step.
                    ColumnLayout {
                        Layout.fillWidth: true
                        visible: sessionView.queueNeeded
                        spacing: Theme.spaceS

                        Label {
                            Layout.fillWidth: true
                            text: sessionView.queueEntry !== null
                                  ? qsTr("Вы уже в очереди. Слот резервируется при подключении.")
                                  : qsTr("Свободных ПК нет. Встаньте в очередь — место резервируется только при подключении.")
                            color: Theme.warning
                            font.pointSize: Theme.fontBody
                            wrapMode: Text.Wrap
                        }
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
                        spacing: Theme.spaceM

                        LegionButton {
                            id: startButton
                            kind: "primary"
                            visible: !sessionView.queueNeeded
                            text: qsTr("Подключиться")
                            enabled: !sessionView.startRequested && !sessionView.serverBusy
                            onClicked: sessionView.startSessionFromClub()
                        }

                        LegionButton {
                            id: queueButton
                            kind: "primary"
                            visible: sessionView.queueNeeded
                            enabled: !sessionView.joiningQueue && !sessionView.serverBusy
                            text: sessionView.queueEntry !== null
                                  ? qsTr("К очереди")
                                  : (sessionView.joiningQueue
                                     ? qsTr("Встаём в очередь…")
                                     : qsTr("Встать в очередь"))
                            onClicked: {
                                if (sessionView.queueEntry !== null) {
                                    sessionView.goToQueue()
                                }
                                else {
                                    sessionView.joinQueueForClub()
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
                            text: sessionView.sessionStatusLabel
                            tone: Api.sessionTone(sessionView.status)
                        }
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Theme.spaceXxl

                        // Fixed-width timer column. A plain Column is used
                        // deliberately: a fixed-width ColumnLayout containing
                        // a fillWidth Label makes Qt Quick Layouts emit a
                        // recursive-rearrange warning. The balance column
                        // follows immediately, so the clock never shifts it.
                        Column {
                            width: sessionView.clockColumnWidth
                            spacing: 0

                            Label {
                                width: parent.width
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
                                width: parent.width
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

                    // Pending lease and connect progress share one block: the
                    // page never claims to be preparing a computer. The bar is
                    // driven by the existing connect flow.
                    ColumnLayout {
                        Layout.fillWidth: true
                        visible: sessionView.pending || sessionView.connecting
                        spacing: Theme.spaceS

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Theme.spaceM

                            StatusPill {
                                visible: sessionView.availabilityKnown
                                text: sessionView.availabilityText
                                tone: sessionView.availabilityTone
                            }

                            Label {
                                Layout.fillWidth: true
                                text: sessionView.connectStage.length > 0
                                      ? sessionView.connectStage
                                      : qsTr("Подключаемся…")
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
                            enabled: !sessionView.connecting && !sessionView.stopping &&
                                     !sessionView.startRequested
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
