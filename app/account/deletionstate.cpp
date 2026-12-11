#include "deletionstate.h"

#include <QDateTime>
#include <QJsonValue>

namespace {

QString firstString(const QJsonObject &object, const char *key)
{
    return object.value(QLatin1String(key)).toString().trimmed();
}

void pick(const QJsonObject &source, QString *requestedAt, QString *purgeAfter)
{
    if (source.isEmpty()) {
        return;
    }
    if (requestedAt->isEmpty()) {
        *requestedAt = firstString(source, "deletion_requested_at");
    }
    if (purgeAfter->isEmpty()) {
        *purgeAfter = firstString(source, "purge_after");
    }
}

} // namespace

DeletionWindow DeletionState::fromJson(const QJsonObject &json)
{
    DeletionWindow window;
    if (json.isEmpty()) {
        return window;
    }

    // The error envelope puts details next to `error`; some responses (restore
    // begin, /me) carry the same fields at the top level, and /me also has an
    // account object. Accept every documented placement once.
    pick(json.value(QStringLiteral("details")).toObject(),
         &window.requestedAt, &window.purgeAfter);
    pick(json, &window.requestedAt, &window.purgeAfter);
    pick(json.value(QStringLiteral("account")).toObject(),
         &window.requestedAt, &window.purgeAfter);
    pick(json.value(QStringLiteral("deletion")).toObject(),
         &window.requestedAt, &window.purgeAfter);

    if (!window.requestedAt.isEmpty()) {
        window.purgeAfter =
            normalizedPurgeAfter(window.requestedAt, window.purgeAfter);
    }
    else if (!window.purgeAfter.isEmpty()) {
        // No start timestamp: keep the server purge instant, the countdown can
        // still use it.
        window.purgeAfter =
            normalizedPurgeAfter(QString(), window.purgeAfter);
    }
    return window;
}

QString DeletionState::normalizedPurgeAfter(const QString &requestedAt,
                                            const QString &purgeAfter,
                                            int graceHours)
{
    const QDateTime explicitPurge =
        QDateTime::fromString(purgeAfter, Qt::ISODate);
    if (explicitPurge.isValid()) {
        return purgeAfter;
    }

    const QDateTime requested =
        QDateTime::fromString(requestedAt, Qt::ISODate);
    if (!requested.isValid()) {
        return purgeAfter;
    }
    return requested.addSecs(static_cast<qint64>(graceHours) * 60 * 60)
        .toString(Qt::ISODate);
}
