#pragma once

#include <QByteArray>
#include <QJsonObject>
#include <QList>
#include <QString>
#include <QStringList>

// Point-number change lists from GET /app/v1/legal/documents. The server sends
// only exact document point numbers; the app must not render a prose diff.
struct LegalDocumentChanges
{
    QStringList changed;
    QStringList added;
    QStringList removed;

    bool isEmpty() const
    {
        return changed.isEmpty() && added.isEmpty() && removed.isEmpty();
    }
};

// Current legal document as returned by the public
// GET /app/v1/legal/documents endpoint.
struct LegalDocumentInfo
{
    QString documentId;
    QString version;
    QString previousVersion;
    QString sha256;
    QString url;
    QString locale;
    QString title;
    QString effectiveAt;
    LegalDocumentChanges changes;
};

// One missed revision returned for a document whose known version is older.
// The server owns the history and the point-only arrays; the client only
// groups and displays these entries.
struct LegalRevisionInfo
{
    QString documentId;
    QString version;
    QString previousVersion;
    QString url;
    QString locale;
    QString effectiveAt;
    LegalDocumentChanges changes;
};

// Builds the signed consent payload. The payload layout is fixed by Contract
// v1.4 §7: it must be byte-identical on the client and on the server because
// the signature covers the exact bytes that are sent.
class Consent
{
public:
    static QString userAgreementId();
    static QString pdnConsentId();
    static QString privacyPolicyId();

    // Documents the app advertises on the first-run screen. They carry the
    // production URLs and no local version/hash: the server stamps the current
    // version and hash into the consent record.
    static QList<LegalDocumentInfo> staticDocuments();

    // Parses the legal/documents response. Fails closed when the two gating
    // documents are not present with a version and a 64-hex SHA-256.
    static bool documentsFromJson(const QJsonObject &response,
                                  QList<LegalDocumentInfo> *documents,
                                  QString *errorCode);

    // Parses optional missed revision entries: a top-level `revisions` array
    // and/or a per-document `revisions` array. Each entry uses the same
    // point-only changes object. Returns an empty list when the response has
    // no history (for example the baseline was unknown).
    static QList<LegalRevisionInfo> revisionsFromJson(const QJsonObject &response);

    // Maps document_id -> version for every document that carries a version.
    // Used for the per-install "last seen" comparison; Policy is included so a
    // Policy-only revision can open the informational page once.
    static QJsonObject versionMap(const QList<LegalDocumentInfo> &documents);

    // True when every versioned document in `documents` has the same version in
    // `seen`. An empty map or an empty document list is not a match.
    static bool versionMapMatches(const QJsonObject &seen,
                                  const QList<LegalDocumentInfo> &documents);

    static bool find(const QList<LegalDocumentInfo> &documents, const QString &documentId,
                     LegalDocumentInfo *out);

    // Returns an empty object and sets errorCode when the inputs cannot form a
    // valid consent (no current documents, missing checkbox, no ceremony).
    static QJsonObject buildPayload(const QString &ceremonyId, bool agreement, bool pdnConsent,
                                    const QList<LegalDocumentInfo> &documents,
                                    const QString &deviceLabel, const QString &appVersion,
                                    const QString &clientAcceptedAt,
                                    QString *errorCode,
                                    const QString &referralCode = QString());

    // Exact bytes that are signed. `payload` is sent as a JSON string with the
    // same bytes, so no cross-language canonicalisation is needed.
    static QByteArray signedBytes(const QJsonObject &payload);

    // Registration-only referral attribution. The builder reads the pending
    // code when the explicit buildPayload argument is empty; callers clear it
    // after the registration response and before any other consent ceremony.
    static void setPendingReferralCode(const QString &code);

    // True when a stored consent record still matches the current documents.
    static bool isCurrent(const QJsonObject &storedRecord,
                          const QList<LegalDocumentInfo> &documents);
};
