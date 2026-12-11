#include "consent.h"

#include "cryptoutil.h"

#include <QJsonArray>
#include <QJsonValue>
#include <QRegularExpression>

namespace {

const char kUserAgreement[] = "user_agreement";
const char kPdnConsent[] = "pdn_consent";
const char kPrivacyPolicy[] = "privacy_policy";
const char kLocale[] = "ru-RU";

QString s_pendingReferralCode;

QStringList stringList(const QJsonValue &value)
{
    QStringList list;
    if (value.isArray()) {
        for (const QJsonValue &item : value.toArray()) {
            const QString text = item.toString().trimmed();
            if (!text.isEmpty()) {
                list.append(text);
            }
        }
    }
    else if (value.isString()) {
        // A single point number is accepted so the parser does not lose data if
        // a server build emits a scalar instead of a one-element array.
        const QString text = value.toString().trimmed();
        if (!text.isEmpty()) {
            list.append(text);
        }
    }
    return list;
}

LegalDocumentChanges changesFromJson(const QJsonObject &object)
{
    LegalDocumentChanges changes;
    QJsonObject source = object.value(QStringLiteral("changes")).toObject();
    if (source.isEmpty()) {
        // Tolerate the three arrays at the document level when a server build
        // has not wrapped them in `changes` yet.
        source = object;
    }
    changes.changed = stringList(source.value(QStringLiteral("changed")));
    changes.added = stringList(source.value(QStringLiteral("added")));
    changes.removed = stringList(source.value(QStringLiteral("removed")));
    return changes;
}

bool isValidSha256(const QString &value)
{
    static const QRegularExpression hex(QStringLiteral("^[0-9a-fA-F]{64}$"));
    return hex.match(value).hasMatch();
}

bool pickDocument(const QList<LegalDocumentInfo> &documents, const QString &documentId,
                  LegalDocumentInfo *out)
{
    bool found = false;
    for (const LegalDocumentInfo &document : documents) {
        if (document.documentId != documentId) {
            continue;
        }
        if (!found || document.locale == QLatin1String(kLocale)) {
            if (out) {
                *out = document;
            }
            found = true;
        }
        if (document.locale == QLatin1String(kLocale)) {
            break;
        }
    }
    return found;
}

bool documentEntry(const LegalDocumentInfo &document, QJsonObject *out)
{
    if (document.documentId.isEmpty()) {
        return false;
    }

    const bool hasVersion = !document.version.isEmpty();
    const bool hasHash = !document.sha256.isEmpty();
    if (hasVersion != hasHash) {
        return false;
    }
    if (hasVersion && !isValidSha256(document.sha256)) {
        return false;
    }
    if (!hasVersion && document.url.isEmpty()) {
        return false;
    }

    QJsonObject entry;
    entry.insert(QStringLiteral("document_id"), document.documentId);
    if (hasVersion) {
        entry.insert(QStringLiteral("sha256"), document.sha256.toLower());
        entry.insert(QStringLiteral("version"), document.version);
    }
    if (!document.url.isEmpty()) {
        entry.insert(QStringLiteral("url"), document.url);
    }
    if (out) {
        *out = entry;
    }
    return true;
}

} // namespace

QString Consent::userAgreementId()
{
    return QString::fromLatin1(kUserAgreement);
}

QString Consent::pdnConsentId()
{
    return QString::fromLatin1(kPdnConsent);
}

QString Consent::privacyPolicyId()
{
    return QString::fromLatin1(kPrivacyPolicy);
}

QList<LegalDocumentInfo> Consent::staticDocuments()
{
    LegalDocumentInfo agreement;
    agreement.documentId = userAgreementId();
    agreement.url = QStringLiteral("https://legiongames.ru/user-agreement.pdf");
    agreement.locale = QString::fromLatin1(kLocale);

    LegalDocumentInfo pdn;
    pdn.documentId = pdnConsentId();
    pdn.url = QStringLiteral("https://legiongames.ru/privacy-consent.pdf");
    pdn.locale = QString::fromLatin1(kLocale);

    QList<LegalDocumentInfo> documents;
    documents.append(agreement);
    documents.append(pdn);
    return documents;
}

bool Consent::documentsFromJson(const QJsonObject &response,
                                QList<LegalDocumentInfo> *documents, QString *errorCode)
{
    if (documents == nullptr) {
        if (errorCode) {
            *errorCode = QStringLiteral("legal_unavailable");
        }
        return false;
    }
    documents->clear();

    const QJsonValue value = response.value(QStringLiteral("documents"));
    if (!value.isArray()) {
        if (errorCode) {
            *errorCode = QStringLiteral("legal_unavailable");
        }
        return false;
    }

    for (const QJsonValue &item : value.toArray()) {
        const QJsonObject object = item.toObject();
        LegalDocumentInfo document;
        document.documentId = object.value(QStringLiteral("document_id")).toString();
        document.version = object.value(QStringLiteral("version")).toString();
        document.previousVersion =
            object.value(QStringLiteral("previous_version")).toString();
        document.sha256 = object.value(QStringLiteral("sha256")).toString();
        document.url = object.value(QStringLiteral("url")).toString();
        document.locale = object.value(QStringLiteral("locale")).toString();
        document.title = object.value(QStringLiteral("title")).toString();
        document.effectiveAt = object.value(QStringLiteral("effective_at")).toString();
        document.changes = changesFromJson(object);
        if (document.documentId.isEmpty()) {
            continue;
        }
        documents->append(document);
    }

    LegalDocumentInfo agreement;
    LegalDocumentInfo pdn;
    if (!pickDocument(*documents, userAgreementId(), &agreement) ||
        !pickDocument(*documents, pdnConsentId(), &pdn) ||
        !documentEntry(agreement, nullptr) || !documentEntry(pdn, nullptr)) {
        documents->clear();
        if (errorCode) {
            *errorCode = QStringLiteral("legal_unavailable");
        }
        return false;
    }

    if (errorCode) {
        errorCode->clear();
    }
    return true;
}

bool Consent::find(const QList<LegalDocumentInfo> &documents, const QString &documentId,
                   LegalDocumentInfo *out)
{
    return pickDocument(documents, documentId, out);
}

QList<LegalRevisionInfo> Consent::revisionsFromJson(const QJsonObject &response)
{
    QList<LegalRevisionInfo> revisions;
    auto append = [&revisions](const QJsonObject &object, const QString &fallbackId) {
        LegalRevisionInfo revision;
        revision.documentId =
            object.value(QStringLiteral("document_id")).toString(fallbackId);
        revision.version = object.value(QStringLiteral("version")).toString();
        revision.previousVersion =
            object.value(QStringLiteral("previous_version")).toString();
        revision.url = object.value(QStringLiteral("url")).toString();
        revision.locale = object.value(QStringLiteral("locale")).toString();
        revision.effectiveAt = object.value(QStringLiteral("effective_at")).toString();
        revision.changes = changesFromJson(object);
        if (revision.documentId.isEmpty() || revision.version.isEmpty()) {
            return;
        }
        for (const LegalRevisionInfo &existing : revisions) {
            if (existing.documentId == revision.documentId &&
                existing.version == revision.version) {
                return;
            }
        }
        revisions.append(revision);
    };

    const QJsonValue topLevel = response.value(QStringLiteral("revisions"));
    if (topLevel.isArray()) {
        for (const QJsonValue &item : topLevel.toArray()) {
            append(item.toObject(), QString());
        }
    }
    else if (topLevel.isObject()) {
        const QJsonObject byDocument = topLevel.toObject();
        for (auto it = byDocument.constBegin(); it != byDocument.constEnd(); ++it) {
            if (!it.value().isArray()) {
                continue;
            }
            for (const QJsonValue &item : it.value().toArray()) {
                append(item.toObject(), it.key());
            }
        }
    }

    const QJsonValue rawDocuments = response.value(QStringLiteral("documents"));
    if (rawDocuments.isArray()) {
        for (const QJsonValue &item : rawDocuments.toArray()) {
            const QJsonObject object = item.toObject();
            const QString documentId =
                object.value(QStringLiteral("document_id")).toString();
            const QJsonValue nested = object.value(QStringLiteral("revisions"));
            if (!nested.isArray()) {
                continue;
            }
            for (const QJsonValue &revision : nested.toArray()) {
                append(revision.toObject(), documentId);
            }
        }
    }

    return revisions;
}

QJsonObject Consent::buildPayload(const QString &ceremonyId, bool agreement, bool pdnConsent,
                                  const QList<LegalDocumentInfo> &documents,
                                  const QString &deviceLabel, const QString &appVersion,
                                  const QString &clientAcceptedAt, QString *errorCode,
                                  const QString &referralCode)
{
    if (!agreement || !pdnConsent) {
        if (errorCode) {
            *errorCode = QStringLiteral("consent_required");
        }
        return QJsonObject();
    }
    if (ceremonyId.isEmpty() || clientAcceptedAt.isEmpty()) {
        if (errorCode) {
            *errorCode = QStringLiteral("consent_invalid");
        }
        return QJsonObject();
    }

    LegalDocumentInfo agreementDocument;
    LegalDocumentInfo pdnDocument;
    if (!pickDocument(documents, userAgreementId(), &agreementDocument) ||
        !pickDocument(documents, pdnConsentId(), &pdnDocument)) {
        if (errorCode) {
            *errorCode = QStringLiteral("legal_unavailable");
        }
        return QJsonObject();
    }

    QJsonObject agreementEntry;
    QJsonObject pdnEntry;
    if (!documentEntry(agreementDocument, &agreementEntry) ||
        !documentEntry(pdnDocument, &pdnEntry)) {
        if (errorCode) {
            *errorCode = QStringLiteral("legal_unavailable");
        }
        return QJsonObject();
    }

    QJsonArray documentArray;
    documentArray.append(agreementEntry);
    documentArray.append(pdnEntry);

    QJsonObject payload;
    payload.insert(QStringLiteral("v"), 1);
    payload.insert(QStringLiteral("ceremony_id"), ceremonyId);
    payload.insert(QStringLiteral("surface"), QStringLiteral("app"));
    payload.insert(QStringLiteral("agreement"), true);
    payload.insert(QStringLiteral("pdn_consent"), true);
    payload.insert(QStringLiteral("locale"), QString::fromLatin1(kLocale));
    payload.insert(QStringLiteral("client_accepted_at"), clientAcceptedAt);
    payload.insert(QStringLiteral("documents"), documentArray);
    payload.insert(QStringLiteral("device_label"),
                   deviceLabel.isEmpty() ? QStringLiteral("PC") : deviceLabel);
    payload.insert(QStringLiteral("app_version"),
                   appVersion.isEmpty() ? QStringLiteral("0.0.0+0") : appVersion);

    // Optional referral attribution. The key is omitted when empty so the
    // payload for an invitation-free registration stays byte-identical to the
    // previously accepted schema.
    QString referral = referralCode.trimmed();
    if (referral.isEmpty()) {
        referral = s_pendingReferralCode.trimmed();
    }
    if (!referral.isEmpty()) {
        payload.insert(QStringLiteral("referral_code"), referral);
    }

    if (errorCode) {
        errorCode->clear();
    }
    return payload;
}

QByteArray Consent::signedBytes(const QJsonObject &payload)
{
    return CryptoUtil::canonicalJson(payload);
}

void Consent::setPendingReferralCode(const QString &code)
{
    s_pendingReferralCode = code.trimmed();
}

bool Consent::versionMapMatches(const QJsonObject &seen,
                                const QList<LegalDocumentInfo> &documents)
{
    if (seen.isEmpty() || documents.isEmpty()) {
        return false;
    }

    bool checked = false;
    for (const LegalDocumentInfo &document : documents) {
        if (document.documentId.isEmpty() || document.version.isEmpty()) {
            continue;
        }
        checked = true;
        if (seen.value(document.documentId).toString() != document.version) {
            return false;
        }
    }
    return checked;
}

QJsonObject Consent::versionMap(const QList<LegalDocumentInfo> &documents)
{
    QJsonObject map;
    for (const LegalDocumentInfo &document : documents) {
        if (document.documentId.isEmpty() || document.version.isEmpty()) {
            continue;
        }
        map.insert(document.documentId, document.version);
    }
    return map;
}

bool Consent::isCurrent(const QJsonObject &storedRecord,
                        const QList<LegalDocumentInfo> &documents)
{
    if (!storedRecord.value(QStringLiteral("agreement")).toBool(false) ||
        !storedRecord.value(QStringLiteral("pdn_consent")).toBool(false)) {
        return false;
    }

    const QJsonValue stored = storedRecord.value(QStringLiteral("documents"));
    if (!stored.isArray()) {
        return false;
    }

    for (const QString &documentId : {userAgreementId(), pdnConsentId()}) {
        LegalDocumentInfo current;
        if (!pickDocument(documents, documentId, &current)) {
            return false;
        }

        bool matched = false;
        for (const QJsonValue &item : stored.toArray()) {
            const QJsonObject object = item.toObject();
            if (object.value(QStringLiteral("document_id")).toString() != documentId) {
                continue;
            }
            matched = object.value(QStringLiteral("version")).toString() == current.version &&
                      object.value(QStringLiteral("sha256")).toString().toLower() ==
                          current.sha256.toLower();
            if (matched) {
                break;
            }
        }

        if (!matched) {
            return false;
        }
    }

    return true;
}
