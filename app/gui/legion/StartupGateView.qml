import QtQuick 2.9
import QtQuick.Controls 2.2
import QtQuick.Layouts 1.3

import AutoUpdateChecker 1.0

import "Api.js" as Api
import "Theme.js" as Theme

// Blocking startup states: no vault, no network, revoked device, pending
// deletion, mandatory update. Exactly one primary action per state.
LegionView {
    id: gate

    readonly property string gateMode: shell ? (shell.gateMode || "checking") : "checking"
    readonly property bool updateGate: gateMode === "update"
    readonly property string updateComponent: {
        if (gate.shell && gate.shell.updateComponent &&
                String(gate.shell.updateComponent).length > 0) {
            return String(gate.shell.updateComponent)
        }
        if (gate.api && gate.api.serverUpdateComponent &&
                String(gate.api.serverUpdateComponent).length > 0) {
            return String(gate.api.serverUpdateComponent)
        }
        return "moonlight"
    }
    readonly property bool netbirdUpdate: updateComponent === "netbird"
    readonly property bool installing: netbirdUpdate
                                        ? AutoUpdateChecker.netbirdInstalling === true
                                        : AutoUpdateChecker.moonlightInstalling === true
    readonly property bool streamActive: AutoUpdateChecker.streamActive === true
    readonly property bool canInstall: !installing && !streamActive
    readonly property string currentVersion: netbirdUpdate
        ? String(AutoUpdateChecker.netbirdCurrentVersion || "")
        : String(AutoUpdateChecker.moonlightCurrentVersion || "")
    readonly property string currentDisplay: {
        if (netbirdUpdate) {
            return currentVersion.length > 0 ? currentVersion : qsTr("неизвестно")
        }
        var version = currentVersion.length > 0 ? currentVersion : "—"
        var build = Number(AutoUpdateChecker.moonlightCurrentBuild || 0)
        return build > 0 ? version + " (" + build + ")" : version
    }
    readonly property string latestVersion: netbirdUpdate
        ? String(AutoUpdateChecker.netbirdLatestVersion || "")
        : String(AutoUpdateChecker.moonlightLatestVersion || "")
    readonly property string minimumVersion: {
        if (netbirdUpdate) {
            if (AutoUpdateChecker.netbirdMinimumVersion) {
                return String(AutoUpdateChecker.netbirdMinimumVersion)
            }
        }
        else if (AutoUpdateChecker.moonlightMinimumVersion) {
            return String(AutoUpdateChecker.moonlightMinimumVersion)
        }
        if (gate.api && gate.api.serverUpdateMinimum) {
            return String(gate.api.serverUpdateMinimum)
        }
        return ""
    }
    readonly property string installError: {
        if (netbirdUpdate) {
            return String(AutoUpdateChecker.netbirdError || "")
        }
        return String(AutoUpdateChecker.moonlightUpdateError || "")
    }
    readonly property string installProgress: {
        if (!installing) {
            return ""
        }
        if (netbirdUpdate) {
            return String(AutoUpdateChecker.netbirdMessage || qsTr("Установка NetBird…"))
        }
        return qsTr("Загрузка и установка обновления…")
    }

    function activate() {
        if (primaryButton.enabled) {
            primaryButton.forceActiveFocus()
        }
        else {
            gate.forceActiveFocus()
        }
    }

    function focusFirst() {
        activate()
    }

    Rectangle {
        anchors.fill: parent
        color: Theme.bg
    }

    // Block pointer input to the app underneath while the gate is shown.
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        hoverEnabled: true
    }

    NeonFrame {
        id: panel
        width: Math.min(parent.width - Theme.spaceXxl * 2, 720)
        height: Math.min(contentColumn.implicitHeight + Theme.spaceXxl * 2,
                         parent.height - Theme.spaceXxl * 2)
        anchors.centerIn: parent
        highlighted: true
        flicker: true

        ColumnLayout {
            id: contentColumn
            anchors.fill: parent
            anchors.margins: Theme.spaceXxl
            spacing: Theme.spaceL

            Label {
                Layout.fillWidth: true
                text: qsTr("LegionGames")
                color: Theme.accent
                font.pointSize: Theme.fontSubtitle
                font.bold: true
            }

            Label {
                Layout.fillWidth: true
                text: {
                    if (gate.gateMode === "vault") {
                        return qsTr("Хранилище ключей недоступно")
                    }
                    if (gate.gateMode === "offline") {
                        return qsTr("Нет соединения")
                    }
                    if (gate.gateMode === "revoked") {
                        return qsTr("Устройство отозвано")
                    }
                    if (gate.gateMode === "deletion") {
                        return qsTr("Аккаунт удаляется")
                    }
                    if (gate.updateGate) {
                        return gate.netbirdUpdate
                                ? qsTr("Требуется обновить NetBird")
                                : qsTr("Требуется обновить Moonlight")
                    }
                    return qsTr("Проверяем состояние аккаунта")
                }
                color: Theme.text
                font.pointSize: Theme.fontHero
                font.bold: true
                wrapMode: Text.Wrap
            }

            Label {
                Layout.fillWidth: true
                text: {
                    if (gate.gateMode === "vault") {
                        return qsTr("Приложение не может открыть защищённое хранилище ключа устройства. " +
                                    "Аккаунт, клубы и оплата недоступны, пока хранилище не восстановлено.")
                    }
                    if (gate.gateMode === "offline") {
                        return qsTr("Проверьте интернет и повторите попытку. " +
                                    "Без соединения клубы, сессии и оплата недоступны.")
                    }
                    if (gate.gateMode === "revoked") {
                        return qsTr("Это устройство больше не привязано к аккаунту. " +
                                    "Восстановите доступ по слову восстановления: старое устройство будет отозвано.")
                    }
                    if (gate.gateMode === "deletion") {
                        return qsTr("Аккаунт ожидает удаления. Доступ только на чтение: " +
                                    "клубы и оплата отключены.")
                    }
                    if (gate.updateGate) {
                        if (gate.netbirdUpdate) {
                            return qsTr("Версия NetBird ниже минимальной. Обновите NetBird, " +
                                        "чтобы продолжить работу.")
                        }
                        return qsTr("Эта версия Moonlight больше не поддерживается. " +
                                    "Установите обновление, чтобы продолжить.")
                    }
                    return qsTr("Это займёт пару секунд.")
                }
                color: Theme.textMuted
                font.pointSize: Theme.fontBody
                wrapMode: Text.Wrap
            }

            ColumnLayout {
                Layout.fillWidth: true
                visible: gate.updateGate
                spacing: 2

                Label {
                    Layout.fillWidth: true
                    text: gate.netbirdUpdate
                          ? qsTr("Компонент: NetBird")
                          : qsTr("Компонент: Moonlight")
                    color: Theme.text
                    font.pointSize: Theme.fontBody
                    font.bold: true
                }

                Label {
                    Layout.fillWidth: true
                    text: qsTr("Установлено: %1").arg(gate.currentDisplay)
                    color: Theme.textMuted
                    font.pointSize: Theme.fontSmall
                    wrapMode: Text.Wrap
                }

                Label {
                    Layout.fillWidth: true
                    visible: gate.minimumVersion.length > 0
                    text: qsTr("Минимальная версия: %1").arg(gate.minimumVersion)
                    color: Theme.textMuted
                    font.pointSize: Theme.fontSmall
                    wrapMode: Text.Wrap
                }

                Label {
                    Layout.fillWidth: true
                    visible: gate.latestVersion.length > 0 &&
                             gate.latestVersion !== gate.minimumVersion
                    text: qsTr("Доступная версия: %1").arg(gate.latestVersion)
                    color: Theme.textMuted
                    font.pointSize: Theme.fontSmall
                    wrapMode: Text.Wrap
                }

                Label {
                    Layout.fillWidth: true
                    visible: gate.shell && gate.shell.serverUpdateMessage &&
                             String(gate.shell.serverUpdateMessage).length > 0
                    text: gate.shell ? String(gate.shell.serverUpdateMessage) : ""
                    color: Theme.textMuted
                    font.pointSize: Theme.fontSmall
                    wrapMode: Text.Wrap
                }
            }

            Label {
                Layout.fillWidth: true
                visible: gate.updateGate && gate.streamActive && !gate.installing
                text: qsTr("Обновление недоступно, пока идёт трансляция. " +
                           "Завершите игру и повторите.")
                color: Theme.warning
                font.pointSize: Theme.fontSmall
                wrapMode: Text.Wrap
            }

            Label {
                Layout.fillWidth: true
                visible: gate.updateGate && gate.installing &&
                         gate.installProgress.length > 0
                text: gate.installProgress
                color: Theme.text
                font.pointSize: Theme.fontBody
                wrapMode: Text.Wrap
            }

            Label {
                Layout.fillWidth: true
                visible: gate.updateGate && gate.installError.length > 0
                text: gate.installError
                color: Theme.warning
                font.pointSize: Theme.fontSmall
                wrapMode: Text.Wrap
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Theme.spaceM

                BusyIndicator {
                    visible: gate.gateMode === "checking" ||
                             (gate.updateGate && gate.installing)
                    running: visible
                    Layout.preferredWidth: 32
                    Layout.preferredHeight: 32
                }

                Item { Layout.fillWidth: true }

                LegionButton {
                    kind: "ghost"
                    visible: !gate.updateGate &&
                             (gate.gateMode === "vault" || gate.gateMode === "deletion")
                    text: qsTr("Выйти")
                    onClicked: Api.logout(gate.api)
                }

                LegionButton {
                    kind: "secondary"
                    visible: !gate.updateGate && gate.gateMode === "revoked"
                    text: qsTr("Выйти")
                    onClicked: Api.logout(gate.api)
                }

                LegionButton {
                    id: primaryButton
                    kind: "primary"
                    focus: true
                    enabled: !gate.updateGate || gate.canInstall
                    text: {
                        if (gate.updateGate) {
                            if (gate.installing) {
                                return qsTr("Установка…")
                            }
                            if (gate.netbirdUpdate) {
                                return qsTr("Обновить NetBird")
                            }
                            if (AutoUpdateChecker.updateUrl.length > 0) {
                                return qsTr("Обновить Moonlight")
                            }
                            return qsTr("Проверить обновления")
                        }
                        if (gate.gateMode === "revoked") {
                            return qsTr("Восстановить доступ")
                        }
                        if (gate.gateMode === "deletion") {
                            return qsTr("Выйти")
                        }
                        return qsTr("Повторить")
                    }
                    onClicked: {
                        if (gate.updateGate) {
                            if (!gate.canInstall) {
                                return
                            }
                            if (gate.netbirdUpdate) {
                                AutoUpdateChecker.installNetbirdUpdate()
                            }
                            else if (AutoUpdateChecker.updateUrl.length > 0) {
                                AutoUpdateChecker.installUpdate(AutoUpdateChecker.updateUrl)
                            }
                            else {
                                AutoUpdateChecker.checkForUpdates()
                            }
                            return
                        }
                        if (gate.gateMode === "revoked") {
                            if (gate.shell) {
                                gate.shell.recoveryVisible = true
                            }
                            return
                        }
                        if (gate.gateMode === "deletion") {
                            Api.logout(gate.api)
                            return
                        }
                        AutoUpdateChecker.checkForUpdates()
                        Api.retryFailedStep(gate.api)
                        Api.refreshMe(gate.api)
                    }
                }
            }

            Label {
                Layout.fillWidth: true
                visible: !gate.updateGate && gate.serverError.length > 0
                text: Api.errorText(gate.serverErrorCode, gate.serverError)
                color: Theme.warning
                font.pointSize: Theme.fontSmall
                wrapMode: Text.Wrap
            }
        }
    }

    ErrorBanner {
        visible: !gate.updateGate &&
                 (gate.serverErrorCode === "client_update_required" ||
                  gate.serverErrorCode === "netbird_update_required")
        tone: "warning"
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: Theme.spaceXl
        text: gate.serverErrorCode === "netbird_update_required"
              ? qsTr("Обновите NetBird, чтобы продолжить.")
              : qsTr("Обновите приложение, чтобы продолжить.")
        canRetry: false
    }
}
