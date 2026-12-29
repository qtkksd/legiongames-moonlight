#pragma once

#include <QByteArray>
#include <QMap>
#include <QString>

// Pure helpers for the client update system:
// - tolerant version comparison for normal semver and `0.79.0-awg.12` builds
// - server update policy envelope parsing (`GET /app/v1/updates`)
// - NetBird `client-update status|install --json` parsing

struct ServerUpdatePolicy
{
    bool ok = false;
    QString requestId;
    QMap<QString, QString> moonlightMinimumVersions;
    QMap<QString, QString> netbirdMinimumVersions;
    QString pkgsBaseUrl;
    QString moonlightManifestUrl;
    QString netbirdManifestUrl;
    QString netbirdVersionUrl;

    QString minimumFor(const QString &component, const QString &platform) const;
};

struct NetbirdUpdateStatus
{
    bool parsed = false;
    bool supported = false;
    QString currentVersion;
    QString latestVersion;
    bool updateAvailable = false;
    bool required = false;
    bool installing = false;
    QString error;
};

struct NetbirdInstallResult
{
    bool parsed = false;
    bool ok = false;
    bool installing = false;
    QString currentVersion;
    QString latestVersion;
    QString message;
    QString error;
};

namespace UpdatePolicy
{
    // Returns -1, 0 or 1. Handles optional leading `v`, build metadata,
    // prerelease tags (including `awg.12` vs `awg.9`) and missing segments.
    int compareVersions(const QString &left, const QString &right);

    QString platformKey();

    bool parseServerPolicy(const QByteArray &raw, ServerUpdatePolicy *out,
                           QString *errorCode = nullptr);
    bool parseNetbirdStatus(const QByteArray &raw, NetbirdUpdateStatus *out,
                            QString *errorCode = nullptr);
    bool parseNetbirdInstall(const QByteArray &raw, NetbirdInstallResult *out,
                             QString *errorCode = nullptr);

    bool netbirdUpdateRequired(const NetbirdUpdateStatus &status,
                               const QString &serverMinimum,
                               QString *minimumOut = nullptr);
    bool netbirdUpdateAvailable(const NetbirdUpdateStatus &status,
                                const QString &serverMinimum, bool required);
}
