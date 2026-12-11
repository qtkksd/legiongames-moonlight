import QtQuick 2.9
import QtQuick.Controls 2.2
import QtQuick.Layouts 1.3

import "Api.js" as Api
import "Theme.js" as Theme

// Full-screen legal update page. The server's `consent_current` covers only
// the User Agreement and the PDN consent; Policy revisions are returned by the
// revision-history response and open this page without becoming consent.
//
// The Policy is informational and is never a consent document. The two
// checkboxes and the submitted payload stay exactly the existing pair.
LegionView {
    id: documentsPage

    property bool agreementChecked: false
    property bool pdnChecked: false
    property bool submitting: false

    readonly property string agreementId: "user_agreement"
    readonly property string pdnId: "pdn_consent"
    readonly property string policyId: "privacy_policy"

    readonly property string agreementFallbackUrl: "https://legiongames.ru/user-agreement.pdf"
    readonly property string policyFallbackUrl: "https://legiongames.ru/policy.pdf"
    readonly property string consentFallbackUrl: "https://legiongames.ru/privacy-consent.pdf"

    readonly property var documents: {
        var list = api ? api.legalDocuments : []
        return list ? list : []
    }

    readonly property var revisions: {
        var list = api ? api.legalRevisions : []
        return list ? list : []
    }

    readonly property string agreementUrl: urlIn(documents, agreementId,
                                                 agreementFallbackUrl)
    readonly property string pdnUrl: urlIn(documents, pdnId, consentFallbackUrl)
    readonly property string policyUrl: urlIn(documents, policyId, policyFallbackUrl)

    // Fixed presentation order: agreement, PDN consent, then the informational
    // Policy. Each card lists every server-returned missed revision in
    // chronological order; the client never diffs document text itself.
    readonly property var documentItems: {
        var ids = [agreementId, pdnId, policyId]
        var fallbackTitles = [
            qsTr("Пользовательское соглашение"),
            qsTr("Согласие на обработку персональных данных"),
            qsTr("Политика обработки персональных данных")
        ]
        var fallbackUrls = [agreementFallbackUrl, consentFallbackUrl, policyFallbackUrl]
        var items = []
        var list = documents
        var revisionList = revisions
        for (var i = 0; i < ids.length; i++) {
            var doc = findIn(list, ids[i])
            items.push({
                id: ids[i],
                doc: doc,
                title: doc && String(doc.title || "").length > 0
                       ? String(doc.title) : fallbackTitles[i],
                url: urlIn(list, ids[i], fallbackUrls[i]),
                informational: ids[i] === policyId,
                revisions: revisionEntries(revisionList, ids[i], doc)
            })
        }
        return items
    }

    readonly property string ageNotice: api ? (api.ageNotice || "") : ""
    readonly property string ageNoticeText: ageNotice.length > 0
                                            ? ageNotice
                                            : qsTr("Сервис предназначен для лиц старше 18 лет.")

    readonly property bool canContinue: agreementChecked && pdnChecked &&
                                        !submitting && !serverBusy

    Component.onCompleted: pageScroll = documentsFlickable

    function findIn(list, documentId) {
        for (var i = 0; i < list.length; i++) {
            if (String(list[i].document_id || "") === String(documentId)) {
                return list[i]
            }
        }
        // Accept the shorter Policy id if a server build uses it.
        if (documentId === policyId) {
            for (var j = 0; j < list.length; j++) {
                if (String(list[j].document_id || "") === "policy") {
                    return list[j]
                }
            }
        }
        return null
    }

    function urlIn(list, documentId, fallback) {
        var doc = findIn(list, documentId)
        if (doc && String(doc.url || "").length > 0) {
            return String(doc.url)
        }
        return fallback
    }

    function pointsText(points) {
        if (!points || points.length === 0) {
            return ""
        }
        var text = ""
        for (var i = 0; i < points.length; i++) {
            var point = String(points[i] || "").trim()
            if (point.length === 0) {
                continue
            }
            text += (text.length > 0 ? ", " : "") + point
        }
        return text
    }

    // Point-number groups only; the server sends exact changed/added/removed
    // arrays and the page never invents a prose diff.
    function changeGroups(doc) {
        var groups = []
        if (!doc || !doc.changes) {
            return groups
        }
        var changed = pointsText(doc.changes.changed)
        var added = pointsText(doc.changes.added)
        var removed = pointsText(doc.changes.removed)
        if (changed.length > 0) {
            groups.push({ label: qsTr("Изменены пункты"), points: changed })
        }
        if (added.length > 0) {
            groups.push({ label: qsTr("Добавлены пункты"), points: added })
        }
        if (removed.length > 0) {
            groups.push({ label: qsTr("Удалены пункты"), points: removed })
        }
        return groups
    }

    // Server-returned missed revisions for one document, in the exact
    // per-document chain order sent by Django. Version strings are opaque and
    // must never be used to re-sort the chain. If the server supplied no
    // history array, one current entry keeps the page useful without
    // inventing a diff.
    function revisionEntries(revisionList, documentId, doc) {
        var entries = []
        for (var i = 0; i < revisionList.length; i++) {
            var revision = revisionList[i]
            if (String(revision.document_id || "") !== String(documentId)) {
                continue
            }
            entries.push({
                version: String(revision.version || ""),
                previousVersion: String(revision.previous_version || ""),
                effectiveAt: String(revision.effective_at || ""),
                groups: changeGroups(revision)
            })
        }

        if (doc) {
            var currentVersion = String(doc.version || "")
            var hasCurrent = false
            for (var j = 0; j < entries.length; j++) {
                if (entries[j].version === currentVersion) {
                    hasCurrent = true
                    break
                }
            }
            if (currentVersion.length > 0 && !hasCurrent) {
                entries.push({
                    version: currentVersion,
                    previousVersion: String(doc.previous_version || ""),
                    effectiveAt: String(doc.effective_at || ""),
                    groups: changeGroups(doc)
                })
            }
        }

        return entries
    }

    function versionText(entry) {
        if (!entry || entry.version.length === 0) {
            return ""
        }
        var text = qsTr("Редакция %1").arg(entry.version)
        if (entry.previousVersion.length > 0 &&
                entry.previousVersion !== entry.version) {
            text += " " + qsTr("(было %1)").arg(entry.previousVersion)
        }
        return text
    }

    function activate() {
        submitting = false
        clearError()
        if (agreementBox) {
            agreementBox.forceActiveFocus()
        }
    }

    function focusFirst() {
        agreementBox.forceActiveFocus()
    }

    function submit() {
        if (!canContinue) {
            return
        }
        clearError()
        submitting = true
        // The server contract remains exactly agreement + PDN consent. The
        // Policy is informational and is not part of the signed payload.
        // setConsent auto-submits for an existing account; only a legacy
        // backend without it needs the explicit call.
        if (!Api.setConsent(api, true, true)) {
            if (!Api.submitConsent(api)) {
                submitting = false
                showError("unsupported_capability", "", "consent")
            }
        }
        submitWatch.restart()
    }

    // If setConsent did not auto-submit (for example the tokens were already
    // cleared), try the explicit invokable instead of leaving the button busy.
    function submitFallback() {
        if (!submitting || serverBusy || appState === "signed_in") {
            return
        }
        if (!Api.submitConsent(api)) {
            submitting = false
            showError("unsupported_capability", "", "consent")
        }
    }

    function leave() {
        Api.logout(api)
    }

    Connections {
        target: documentsPage.api
        ignoreUnknownSignals: true

        function onFailed(op, code, message) {
            if (op === "legal_documents") {
                return
            }
            documentsPage.submitting = false
            documentsPage.showError(code, message, op)
        }

        function onStateChanged() {
            if (documentsPage.appState === "signed_in") {
                documentsPage.submitting = false
            }
        }

        function onLegalDocumentsChanged() {
            if (documentsPage.appState === "legal_update") {
                // A refresh after Continue may still return a newer revision;
                // let the user review and press Continue again.
                documentsPage.submitting = false
            }
        }
    }

    Timer {
        id: submitWatch
        interval: 700
        repeat: false
        onTriggered: documentsPage.submitFallback()
    }

    Rectangle {
        anchors.fill: parent
        color: Theme.bg
    }

    Flickable {
        id: documentsFlickable
        anchors.fill: parent
        anchors.margins: Theme.spaceXl
        contentWidth: width
        contentHeight: panel.height
        clip: true
        boundsBehavior: Flickable.OvershootBounds
        ScrollBar.vertical: LegionScrollBar {
            parent: documentsFlickable
            x: documentsFlickable.mirrored ? 0 : documentsFlickable.width - width
            y: 0
            height: documentsFlickable.height
        }

        NeonFrame {
            id: panel
            width: Math.min(parent.width - Theme.scrollbarGutter, 920)
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.horizontalCenterOffset: -Theme.scrollbarGutter / 2
            height: column.implicitHeight + Theme.spaceXxl * 2
            highlighted: true
            flicker: true

            ColumnLayout {
                id: column
                anchors.fill: parent
                anchors.margins: Theme.spaceXxl
                spacing: Theme.spaceL

                RowLayout {
                    Layout.fillWidth: true

                    Label {
                        Layout.fillWidth: true
                        text: qsTr("LegionGames")
                        color: Theme.accent
                        font.pointSize: Theme.fontTitle
                        font.bold: true
                    }

                    Label {
                        text: qsTr("Документы обновились")
                        color: Theme.textMuted
                        font.pointSize: Theme.fontSmall
                    }
                }

                Label {
                    Layout.fillWidth: true
                    text: qsTr("Проверьте изменения в документах")
                    color: Theme.text
                    font.pointSize: Theme.fontHero
                    font.bold: true
                    wrapMode: Text.Wrap
                }

                Label {
                    Layout.fillWidth: true
                    text: qsTr("Ниже перечислены пропущенные редакции и только изменившиеся пункты. " +
                               "Политика обработки персональных данных носит информационный характер.")
                    color: Theme.textMuted
                    font.pointSize: Theme.fontSubtitle
                    wrapMode: Text.Wrap
                }

                Repeater {
                    model: documentsPage.documentItems

                    delegate: NeonFrame {
                        Layout.fillWidth: true
                        Layout.preferredHeight: documentColumn.implicitHeight + Theme.spaceL * 2
                        panelColor: Theme.panelAlt

                        ColumnLayout {
                            id: documentColumn
                            anchors.fill: parent
                            anchors.margins: Theme.spaceL
                            spacing: Theme.spaceS

                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.spaceM

                                Label {
                                    Layout.fillWidth: true
                                    text: modelData.title
                                    color: Theme.text
                                    font.pointSize: Theme.fontCardTitle
                                    font.bold: true
                                    wrapMode: Text.Wrap
                                }

                                Label {
                                    visible: modelData.informational
                                    text: qsTr("для ознакомления")
                                    color: Theme.textDim
                                    font.pointSize: Theme.fontSmall
                                }
                            }

                            Text {
                                Layout.fillWidth: true
                                textFormat: Text.RichText
                                text: "<a href=\"" + modelData.url + "\">" +
                                      qsTr("Открыть документ") + "</a>"
                                color: Theme.textMuted
                                linkColor: Theme.accent
                                font.pointSize: Theme.fontBody
                                wrapMode: Text.Wrap
                                onLinkActivated: documentsPage.openUrl(link)
                            }

                            Label {
                                Layout.fillWidth: true
                                visible: modelData.informational
                                text: qsTr("Отдельного согласия по Политике не требуется.")
                                color: Theme.textDim
                                font.pointSize: Theme.fontSmall
                                wrapMode: Text.Wrap
                            }

                            // Every missed revision, oldest first. Each block
                            // is a server revision with point-only arrays.
                            Repeater {
                                model: modelData.revisions

                                delegate: ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: Theme.spaceXs

                                    Label {
                                        Layout.fillWidth: true
                                        text: documentsPage.versionText(modelData)
                                        color: Theme.text
                                        font.pointSize: Theme.fontBody
                                        font.bold: true
                                        wrapMode: Text.Wrap
                                    }

                                    Repeater {
                                        model: modelData.groups

                                        delegate: Label {
                                            Layout.fillWidth: true
                                            text: modelData.label + ": " + modelData.points
                                            color: Theme.text
                                            font.pointSize: Theme.fontBody
                                            wrapMode: Text.Wrap
                                        }
                                    }

                                    Label {
                                        Layout.fillWidth: true
                                        visible: modelData.groups.length === 0 &&
                                                 modelData.version.length > 0 &&
                                                 modelData.previousVersion.length > 0
                                        text: qsTr("Сервер не передал перечень пунктов для этой редакции.")
                                        color: Theme.textDim
                                        font.pointSize: Theme.fontSmall
                                        wrapMode: Text.Wrap
                                    }
                                }
                            }
                        }
                    }
                }

                // ---- the two existing consent documents ------------------
                RowLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spaceM
                    spacing: Theme.spaceS

                    CheckBox {
                        id: agreementBox
                        Layout.alignment: Qt.AlignTop
                        checked: documentsPage.agreementChecked
                        onToggled: documentsPage.agreementChecked = checked
                        Accessible.name: qsTr("Я принимаю пользовательское соглашение")
                    }

                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.RichText
                        text: qsTr("Я принимаю <a href=\"%1\">пользовательское соглашение</a>.")
                                  .arg(documentsPage.agreementUrl)
                        color: Theme.text
                        linkColor: Theme.accent
                        font.pointSize: Theme.fontSubtitle
                        wrapMode: Text.Wrap
                        onLinkActivated: documentsPage.openUrl(link)
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Theme.spaceS

                    CheckBox {
                        id: pdnBox
                        Layout.alignment: Qt.AlignTop
                        checked: documentsPage.pdnChecked
                        onToggled: documentsPage.pdnChecked = checked
                        Accessible.name: qsTr("Я даю согласие на обработку персональных данных")
                    }

                    Text {
                        Layout.fillWidth: true
                        textFormat: Text.RichText
                        text: qsTr("Я даю <a href=\"%1\">согласие на обработку персональных данных</a>.")
                                  .arg(documentsPage.pdnUrl)
                        color: Theme.text
                        linkColor: Theme.accent
                        font.pointSize: Theme.fontSubtitle
                        wrapMode: Text.Wrap
                        onLinkActivated: documentsPage.openUrl(link)
                    }
                }

                // Policy is shown next to the two consent documents as
                // information, never as a third checkbox or signed field.
                Text {
                    Layout.fillWidth: true
                    textFormat: Text.RichText
                    text: qsTr("<a href=\"%1\">Политика обработки персональных данных</a> — " +
                               "информационный документ, отдельного согласия не требует.")
                              .arg(documentsPage.policyUrl)
                    color: Theme.textMuted
                    linkColor: Theme.accent
                    font.pointSize: Theme.fontBody
                    wrapMode: Text.Wrap
                    onLinkActivated: documentsPage.openUrl(link)
                }

                Label {
                    Layout.fillWidth: true
                    text: documentsPage.ageNoticeText
                    color: Theme.textMuted
                    font.pointSize: Theme.fontBody
                    wrapMode: Text.Wrap
                }

                ErrorBanner {
                    Layout.fillWidth: true
                    visible: documentsPage.hasInlineError
                    tone: documentsPage.errorTone
                    text: documentsPage.errorText
                    detail: documentsPage.serverError
                    canRetry: documentsPage.canContinue
                    onRetry: documentsPage.submit()
                }

                RowLayout {
                    Layout.fillWidth: true
                    Layout.topMargin: Theme.spaceM
                    spacing: Theme.spaceM

                    BusyIndicator {
                        visible: documentsPage.submitting || documentsPage.serverBusy
                        running: visible
                        Layout.preferredWidth: 28
                        Layout.preferredHeight: 28
                    }

                    Item { Layout.fillWidth: true }

                    LegionButton {
                        kind: "ghost"
                        visible: documentsPage.handle.length > 0
                        text: qsTr("Выйти")
                        onClicked: documentsPage.leave()
                    }

                    LegionButton {
                        id: continueButton
                        kind: "primary"
                        enabled: documentsPage.canContinue
                        text: qsTr("Продолжить")
                        onClicked: documentsPage.submit()
                    }
                }
            }
        }
    }
}
