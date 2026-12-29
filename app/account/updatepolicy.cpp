#include "updatepolicy.h"

#include <QJsonDocument>
#include <QJsonObject>
#include <QJsonParseError>
#include <QJsonValue>
#include <QStringList>
#include <QVector>

namespace {

QString normalizeVersion(QString value)
{
    value = value.trimmed();
    if (value.startsWith(QLatin1Char('v')) || value.startsWith(QLatin1Char('V'))) {
        if (value.size() > 1 && value.at(1).isDigit()) {
            value.remove(0, 1);
        }
    }
    const int plus = value.indexOf(QLatin1Char('+'));
    if (plus >= 0) {
        value.truncate(plus);
    }
    return value.trimmed();
}

QVector<QString> tokenizeIdentifier(const QString &identifier)
{
    QVector<QString> tokens;
    QString current;
    bool currentNumeric = false;
    bool haveCurrent = false;
    for (const QChar character : identifier) {
        const bool numeric = character.isDigit();
        if (haveCurrent && numeric != currentNumeric) {
            tokens.append(current);
            current.clear();
        }
        current.append(character);
        currentNumeric = numeric;
        haveCurrent = true;
    }
    if (haveCurrent && !current.isEmpty()) {
        tokens.append(current);
    }
    return tokens;
}

int compareNumericStrings(const QString &left, const QString &right)
{
    int l = 0;
    while (l + 1 < left.size() && left.at(l) == QLatin1Char('0')) {
        ++l;
    }
    int r = 0;
    while (r + 1 < right.size() && right.at(r) == QLatin1Char('0')) {
        ++r;
    }
    const QString a = left.mid(l);
    const QString b = right.mid(r);
    if (a.size() != b.size()) {
        return a.size() < b.size() ? -1 : 1;
    }
    const int comparison = QString::compare(a, b);
    return comparison < 0 ? -1 : (comparison > 0 ? 1 : 0);
}

bool isNumeric(const QString &value)
{
    if (value.isEmpty()) {
        return false;
    }
    for (const QChar character : value) {
        if (!character.isDigit()) {
            return false;
        }
    }
    return true;
}

int compareIdentifier(const QString &left, const QString &right)
{
    const QVector<QString> a = tokenizeIdentifier(left);
    const QVector<QString> b = tokenizeIdentifier(right);
    const int count = qMin(a.size(), b.size());
    for (int i = 0; i < count; ++i) {
        const bool aNumeric = isNumeric(a.at(i));
        const bool bNumeric = isNumeric(b.at(i));
        if (aNumeric && bNumeric) {
            const int comparison = compareNumericStrings(a.at(i), b.at(i));
            if (comparison != 0) {
                return comparison;
            }
        }
        else if (aNumeric != bNumeric) {
            // Semver: numeric identifiers have lower precedence than
            // alphanumeric identifiers.
            return aNumeric ? -1 : 1;
        }
        else {
            const int comparison = QString::compare(a.at(i), b.at(i), Qt::CaseInsensitive);
            if (comparison != 0) {
                return comparison < 0 ? -1 : 1;
            }
        }
    }
    if (a.size() == b.size()) {
        return 0;
    }
    // Semver: a larger set of prerelease fields has higher precedence.
    return a.size() < b.size() ? -1 : 1;
}

int comparePrerelease(const QString &left, const QString &right)
{
    QVector<QString> a;
    QVector<QString> b;
    for (const QString &part : left.split(QLatin1Char('.'))) {
        if (!part.isEmpty()) {
            a.append(part);
        }
    }
    for (const QString &part : right.split(QLatin1Char('.'))) {
        if (!part.isEmpty()) {
            b.append(part);
        }
    }
    // A hyphen may also separate identifiers (`awg-12`). Flatten those tokens
    // only when no dot structure exists on either side.
    if (a.size() == 1 && a.first().contains(QLatin1Char('-'))) {
        a.clear();
        for (const QString &part : left.split(QLatin1Char('-'))) {
            if (!part.isEmpty()) {
                a.append(part);
            }
        }
    }
    if (b.size() == 1 && b.first().contains(QLatin1Char('-'))) {
        b.clear();
        for (const QString &part : right.split(QLatin1Char('-'))) {
            if (!part.isEmpty()) {
                b.append(part);
            }
        }
    }
    const int count = qMin(a.size(), b.size());
    for (int i = 0; i < count; ++i) {
        const int comparison = compareIdentifier(a.at(i), b.at(i));
        if (comparison != 0) {
            return comparison;
        }
    }
    if (a.size() == b.size()) {
        return 0;
    }
    return a.size() < b.size() ? -1 : 1;
}

struct ParsedVersion
{
    QVector<QString> core;
    QString prerelease;
};

ParsedVersion parseVersion(const QString &raw)
{
    ParsedVersion parsed;
    const QString normalized = normalizeVersion(raw);
    const int dash = normalized.indexOf(QLatin1Char('-'));
    QString core = normalized;
    if (dash >= 0) {
        core = normalized.left(dash);
        parsed.prerelease = normalized.mid(dash + 1);
    }
    for (const QString &part : core.split(QLatin1Char('.'))) {
        if (!part.isEmpty()) {
            parsed.core.append(part);
        }
    }
    return parsed;
}

bool extractJsonObject(const QByteArray &raw, QJsonObject *out)
{
    if (out == nullptr) {
        return false;
    }
    const int first = raw.indexOf('{');
    const int last = raw.lastIndexOf('}');
    if (first < 0 || last < first) {
        return false;
    }
    QJsonParseError error;
    const QJsonDocument document =
        QJsonDocument::fromJson(raw.mid(first, last - first + 1), &error);
    if (error.error != QJsonParseError::NoError || !document.isObject()) {
        return false;
    }
    *out = document.object();
    return true;
}

QMap<QString, QString> parseMinimumVersions(const QJsonObject &parent,
                                            const QString &key)
{
    QMap<QString, QString> result;
    const QJsonObject minimum = parent.value(key).toObject();
    for (auto it = minimum.constBegin(); it != minimum.constEnd(); ++it) {
        if (it.value().isString()) {
            const QString version = it.value().toString().trimmed();
            if (!version.isEmpty()) {
                result.insert(it.key().toLower(), version);
            }
        }
    }
    return result;
}

bool parseJsonResponse(const QByteArray &raw, QJsonObject *object,
                       QString *errorCode, const QString &prefix)
{
    if (!extractJsonObject(raw, object)) {
        if (errorCode) {
            *errorCode = prefix + QStringLiteral("_malformed");
        }
        return false;
    }
    if (object->value(QStringLiteral("ok")).isBool() &&
            !object->value(QStringLiteral("ok")).toBool() &&
            !object->contains(QStringLiteral("error")) &&
            !object->contains(QStringLiteral("supported")) &&
            !object->contains(QStringLiteral("installing"))) {
        if (errorCode) {
            *errorCode = prefix + QStringLiteral("_rejected");
        }
        return false;
    }
    if (errorCode) {
        errorCode->clear();
    }
    return true;
}

} // namespace

QString ServerUpdatePolicy::minimumFor(const QString &component,
                                       const QString &platform) const
{
    const QString key = platform.trimmed().toLower();
    if (component == QLatin1String("moonlight")) {
        return moonlightMinimumVersions.value(key);
    }
    if (component == QLatin1String("netbird")) {
        return netbirdMinimumVersions.value(key);
    }
    return QString();
}

namespace UpdatePolicy {

int compareVersions(const QString &left, const QString &right)
{
    const ParsedVersion a = parseVersion(left);
    const ParsedVersion b = parseVersion(right);

    if (a.core.isEmpty() || b.core.isEmpty()) {
        const QString na = normalizeVersion(left);
        const QString nb = normalizeVersion(right);
        if (na.isEmpty() && nb.isEmpty()) {
            return 0;
        }
        if (na.isEmpty()) {
            return -1;
        }
        if (nb.isEmpty()) {
            return 1;
        }
        const int comparison = QString::compare(na, nb, Qt::CaseInsensitive);
        return comparison < 0 ? -1 : (comparison > 0 ? 1 : 0);
    }

    const int count = qMax(a.core.size(), b.core.size());
    for (int i = 0; i < count; ++i) {
        const QString av = i < a.core.size() ? a.core.at(i) : QStringLiteral("0");
        const QString bv = i < b.core.size() ? b.core.at(i) : QStringLiteral("0");
        if (isNumeric(av) && isNumeric(bv)) {
            const int comparison = compareNumericStrings(av, bv);
            if (comparison != 0) {
                return comparison;
            }
        }
        else {
            const int comparison = compareIdentifier(av, bv);
            if (comparison != 0) {
                return comparison;
            }
        }
    }

    if (a.prerelease.isEmpty() && b.prerelease.isEmpty()) {
        return 0;
    }
    if (a.prerelease.isEmpty()) {
        // Normal semver: a release is newer than a prerelease of the same core.
        return 1;
    }
    if (b.prerelease.isEmpty()) {
        return -1;
    }
    return comparePrerelease(a.prerelease, b.prerelease);
}

QString platformKey()
{
#if defined(Q_OS_WIN32)
    return QStringLiteral("windows");
#elif defined(Q_OS_DARWIN) || defined(Q_OS_MACOS)
    return QStringLiteral("macos");
#else
    return QStringLiteral("linux");
#endif
}

bool parseServerPolicy(const QByteArray &raw, ServerUpdatePolicy *out,
                       QString *errorCode)
{
    if (out == nullptr) {
        if (errorCode) {
            *errorCode = QStringLiteral("update_policy_malformed");
        }
        return false;
    }
    *out = ServerUpdatePolicy();

    QJsonObject object;
    if (!parseJsonResponse(raw, &object, errorCode,
                           QStringLiteral("update_policy"))) {
        return false;
    }
    if (object.value(QStringLiteral("ok")).isBool() &&
            !object.value(QStringLiteral("ok")).toBool()) {
        if (errorCode) {
            *errorCode = QStringLiteral("update_policy_rejected");
        }
        return false;
    }

    ServerUpdatePolicy policy;
    policy.ok = true;
    policy.requestId = object.value(QStringLiteral("request_id")).toString();
    policy.moonlightMinimumVersions =
        parseMinimumVersions(object.value(QStringLiteral("moonlight")).toObject(),
                             QStringLiteral("minimum_version"));
    policy.netbirdMinimumVersions =
        parseMinimumVersions(object.value(QStringLiteral("netbird")).toObject(),
                             QStringLiteral("minimum_version"));

    const QJsonObject pkgs = object.value(QStringLiteral("pkgs")).toObject();
    policy.pkgsBaseUrl = pkgs.value(QStringLiteral("base_url")).toString().trimmed();
    policy.moonlightManifestUrl =
        pkgs.value(QStringLiteral("moonlight_manifest_url")).toString().trimmed();
    policy.netbirdManifestUrl =
        pkgs.value(QStringLiteral("netbird_manifest_url")).toString().trimmed();
    policy.netbirdVersionUrl =
        pkgs.value(QStringLiteral("netbird_version_url")).toString().trimmed();

    *out = policy;
    if (errorCode) {
        errorCode->clear();
    }
    return true;
}

bool parseNetbirdStatus(const QByteArray &raw, NetbirdUpdateStatus *out,
                        QString *errorCode)
{
    if (out == nullptr) {
        if (errorCode) {
            *errorCode = QStringLiteral("netbird_status_malformed");
        }
        return false;
    }
    *out = NetbirdUpdateStatus();

    QJsonObject object;
    if (!parseJsonResponse(raw, &object, errorCode,
                           QStringLiteral("netbird_status"))) {
        return false;
    }

    NetbirdUpdateStatus status;
    status.parsed = true;
    status.supported = object.value(QStringLiteral("supported")).toBool(false);
    status.currentVersion =
        object.value(QStringLiteral("current_version")).toString().trimmed();
    status.latestVersion =
        object.value(QStringLiteral("latest_version")).toString().trimmed();
    status.updateAvailable =
        object.value(QStringLiteral("update_available")).toBool(false);
    status.required = object.value(QStringLiteral("required")).toBool(false);
    status.installing = object.value(QStringLiteral("installing")).toBool(false);
    status.error = object.value(QStringLiteral("error")).toString().trimmed();

    *out = status;
    if (errorCode) {
        errorCode->clear();
    }
    return true;
}

bool parseNetbirdInstall(const QByteArray &raw, NetbirdInstallResult *out,
                         QString *errorCode)
{
    if (out == nullptr) {
        if (errorCode) {
            *errorCode = QStringLiteral("netbird_install_malformed");
        }
        return false;
    }
    *out = NetbirdInstallResult();

    QJsonObject object;
    if (!parseJsonResponse(raw, &object, errorCode,
                           QStringLiteral("netbird_install"))) {
        return false;
    }

    NetbirdInstallResult result;
    result.parsed = true;
    result.ok = object.value(QStringLiteral("ok")).toBool(false);
    result.installing = object.value(QStringLiteral("installing")).toBool(false);
    result.currentVersion =
        object.value(QStringLiteral("current_version")).toString().trimmed();
    result.latestVersion =
        object.value(QStringLiteral("latest_version")).toString().trimmed();
    result.message = object.value(QStringLiteral("message")).toString().trimmed();
    result.error = object.value(QStringLiteral("error")).toString().trimmed();

    *out = result;
    if (errorCode) {
        errorCode->clear();
    }
    return true;
}

bool netbirdUpdateRequired(const NetbirdUpdateStatus &status,
                           const QString &serverMinimum,
                           QString *minimumOut)
{
    const QString minimum = serverMinimum.trimmed();
    if (minimumOut) {
        *minimumOut = minimum;
    }
    if (status.required) {
        return true;
    }
    if (!minimum.isEmpty() && !status.currentVersion.isEmpty() &&
            compareVersions(status.currentVersion, minimum) < 0) {
        return true;
    }
    return false;
}

bool netbirdUpdateAvailable(const NetbirdUpdateStatus &status,
                            const QString &serverMinimum, bool required)
{
    if (required) {
        return true;
    }
    if (status.updateAvailable) {
        return true;
    }
    const QString minimum = serverMinimum.trimmed();
    if (!minimum.isEmpty() && !status.currentVersion.isEmpty() &&
            compareVersions(status.currentVersion, minimum) < 0) {
        return true;
    }
    return false;
}

} // namespace UpdatePolicy
