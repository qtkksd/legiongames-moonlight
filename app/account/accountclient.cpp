#include "accountclient.h"

#include "cryptoutil.h"
#include "devicekey.h"
#include "vault.h"

#include <QCryptographicHash>
#include <QJsonDocument>
#include <QJsonValue>
#include <QMutex>
#include <QMutexLocker>
#include <QSslCertificate>
#include <QSslConfiguration>
#include <QSslError>
#include <QNetworkAccessManager>
#include <QNetworkCookieJar>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QUrl>
#include <QTimer>
#include <QtDebug>

#ifndef VERSION_STR
#define VERSION_STR "0.0.0"
#endif
#ifndef LG_BUILD
#define LG_BUILD "0"
#endif

namespace {

const char kRefreshTokenVaultKey[] = "tokens.refresh";

QMutex g_netbirdVersionMutex;
QString g_netbirdVersion;

// The app never carries a web cookie. The storefront is a different surface and
// the payment page uses its own scoped capability, so a cookie jar here would
// only be a leak waiting to happen.
class NoCookieJar : public QNetworkCookieJar
{
public:
    explicit NoCookieJar(QObject *parent) :
        QNetworkCookieJar(parent)
    {
    }

    bool insertCookie(const QNetworkCookie &) override { return false; }
    bool updateCookie(const QNetworkCookie &) override { return false; }
    bool deleteCookie(const QNetworkCookie &) override { return true; }
    bool setCookiesFromUrl(const QList<QNetworkCookie> &, const QUrl &) override { return false; }
};

QString defaultMessageForCode(const QString &code)
{
    if (code == QLatin1String("network_error")) {
        return QStringLiteral("Нет соединения. Проверьте интернет.");
    }
    if (code == QLatin1String("timeout")) {
        return QStringLiteral("Сервер не ответил. Попробуйте ещё раз.");
    }
    if (code == QLatin1String("rate_limited")) {
        return QStringLiteral("Слишком много попыток. Подождите минуту.");
    }
    if (code == QLatin1String("client_update_required")) {
        return QStringLiteral("Версия приложения устарела. Установите обновление.");
    }
    if (code == QLatin1String("netbird_update_required")) {
        return QStringLiteral("Версия NetBird устарела. Обновите NetBird.");
    }
    if (code == QLatin1String("device_revoked")) {
        return QStringLiteral("Это устройство отключено. Восстановите доступ по коду.");
    }
    if (code == QLatin1String("session_expired") ||
        code == QLatin1String("session_revoked")) {
        return QStringLiteral("Сессия истекла. Войдите снова.");
    }
    if (code == QLatin1String("consent_required")) {
        return QStringLiteral("Нужно подтвердить документы.");
    }
    if (code == QLatin1String("consent_version_mismatch")) {
        return QStringLiteral("Документы обновились. Подтвердите новую версию.");
    }
    if (code == QLatin1String("account_deletion_pending")) {
        return QStringLiteral("Аккаунт ожидает удаления. Восстановите его или дождитесь срока.");
    }
    if (code == QLatin1String("not_authenticated")) {
        return QStringLiteral("Нужно войти в аккаунт.");
    }
    if (code == QLatin1String("no_device_key")) {
        return QStringLiteral("Ключ устройства не найден.");
    }
    if (code == QLatin1String("vault_unavailable")) {
        return QStringLiteral("Не удалось открыть хранилище ключей. Аккаунт недоступен.");
    }
    if (code == QLatin1String("invalid_response")) {
        return QStringLiteral("Сервер вернул неожиданный ответ. Проверьте адрес API.");
    }
    if (code == QLatin1String("unexpected_redirect")) {
        return QStringLiteral("Сервер перенаправил запрос. Проверьте адрес API.");
    }
    return QStringLiteral("Ошибка запроса. Попробуйте ещё раз.");
}

} // namespace

AccountClient::AccountClient(Vault *vault, QObject *parent) :
    QObject(parent),
    m_vault(vault)
{
    m_nam = new QNetworkAccessManager(this);
    configureNetworkManager(m_nam);

    connect(m_nam, &QNetworkAccessManager::finished, this,
            [this](QNetworkReply *reply) {
                const auto it = m_pending.find(reply);
                if (it == m_pending.end()) {
                    reply->deleteLater();
                    return;
                }
                const Pending pending = it.value();
                m_pending.erase(it);
                handleReply(reply, pending);
            });
}

AccountClient::~AccountClient() = default;

void AccountClient::configureNetworkManager(QNetworkAccessManager *manager)
{
    if (manager == nullptr) {
        return;
    }

    manager->setStrictTransportSecurityEnabled(true);
    // The app API never redirects. Following a legacy 302 would turn a JSON
    // error into a 200 HTML page and hide the real failure. The same rule
    // applies to the SSE stream and the lease PIN relay.
    manager->setRedirectPolicy(QNetworkRequest::ManualRedirectPolicy);
    // setCookieJar() takes ownership; no parent to avoid a double delete.
    // The app never carries a web cookie on any transport.
    manager->setCookieJar(new NoCookieJar(nullptr));

#if QT_VERSION >= QT_VERSION_CHECK(5, 4, 0)
    QObject::connect(manager, &QNetworkAccessManager::sslErrors, manager,
            [](QNetworkReply *reply, const QList<QSslError> &errors) {
                const QSslCertificate certificate =
                    reply->sslConfiguration().peerCertificate();
                const QByteArray digest =
                    certificate.digest(QCryptographicHash::Sha256);
                if (AccountClient::isPinnedCertificate(digest)) {
                    reply->ignoreSslErrors(errors);
                }
                else {
                    qWarning() << "TLS: rejected an unpinned server certificate";
                }
            });
#else
    Q_UNUSED(manager);
#endif
}

QString AccountClient::apiBaseUrl()
{
    // Allow a staging/local Django during testing without rebuilding the app.
    // The production default stays unchanged.
    const QByteArray override = qgetenv("LG_API_BASE_URL").trimmed();
    if (!override.isEmpty()) {
        QString base = QString::fromUtf8(override);
        while (base.endsWith(QLatin1Char('/'))) {
            base.chop(1);
        }
        if (!base.endsWith(QStringLiteral("/app/v1"))) {
            base += QStringLiteral("/app/v1");
        }
        return base;
    }
#ifdef LG_STAGING_BUILD
    return QStringLiteral("https://django-stg.legiongames.cell/app/v1");
#else
    return QStringLiteral("https://legiongames.ru/app/v1");
#endif
}

QUrl AccountClient::apiUrl(const QString &path)
{
    QString suffix = path.trimmed();
    if (!suffix.startsWith(QLatin1Char('/'))) {
        suffix.prepend(QLatin1Char('/'));
    }
    return QUrl(apiBaseUrl() + suffix);
}

QUrl AccountClient::apiOriginUrl(const QString &path)
{
    const QUrl base(apiBaseUrl());
    QUrl url;
    url.setScheme(base.scheme());
    url.setHost(base.host());
    if (base.port() != -1) {
        url.setPort(base.port());
    }
    QString suffix = path.trimmed();
    if (!suffix.startsWith(QLatin1Char('/'))) {
        suffix.prepend(QLatin1Char('/'));
    }
    url.setPath(suffix);
    return url;
}

bool AccountClient::isTerminalAuthError(const QString &code)
{
    return code == QLatin1String("session_expired") ||
           code == QLatin1String("session_revoked") ||
           code == QLatin1String("not_authenticated");
}

bool AccountClient::isPinnedCertificate(const QByteArray &digest)
{
#ifdef LG_STAGING_BUILD
    const QByteArray pins[] = {
        QByteArray::fromHex("c9a383ecbca6e717e617f2f7053716b575cff567459b2d7d11f4ea622e654805"),
    };
#else
    const QByteArray pins[] = {
        QByteArray::fromHex("5fb3ae1b4788c3da5ee752e78f83ddd9ff99da54b2d412b854c64c1274b2e150"),
    };
#endif
    for (const QByteArray &pin : pins) {
        if (!pin.isEmpty() && digest == pin) {
            return true;
        }
    }
    return false;
}

bool AccountClient::isRetryableRequest(const QByteArray &method, bool networkError,
                                       int httpStatus)
{
    // Reads may be retried automatically. Mutations must use the same
    // client request id and are never marked retryable here.
    return method == QByteArrayLiteral("GET") &&
            (networkError || httpStatus == 429 || httpStatus >= 500);
}

QString AccountClient::clientVersion()
{
    QString version = QString::fromLatin1(VERSION_STR);
    version += QLatin1Char('+');
    version += QString::fromLatin1(LG_BUILD);
    return version;
}

void AccountClient::setNetbirdVersion(const QString &version)
{
    QMutexLocker locker(&g_netbirdVersionMutex);
    g_netbirdVersion = version.trimmed();
}

QString AccountClient::netbirdVersion()
{
    QMutexLocker locker(&g_netbirdVersionMutex);
    return g_netbirdVersion;
}

QByteArray AccountClient::proofPayload(const QByteArray &body, const QString &method,
                                       const QString &path, qint64 iat, qint64 exp,
                                       const QByteArray &jtiBase64Url)
{
    QJsonObject payload;
    payload.insert(QStringLiteral("bh"),
                   QString::fromLatin1(CryptoUtil::base64UrlEncode(CryptoUtil::sha256(body))));
    payload.insert(QStringLiteral("exp"), static_cast<double>(exp));
    payload.insert(QStringLiteral("htm"), method.toUpper());
    payload.insert(QStringLiteral("htu"), path);
    payload.insert(QStringLiteral("iat"), static_cast<double>(iat));
    payload.insert(QStringLiteral("jti"), QString::fromLatin1(jtiBase64Url));
    payload.insert(QStringLiteral("v"), 1);
    return CryptoUtil::canonicalJson(payload);
}

QByteArray AccountClient::buildProof(DeviceKey *key, const QByteArray &body,
                                     const QString &method, const QString &path,
                                     QString *errorCode)
{
    if (key == nullptr) {
        if (errorCode) {
            *errorCode = QStringLiteral("no_device_key");
        }
        return QByteArray();
    }

    const qint64 iat = QDateTime::currentSecsSinceEpoch();
    const qint64 exp = iat + 60;
    const QByteArray jti = CryptoUtil::base64UrlEncode(CryptoUtil::randomBytes(12));

    const QByteArray payload = proofPayload(body, method, path, iat, exp, jti);
    const QByteArray payloadBase64 = CryptoUtil::base64UrlEncode(payload);

    // Contract v1.4 §5.4: the signature covers the ASCII bytes of payload_b64.
    const QByteArray signature = key->signRaw(payloadBase64);
    if (signature.size() != 64) {
        if (errorCode) {
            *errorCode = QStringLiteral("proof_sign_failed");
        }
        return QByteArray();
    }

    if (errorCode) {
        errorCode->clear();
    }
    return payloadBase64 + '.' + CryptoUtil::base64UrlEncode(signature);
}

void AccountClient::setDeviceKey(DeviceKey *key)
{
    m_deviceKey = key;
}

void AccountClient::setTokens(const QByteArray &accessToken, const QByteArray &refreshToken,
                              int expiresInSeconds, int refreshExpiresInSeconds)
{
    m_accessToken = accessToken;
    m_accessExpiresAt = QDateTime::currentDateTimeUtc().addSecs(qMax(0, expiresInSeconds));

    if (!refreshToken.isEmpty()) {
        m_refreshToken = refreshToken;
        m_refreshExpiresAt =
            QDateTime::currentDateTimeUtc().addSecs(qMax(0, refreshExpiresInSeconds));
        storeRefreshToken(m_refreshToken, m_refreshExpiresAt);
    }

    emit tokensChanged();
}

void AccountClient::clearTokens()
{
    // Any in-flight refresh now belongs to a previous session and must not be
    // able to restore tokens after a sign-out.
    ++m_tokenEpoch;
    m_accessToken.clear();
    m_refreshToken.clear();
    m_accessExpiresAt = QDateTime();
    m_refreshExpiresAt = QDateTime();

    if (m_vault != nullptr && m_vault->isAvailable()) {
        m_vault->remove(QString::fromLatin1(kRefreshTokenVaultKey));
    }

    emit tokensChanged();
}

bool AccountClient::accessTokenExpired() const
{
    if (m_accessToken.isEmpty()) {
        return true;
    }
    if (!m_accessExpiresAt.isValid()) {
        return true;
    }
    return m_accessExpiresAt <= QDateTime::currentDateTimeUtc().addSecs(30);
}

bool AccountClient::storeRefreshToken(const QByteArray &token, const QDateTime &expiresAt)
{
    if (m_vault == nullptr) {
        emit refreshTokenPersistFailed(QStringLiteral("vault_unavailable"));
        return false;
    }
    if (!m_vault->isAvailable()) {
        emit refreshTokenPersistFailed(QStringLiteral("vault_unavailable"));
        return false;
    }

    QJsonObject record;
    record.insert(QStringLiteral("v"), 1);
    record.insert(QStringLiteral("token"), QString::fromUtf8(token));
    record.insert(QStringLiteral("expires_at"),
                  expiresAt.toUTC().toString(Qt::ISODate));

    if (!m_vault->save(QString::fromLatin1(kRefreshTokenVaultKey),
                       QJsonDocument(record).toJson(QJsonDocument::Compact))) {
        emit refreshTokenPersistFailed(m_vault->lastErrorCode());
        return false;
    }
    return true;
}

QByteArray AccountClient::loadStoredRefreshToken(QDateTime *expiresAt)
{
    if (expiresAt) {
        *expiresAt = QDateTime();
    }
    if (m_vault == nullptr || !m_vault->isAvailable()) {
        return QByteArray();
    }

    bool ok = false;
    const QByteArray blob = m_vault->load(QString::fromLatin1(kRefreshTokenVaultKey), &ok);

    auto readRecord = [](const QByteArray &data, QByteArray *token, QDateTime *expiry) {
        *token = QByteArray();
        *expiry = QDateTime();
        const QJsonObject record = QJsonDocument::fromJson(data).object();
        *token = record.value(QStringLiteral("token")).toString().toUtf8();
        QDateTime value = QDateTime::fromString(
            record.value(QStringLiteral("expires_at")).toString(), Qt::ISODate);
        if (value.isValid()) {
            value = value.toUTC();
        }
        *expiry = value;
    };

    QByteArray token;
    QDateTime expiry;
    if (ok) {
        readRecord(blob, &token, &expiry);
    }

    if (token.isEmpty()) {
        // The encrypted primary blob may decrypt but contain invalid JSON.
        // Recover the rotating token from the encrypted backup.
        bool backupOk = false;
        const QByteArray backup = m_vault->load(
            QString::fromLatin1(kRefreshTokenVaultKey) + QStringLiteral(".bak"),
            &backupOk);
        if (backupOk) {
            readRecord(backup, &token, &expiry);
            if (!token.isEmpty()) {
                m_vault->save(QString::fromLatin1(kRefreshTokenVaultKey), backup);
                qWarning() << "Account: recovered refresh token from backup";
            }
        }
    }

    if (token.isEmpty()) {
        return QByteArray();
    }

    if (expiry.isValid() && expiry <= QDateTime::currentDateTimeUtc()) {
        m_vault->remove(QString::fromLatin1(kRefreshTokenVaultKey));
        return QByteArray();
    }

    if (expiresAt) {
        *expiresAt = expiry;
    }
    return token;
}

bool AccountClient::restoreRefreshToken()
{
    QDateTime expiry;
    const QByteArray token = loadStoredRefreshToken(&expiry);
    if (token.isEmpty()) {
        return false;
    }

    m_refreshToken = token;
    m_refreshExpiresAt = expiry;
    emit tokensChanged();
    return true;
}

void AccountClient::get(const QString &path, bool authenticated, const QString &requestId,
                        Callback callback)
{
    Pending pending;
    pending.method = QStringLiteral("GET");
    pending.path = path;
    pending.authenticated = authenticated;
    pending.tokenKind = authenticated ? TokenKind::Access : TokenKind::None;
    pending.requestId = requestId;
    pending.callback = std::move(callback);
    send(std::move(pending));
}

void AccountClient::post(const QString &path, const QJsonObject &body, bool authenticated,
                         const QString &requestId, Callback callback)
{
    Pending pending;
    pending.method = QStringLiteral("POST");
    pending.path = path;
    pending.body = QJsonDocument(body).toJson(QJsonDocument::Compact);
    pending.authenticated = authenticated;
    pending.tokenKind = authenticated ? TokenKind::Access : TokenKind::None;
    pending.requestId = requestId;
    pending.callback = std::move(callback);
    send(std::move(pending));
}

void AccountClient::patch(const QString &path, const QJsonObject &body, bool authenticated,
                          const QString &requestId, Callback callback)
{
    Pending pending;
    pending.method = QStringLiteral("PATCH");
    pending.path = path;
    pending.body = QJsonDocument(body).toJson(QJsonDocument::Compact);
    pending.authenticated = authenticated;
    pending.tokenKind = authenticated ? TokenKind::Access : TokenKind::None;
    pending.requestId = requestId;
    pending.callback = std::move(callback);
    send(std::move(pending));
}

void AccountClient::del(const QString &path, bool authenticated, const QString &requestId,
                        Callback callback)
{
    Pending pending;
    pending.method = QStringLiteral("DELETE");
    pending.path = path;
    pending.authenticated = authenticated;
    pending.tokenKind = authenticated ? TokenKind::Access : TokenKind::None;
    pending.requestId = requestId;
    pending.callback = std::move(callback);
    send(std::move(pending));
}

void AccountClient::send(Pending pending)
{
    if (pending.requestId.isEmpty()) {
        pending.requestId = CryptoUtil::randomUuid();
    }
    dispatch(pending);
}

void AccountClient::dispatch(const Pending &pending)
{
    if (pending.authenticated && pending.tokenKind == TokenKind::Refresh &&
        m_refreshToken.isEmpty()) {
        deliverFailure(pending, QStringLiteral("not_authenticated"),
                       defaultMessageForCode(QStringLiteral("not_authenticated")));
        return;
    }

    if (pending.authenticated && pending.tokenKind == TokenKind::Access) {
        if (m_accessToken.isEmpty() || accessTokenExpired()) {
            if (m_refreshToken.isEmpty() || pending.refreshed) {
                deliverFailure(pending, QStringLiteral("session_expired"),
                               defaultMessageForCode(QStringLiteral("session_expired")));
                return;
            }

            Pending retry = pending;
            retry.refreshed = true;
            refreshThen([this, retry](bool ok) {
                if (!ok) {
                    deliverFailure(retry, QStringLiteral("session_expired"),
                                   defaultMessageForCode(QStringLiteral("session_expired")));
                    return;
                }
                dispatch(retry);
            });
            return;
        }
    }

    startRequest(pending);
}

void AccountClient::startRequest(const Pending &pending)
{
    if (pending.authenticated && m_deviceKey == nullptr) {
        deliverFailure(pending, QStringLiteral("no_device_key"),
                       defaultMessageForCode(QStringLiteral("no_device_key")));
        return;
    }

    const QUrl url(apiBaseUrl() + pending.path);
    if (!url.isValid() || url.scheme() != QLatin1String("https")) {
        deliverFailure(pending, QStringLiteral("invalid_url"),
                       defaultMessageForCode(QStringLiteral("invalid_url")));
        return;
    }

    QNetworkRequest request(url);
    request.setHeader(QNetworkRequest::ContentTypeHeader, QStringLiteral("application/json"));
    request.setRawHeader("Accept", "application/json");
    request.setRawHeader("User-Agent",
                         QByteArray("LegionGames-Moonlight/") +
                             clientVersion().toUtf8());
    request.setRawHeader("X-Client-Version", clientVersion().toUtf8());
    request.setRawHeader("X-Request-Id", pending.requestId.toUtf8());
    const QString netbirdVersion = AccountClient::netbirdVersion();
    if (!netbirdVersion.isEmpty()) {
        request.setRawHeader("X-Netbird-Version", netbirdVersion.toUtf8());
    }
#if QT_VERSION >= QT_VERSION_CHECK(5, 15, 0)
    // SteamLink ships Qt 5.14, where QNetworkRequest has no transfer timeout.
    request.setTransferTimeout(20000);
#endif

    if (pending.authenticated) {
        const QByteArray token = (pending.tokenKind == TokenKind::Refresh)
                                     ? m_refreshToken
                                     : m_accessToken;
        QString proofError;
        const QByteArray proof =
            buildProof(m_deviceKey, pending.body, pending.method, url.path(), &proofError);
        if (proof.isEmpty()) {
            deliverFailure(pending, proofError,
                           defaultMessageForCode(proofError));
            return;
        }

        request.setRawHeader("Authorization", "Bearer " + token);
        request.setRawHeader("X-Device-Proof", proof);
    }

    QNetworkReply *reply = m_nam->sendCustomRequest(
        request, pending.method.toUtf8(),
        pending.body.isEmpty() ? QByteArray() : pending.body);

    // Qt 5.14 (SteamLink) has no QNetworkRequest transfer timeout. Keep the
    // same bounded behavior on every target so one stalled request cannot block
    // refresh waiters and the whole account UI indefinitely.
    QTimer *timeout = new QTimer(reply);
    timeout->setSingleShot(true);
    timeout->setInterval(20000);
    connect(timeout, &QTimer::timeout, reply, [reply]() {
        if (reply->isRunning()) {
            reply->abort();
        }
    });
    timeout->start();

    m_pending.insert(reply, pending);
}

ApiResult AccountClient::parseResponse(const QByteArray &payload, int httpStatus,
                                       bool transportFailure,
                                       const QString &transportErrorCode)
{
    ApiResult result;
    result.httpStatus = httpStatus;
    result.networkError = transportFailure;

    QJsonParseError parseError;
    const QJsonDocument document = QJsonDocument::fromJson(payload, &parseError);
    const bool isObject = document.isObject();
    if (isObject) {
        result.json = document.object();
    }

    result.requestId = result.json.value(QStringLiteral("request_id")).toString();
    result.ok = !transportFailure && httpStatus >= 200 && httpStatus < 300;

    if (result.ok && !isObject) {
        // A 2xx that is not a JSON object is not an app API response. Treat it
        // as a protocol error instead of letting empty fields reach the UI.
        result.ok = false;
        result.errorCode = QStringLiteral("invalid_response");
        result.message = QStringLiteral("Сервер вернул неожиданный ответ. Проверьте адрес API.");
    }

    if (!result.ok) {
        const QJsonValue errorValue = result.json.value(QStringLiteral("error"));
        if (errorValue.isObject()) {
            const QJsonObject error = errorValue.toObject();
            result.errorCode = error.value(QStringLiteral("code")).toString();
            result.errorDetails = error.value(QStringLiteral("details")).toObject();
        }
        else if (errorValue.isString()) {
            result.errorCode = errorValue.toString();
        }

        // The shared envelope carries `details` at the top level next to
        // `error`; a nested copy is accepted for older handlers. Top-level keys
        // win because that is the authoritative envelope.
        const QJsonValue detailsValue = result.json.value(QStringLiteral("details"));
        if (detailsValue.isObject()) {
            const QJsonObject details = detailsValue.toObject();
            for (auto it = details.constBegin(); it != details.constEnd(); ++it) {
                result.errorDetails.insert(it.key(), it.value());
            }
        }

        const QString serverMessage =
            result.json.value(QStringLiteral("message")).toString();
        if (!serverMessage.isEmpty()) {
            result.message = serverMessage;
        }

        if (result.errorCode.isEmpty()) {
            if (transportFailure) {
                result.errorCode = transportErrorCode.isEmpty()
                                       ? QStringLiteral("network_error")
                                       : transportErrorCode;
            }
            else {
                switch (httpStatus) {
                case 400:
                    result.errorCode = QStringLiteral("validation_error");
                    break;
                case 401:
                    result.errorCode = QStringLiteral("session_expired");
                    break;
                case 403:
                    result.errorCode = QStringLiteral("forbidden");
                    break;
                case 404:
                    result.errorCode = QStringLiteral("not_found");
                    break;
                case 409:
                    result.errorCode = QStringLiteral("conflict");
                    break;
                case 301:
                case 302:
                case 303:
                case 307:
                case 308:
                    result.errorCode = QStringLiteral("unexpected_redirect");
                    break;
                case 410:
                    result.errorCode = QStringLiteral("handoff_expired");
                    break;
                case 426:
                    result.errorCode = QStringLiteral("client_update_required");
                    break;
                case 429:
                    result.errorCode = QStringLiteral("rate_limited");
                    break;
                default:
                    result.errorCode = QStringLiteral("server_error");
                    break;
                }
            }
        }
        if (result.message.isEmpty()) {
            result.message = defaultMessageForCode(result.errorCode);
        }
    }

    if (result.retryAfterSeconds <= 0) {
        result.retryAfterSeconds = result.json.value(QStringLiteral("retry_after")).toInt();
    }
    return result;
}

void AccountClient::handleReply(QNetworkReply *reply, const Pending &pending)
{
    const QVariant statusAttribute =
        reply->attribute(QNetworkRequest::HttpStatusCodeAttribute);
    const int httpStatus = statusAttribute.toInt();
    const QByteArray retryAfterHeader = reply->rawHeader("Retry-After").trimmed();

    const QByteArray payload = reply->readAll();
    const bool transportFailure =
        reply->error() != QNetworkReply::NoError && !statusAttribute.isValid();
    QString transportErrorCode;
    if (transportFailure) {
        transportErrorCode =
            reply->error() == QNetworkReply::OperationCanceledError
                ? QStringLiteral("timeout")
                : QStringLiteral("network_error");
    }

    ApiResult result = parseResponse(payload, httpStatus, transportFailure,
                                     transportErrorCode);
    result.requestId = QString::fromUtf8(reply->rawHeader("X-Request-Id"));
    if (result.requestId.isEmpty()) {
        result.requestId = result.json.value(QStringLiteral("request_id")).toString();
    }

    if (!retryAfterHeader.isEmpty()) {
        bool ok = false;
        const int seconds = retryAfterHeader.toInt(&ok);
        if (ok && seconds > 0) {
            result.retryAfterSeconds = seconds;
        }
    }

    // Reads are safe to retry on transport/5xx/429 failures. Mutations are
    // deliberately never marked retryable here; their caller must reuse the
    // same client request id.
    result.retryable = isRetryableRequest(pending.method.toUtf8(),
                                          result.networkError, result.httpStatus);

    reply->deleteLater();

    if (pending.isRefresh) {
        if (pending.tokenEpoch != m_tokenEpoch ||
                pending.refreshGeneration != m_refreshGeneration) {
            // The tokens were cleared (sign-out) or a newer refresh replaced
            // this one. A slow reply must not restore a dead session.
            if (pending.refreshGeneration == m_refreshGeneration) {
                m_refreshing = false;
                QList<std::function<void(bool)>> waiters;
                waiters.swap(m_refreshWaiters);
                for (const auto &waiter : waiters) {
                    if (waiter) {
                        waiter(false);
                    }
                }
            }
            return;
        }

        if (result.ok) {
            const QByteArray access =
                result.json.value(QStringLiteral("access_token")).toString().toUtf8();
            const QByteArray refresh =
                result.json.value(QStringLiteral("refresh_token")).toString().toUtf8();
            const int expiresIn =
                static_cast<int>(result.json.value(QStringLiteral("expires_in"))
                                     .toDouble(900));
            const int refreshExpiresIn =
                static_cast<int>(result.json.value(QStringLiteral("refresh_expires_in"))
                                     .toDouble(14 * 24 * 60 * 60));

            if (access.isEmpty()) {
                finishRefresh(false, QStringLiteral("session_expired"));
                return;
            }

            setTokens(access, refresh.isEmpty() ? m_refreshToken : refresh, expiresIn,
                      refreshExpiresIn);
            finishRefresh(true, QString());
        }
        else {
            finishRefresh(false, result.errorCode);
        }
        return;
    }

    // One retry after a 401, with the same request id and body. The refresh is
    // single-flight, so parallel requests do not rotate the token twice.
    if (result.httpStatus == 401 && pending.authenticated && !pending.retried &&
        !pending.refreshed && !m_refreshToken.isEmpty()) {
        Pending retry = pending;
        retry.retried = true;
        retry.refreshed = true;
        refreshThen([this, retry](bool ok) {
            if (!ok) {
                deliverFailure(retry, QStringLiteral("session_expired"),
                               defaultMessageForCode(QStringLiteral("session_expired")), 401);
                return;
            }
            dispatch(retry);
        });
        return;
    }

    if (result.httpStatus == 401 && pending.authenticated &&
        (pending.retried || pending.refreshed)) {
        clearTokens();
        emit authenticationLost(result.errorCode);
    }

    if (pending.callback) {
        pending.callback(result);
    }
}

void AccountClient::refreshThen(std::function<void(bool)> done)
{
    if (done) {
        m_refreshWaiters.append(std::move(done));
    }

    if (m_refreshing) {
        return;
    }
    if (m_refreshToken.isEmpty()) {
        finishRefresh(false, QStringLiteral("not_authenticated"));
        return;
    }

    m_refreshing = true;
    doRefresh();
}

void AccountClient::doRefresh()
{
    Pending pending;
    pending.method = QStringLiteral("POST");
    pending.path = QStringLiteral("/auth/refresh");
    pending.authenticated = true;
    pending.tokenKind = TokenKind::Refresh;
    pending.isRefresh = true;
    pending.tokenEpoch = m_tokenEpoch;
    pending.refreshGeneration = ++m_refreshGeneration;
    pending.requestId = CryptoUtil::randomUuid();
    // The refresh response is consumed here, not by a caller.
    pending.callback = nullptr;
    startRequest(pending);
}

void AccountClient::finishRefresh(bool ok, const QString &errorCode)
{
    m_refreshing = false;

    QList<std::function<void(bool)>> waiters;
    waiters.swap(m_refreshWaiters);

    if (!ok) {
        const bool hadSession = !m_refreshToken.isEmpty();
        clearTokens();
        if (hadSession) {
            emit authenticationLost(errorCode.isEmpty() ? QStringLiteral("session_revoked")
                                                        : errorCode);
        }
    }

    for (const auto &waiter : waiters) {
        if (waiter) {
            waiter(ok);
        }
    }
}

void AccountClient::deliverFailure(const Pending &pending, const QString &code,
                                   const QString &message, int httpStatus)
{
    ApiResult result;
    result.ok = false;
    result.httpStatus = httpStatus;
    result.errorCode = code;
    result.message = message;
    result.requestId = pending.requestId;
    if (pending.callback) {
        pending.callback(result);
    }
}
