import QtQuick 2.9
import QtQuick.Controls 2.2
import QtQuick.Layouts 1.3

import AppModel 1.0
import ComputerManager 1.0

import "Theme.js" as Theme
import ".."

// App selection for one discovered/paired PC. This page replaces Moonlight's
// AppView in the normal product flow; the actual stream launch is delegated
// to the main window bridge because StreamSegue owns the main StackView.
LegionView {
    id: apps

    property var appModel: null
    property int computerIndex: -1
    property string computerName: ""
    property string computerUuid: ""
    property string leaseId: ""
    // True only for the leased club PC. LAN hosts are ordinary Moonlight
    // targets and do not require a club lease.
    property bool legionGames: false
    // Start the fixed desktop app as soon as the host app list is available.
    // Used by the sessions page and by the post-PIN flow.
    property bool autostartDesktop: false
    property bool autostartDone: false
    property int autostartTicks: 0
    // Q_INVOKABLE getters are not reactive; the lease change signal bumps this.
    property int leaseContextRevision: 0

    readonly property bool ready: appModel !== null
    readonly property var session: shell ? shell.session : null
    readonly property bool leaseValid: {
        // Explicit reads so the binding depends on every input, not on how the
        // engine tracks calls into appLeaseValid().
        var current = session
        var currentLease = leaseId
        var currentUuid = computerUuid
        var revision = leaseContextRevision
        return appLeaseValid()
    }

    // A club stream may start only for the active lease, on the machine bound
    // to it. LAN hosts are ordinary Moonlight targets and are not billed by
    // the club controller.
    function appLeaseValid() {
        // dependency on manager changes
        var revision = leaseContextRevision
        if (!legionGames) {
            return true
        }
        if (leaseId.length === 0 || !session) {
            return false
        }
        if (String(session.id || "") !== leaseId) {
            return false
        }
        if (String(session.status || "") !== "active") {
            return false
        }
        var hostUuid = ""
        try {
            hostUuid = ComputerManager.legionLeaseHostUuid
                       ? String(ComputerManager.legionLeaseHostUuid()) : ""
        }
        catch (error) {
            hostUuid = ""
        }
        if (hostUuid.length > 0 && computerUuid.length > 0 &&
                hostUuid !== computerUuid) {
            return false
        }
        return true
    }

    function activate() {
        clearError()

        var nextIndex = params && params.computerIndex !== undefined
                        ? Number(params.computerIndex) : -1
        var nextName = params && params.computerName
                       ? String(params.computerName) : qsTr("Компьютер")
        var nextUuid = params && params.computerUuid
                       ? String(params.computerUuid) : ""
        var nextLease = params && params.leaseId !== undefined
                        ? String(params.leaseId) : ""
        var nextLegion = params && params.legionGames === true
        var nextAutostart = params && params.autostartDesktop === true

        var changed = nextIndex !== computerIndex ||
                      nextLease !== leaseId ||
                      nextUuid !== computerUuid ||
                      nextLegion !== legionGames

        autostartDesktop = nextAutostart
        autostartDone = false
        autostartTicks = 0

        computerIndex = nextIndex
        computerName = nextName
        computerUuid = nextUuid
        leaseId = nextLease
        legionGames = nextLegion

        if (computerIndex < 0) {
            showError("computer_not_selected", qsTr("Компьютер не выбран."), "apps")
            return
        }

        if (appModel !== null && !changed) {
            return
        }

        var model = Qt.createQmlObject(
            'import AppModel 1.0; AppModel {}', parent, '')
        model.initialize(ComputerManager, computerIndex, false)
        appModel = model
    }

    function focusFirst() {
        if (appRepeater.count > 0 && appRepeater.itemAt(0) !== null) {
            appRepeater.itemAt(0).forceActiveFocus()
        }
        else {
            apps.forceActiveFocus()
        }
    }

    function launch(index, name, running) {
        if (!appModel) {
            return
        }
        if (!appLeaseValid()) {
            autostartDesktop = false
            autostartDone = true
            showError("lease_required",
                      qsTr("Запуск доступен только на ПК активной сессии клуба."),
                      "apps")
            return
        }
        var runningId = appModel.getRunningAppId()
        if (runningId !== 0 && !running) {
            autostartDesktop = false
            autostartDone = true
            showError("app_already_running",
                      qsTr("Сначала завершите запущенное приложение."), "apps")
            return
        }

        var session = appModel.createSessionForApp(index)
        if (!session) {
            autostartDesktop = false
            autostartDone = true
            showError("app_launch_failed",
                      qsTr("Не удалось создать сессию приложения."), "apps")
            return
        }

        if (typeof streamLauncher === "undefined" || !streamLauncher) {
            autostartDesktop = false
            autostartDone = true
            showError("stream_launcher_missing",
                      qsTr("Не удалось запустить поток. Перезапустите приложение."), "apps")
            return
        }

        streamLauncher.startStream(session, name, running === true, leaseId)
    }

    function tryAutostart() {
        if (!autostartDesktop || autostartDone) {
            return
        }
        if (!appModel || appRepeater.count === 0) {
            autostartTicks += 1
            if (autostartTicks > 60) {
                autostartDone = true
                autostartDesktop = false
                showError("desktop_app_missing",
                          qsTr("Список приложений не загрузился. Выберите приложение вручную."),
                          "apps")
            }
            return
        }

        var index = appModel.indexOfAppNamed("Desktop")
        if (index < 0) {
            index = appModel.indexOfAppNamed("Рабочий стол")
        }
        if (index < 0) {
            autostartDone = true
            autostartDesktop = false
            showError("desktop_app_missing",
                      qsTr("На этом ПК нет приложения «Рабочий стол». Выберите приложение вручную."),
                      "apps")
            return
        }

        autostartDone = true
        launch(index, appModel.appNameAt(index), false)
    }

    Timer {
        id: autostartTimer
        interval: 150
        repeat: true
        running: apps.autostartDesktop && !apps.autostartDone
        onTriggered: apps.tryAutostart()
    }

    PageHeader {
        id: header
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.margins: Theme.spaceXl
        showBack: true
        backText: qsTr("Компьютеры")
        title: apps.computerName
        subtitle: qsTr("Выберите приложение")
        onBack: {
            if (apps.shell && apps.shell.pageHistory.length > 0) {
                apps.goBack()
            }
            else {
                apps.goSection("computers")
            }
        }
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

            ErrorBanner {
                width: parent.width
                visible: apps.hasInlineError
                tone: apps.errorTone
                text: apps.errorText
                canRetry: false
            }

            ErrorBanner {
                width: parent.width
                visible: !apps.leaseValid
                tone: "warning"
                text: qsTr("Запуск недоступен")
                detail: qsTr("Этот ПК не входит в активную сессию клуба. " +
                             "Начните сессию и подключитесь к её компьютеру.")
                canRetry: false
            }

            Label {
                width: parent.width
                visible: apps.computerUuid.length > 0
                text: qsTr("ПК: %1").arg(apps.computerName)
                color: Theme.textMuted
                font.pointSize: Theme.fontSmall
                elide: Text.ElideRight
            }

            RowLayout {
                width: parent.width
                visible: apps.autostartDesktop
                spacing: Theme.spaceM

                BusyIndicator {
                    running: visible
                    Layout.preferredWidth: 28
                    Layout.preferredHeight: 28
                }

                Label {
                    Layout.fillWidth: true
                    text: qsTr("Запускаем рабочий стол…")
                    color: Theme.text
                    font.pointSize: Theme.fontBody
                    wrapMode: Text.Wrap
                }
            }

            Column {
                width: parent.width
                spacing: Theme.spaceS
                visible: !apps.autostartDesktop

                Repeater {
                    id: appRepeater
                    model: apps.appModel

                    delegate: ComputerAppCard {
                        width: parent.width
                        appName: model.name ? String(model.name) : ""
                        boxArt: model.boxart ? model.boxart : ""
                        running: model.running === true
                        onActivated: apps.launch(
                                         index,
                                         String(model.name || ""),
                                         model.running === true)
                    }
                }
            }

            EmptyState {
                width: parent.width
                visible: apps.ready && appRepeater.count === 0
                title: qsTr("Приложения не найдены")
                text: qsTr("На этом компьютере пока нет доступных приложений.")
                actionText: qsTr("К компьютерам")
                onAction: apps.goSection("computers")
            }
        }
    }

    Connections {
        target: apps.appModel
        ignoreUnknownSignals: true

        function onComputerLost() {
            apps.goSection("computers")
        }
    }

    Connections {
        target: ComputerManager
        ignoreUnknownSignals: true

        function onLegionLeaseContextChanged() {
            apps.leaseContextRevision += 1
        }
    }
}
