#pragma once

#include <QJsonObject>
#include <QString>

// Server deletion grace window. The app keeps it in memory only; a cold start
// re-reads it from the server (login/complete or /me error details, or the
// restore/begin response). It is deliberately not persisted in the vault.
struct DeletionWindow
{
    QString requestedAt;
    QString purgeAfter;

    bool isEmpty() const { return requestedAt.isEmpty() && purgeAfter.isEmpty(); }
};

namespace DeletionState
{
constexpr int kGraceHours = 24;

// Reads deletion_requested_at/purge_after from the shared error envelope
// (`details`), the top level, or an `account` object. When purge_after is
// absent but deletion_requested_at is valid, it derives requested_at + grace.
DeletionWindow fromJson(const QJsonObject &json);

// Returns purgeAfter when it parses; otherwise derives requestedAt + grace.
// Invalid input is returned unchanged so the UI can decide what to show.
QString normalizedPurgeAfter(const QString &requestedAt, const QString &purgeAfter,
                             int graceHours = kGraceHours);
} // namespace DeletionState
