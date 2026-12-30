#include "autoupdatechecker.h"

#include "account/accountclient.h"
#include "account/updatepolicy.h"

#include <QCryptographicHash>
#include <QCoreApplication>
#include <QDateTime>
#include <QDesktopServices>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QNetworkReply>
#include <QNetworkRequest>
#include <QProcess>
#include <QRandomGenerator>
#include <QStandardPaths>
#include <QSysInfo>
#include <QTimer>
#include <QUrl>
#include <QtDebug>

#ifndef VERSION_STR
#define VERSION_STR "0.0.0"
#endif

// LG_COMMIT / LG_BUILD are injected by the build (see app.pro); fall back to the
// version string / 0 for local or unsupported builds.
#ifndef LG_COMMIT
#define LG_COMMIT VERSION_STR
#endif
#ifndef LG_BUILD
#define LG_BUILD "0"
#endif

// The pkgs manifest is the single source of truth for the update: version,
// monotonic build number, and per-OS asset URL + size + SHA-256. It is signed
// with Ed25519 and RSA-PSS; see account/updatemanifest.h for the exact schema.
// Staging builds must never consume the production update channel.
#ifdef LG_STAGING_BUILD
#define LG_MANIFEST_URL "https://pkgs.legiongames.ru/moonlight/stg/latest/manifest.json"
#define LG_FALLBACK_URL "https://pkgs.legiongames.ru/moonlight/stg/latest/"
#else
#define LG_MANIFEST_URL "https://pkgs.legiongames.ru/moonlight/latest/manifest.json"
#define LG_FALLBACK_URL "https://pkgs.legiongames.ru/moonlight/latest/"
#endif

namespace {

const int kPolicyTimeoutMs = 10000;
const int kManifestTimeoutMs = 20000;
const int kNetbirdStatusTimeoutMs = 10000;
const int kNetbirdInstallTimeoutMs = 60000;
const int kNetbirdPollIntervalMs = 1500;
// On Windows the installer cannot replace netbird.exe while any CLI process
// (including a status poll) has it mapped. Give the headless installer time to
// finish replacing/restarting before probing the daemon again.
const int kNetbirdInstallInitialDelayMs = 35000;
const int kNetbirdMaxPollAttempts = 90;
const int kRetryMinMs = 5000;
const int kRetryMaxMs = 30000;

void attachTimeout(QNetworkReply *reply, int timeoutMs)
{
    if (reply == nullptr) {
        return;
    }
    QTimer *timer = new QTimer(reply);
    timer->setSingleShot(true);
    timer->setInterval(timeoutMs);
    QObject::connect(timer, &QTimer::timeout, reply, [reply]() {
        if (reply->isRunning()) {
            reply->abort();
        }
    });
    timer->start();
}

void attachProcessTimeout(QProcess *process, int timeoutMs)
{
    if (process == nullptr) {
        return;
    }
    QTimer *timer = new QTimer(process);
    timer->setSingleShot(true);
    timer->setInterval(timeoutMs);
    QObject::connect(timer, &QTimer::timeout, process, [process]() {
        if (process->state() != QProcess::NotRunning) {
            process->kill();
        }
    });
    timer->start();
}

bool isNetworkReplyFailure(QNetworkReply *reply)
{
    if (reply == nullptr) {
        return true;
    }
    const QVariant statusAttribute =
        reply->attribute(QNetworkRequest::HttpStatusCodeAttribute);
    return !statusAttribute.isValid() || statusAttribute.toInt() <= 0;
}

} // namespace

AutoUpdateChecker::AutoUpdateChecker(QObject *parent) :
    QObject(parent)
{
    m_Nam = new QNetworkAccessManager(this);

    // Never communicate over HTTP
    m_Nam->setStrictTransportSecurityEnabled(true);

    // Allow HTTP redirects
    m_Nam->setRedirectPolicy(QNetworkRequest::NoLessSafeRedirectPolicy);

    m_CurrentCommit = QString::fromLatin1(LG_COMMIT);
    m_CurrentBuild = QString::fromLatin1(LG_BUILD).toInt();
    m_moonlightCurrentVersion = QString::fromLatin1(VERSION_STR);

#ifdef LG_UPDATES_DISABLED
    m_UpdatesDisabled = true;
#endif
    if (qEnvironmentVariableIsSet("LG_UPDATES_DISABLED")) {
        m_UpdatesDisabled = true;
    }

    m_retryTimer = new QTimer(this);
    m_retryTimer->setSingleShot(true);
    connect(m_retryTimer, &QTimer::timeout, this, [this]() {
        checkForUpdates();
    });

    qDebug() << "Current LegionGames Moonlight version:" << m_moonlightCurrentVersion
             << "commit:" << m_CurrentCommit << "build:" << m_CurrentBuild
             << "updates enabled:" << !m_UpdatesDisabled;
}

bool AutoUpdateChecker::verificationConfigured() const
{
    return UpdateManifestParser::verificationConfigured();
}

QString AutoUpdateChecker::criticalComponent() const
{
    if (m_moonlightUpdateRequired && m_netbirdUpdateRequired) {
        // Prefer the Moonlight installer when it is actually verified and
        // ready; otherwise let the user update NetBird headlessly first.
        if (!m_updateUrl.isEmpty()) {
            return QStringLiteral("moonlight");
        }
        return QStringLiteral("netbird");
    }
    if (m_moonlightUpdateRequired) {
        return QStringLiteral("moonlight");
    }
    if (m_netbirdUpdateRequired) {
        return QStringLiteral("netbird");
    }
    return QString();
}

void AutoUpdateChecker::start()
{
    if (m_started) {
        return;
    }
    m_started = true;
    checkForUpdates();
}

void AutoUpdateChecker::checkForUpdates()
{
    if (m_UpdatesDisabled) {
        qInfo() << "Update checks are disabled (LG_UPDATES_DISABLED)";
        return;
    }
    if (m_policyReply != nullptr || m_manifestReply != nullptr || m_checkInProgress) {
        return;
    }
    if (!m_Nam) {
        Q_ASSERT(m_Nam);
        return;
    }

    stopRetry();
    m_checkInProgress = true;
    m_checkError.clear();
    emit updateStateChanged();

    // NetBird status is independent of the server policy fetch and works even
    // when the app API is unreachable.
    if (!m_netbirdInstallPolling && m_netbirdInstallProcess == nullptr) {
        runNetbirdStatusCheck(false);
    }

    fetchPolicy();
}

void AutoUpdateChecker::fetchPolicy()
{
    QNetworkRequest request{AccountClient::apiUrl(QStringLiteral("/updates"))};
    request.setRawHeader("Accept", "application/json");
    request.setRawHeader("User-Agent", "LegionGames-Moonlight");
    QNetworkReply *reply = m_Nam->get(request);
    m_policyReply = reply;
    attachTimeout(reply, kPolicyTimeoutMs);
    connect(reply, &QNetworkReply::finished, this, [this, reply]() {
        handlePolicyReply(reply);
    });
}

void AutoUpdateChecker::handlePolicyReply(QNetworkReply *reply)
{
    Q_ASSERT(reply->isFinished());
    if (m_policyReply == reply) {
        m_policyReply = nullptr;
    }

    const QVariant statusAttribute =
        reply->attribute(QNetworkRequest::HttpStatusCodeAttribute);
    const int httpStatus = statusAttribute.toInt();
    const bool networkFailure = isNetworkReplyFailure(reply);
    const QByteArray payload = reply->readAll();
    reply->deleteLater();

    if (reply->error() != QNetworkReply::NoError ||
            httpStatus < 200 || httpStatus >= 300) {
        m_offline = networkFailure;
        m_checkError = networkFailure ? QStringLiteral("offline")
                                      : QStringLiteral("update_policy_failed");
        qWarning() << "Update policy fetch failed:" << reply->error()
                   << reply->errorString() << "HTTP" << httpStatus;
        finishCheck();
        scheduleRetry();
        emit onUpdateFailed(m_checkError,
                            networkFailure ? QStringLiteral("Нет соединения. Проверьте интернет.")
                                           : QStringLiteral("Не удалось получить политику обновлений."));
        return;
    }

    ServerUpdatePolicy policy;
    QString errorCode;
    if (!UpdatePolicy::parseServerPolicy(payload, &policy, &errorCode)) {
        m_offline = false;
        m_checkError = errorCode.isEmpty() ? QStringLiteral("update_policy_malformed")
                                           : errorCode;
        qWarning() << "Update policy rejected:" << m_checkError;
        finishCheck();
        scheduleRetry();
        emit onUpdateFailed(m_checkError,
                            QStringLiteral("Сервер вернул некорректную политику обновлений."));
        return;
    }

    m_policy = policy;
    m_policyLoaded = true;
    m_offline = false;
    m_checkError.clear();

    const QString platform = UpdatePolicy::platformKey();
    m_moonlightMinimumVersion =
        m_policy.minimumFor(QStringLiteral("moonlight"), platform);
    m_moonlightRequiredPolicy =
        !m_moonlightMinimumVersion.isEmpty() &&
        UpdatePolicy::compareVersions(m_moonlightCurrentVersion,
                                      m_moonlightMinimumVersion) < 0;
    evaluateMoonlightRequirement();
    evaluateNetbirdState();
    // Publish policy-driven mandatory updates before the (slower) manifest
    // fetch so a critical Moonlight floor blocks immediately.
    emit updateStateChanged();

    QString manifestUrl = m_policy.moonlightManifestUrl.trimmed();
    if (manifestUrl.isEmpty()) {
        manifestUrl = QStringLiteral(LG_MANIFEST_URL);
    }

    if (!UpdateManifestParser::verificationConfigured()) {
        // Staging and pre-key builds cannot safely verify a signed manifest.
        // Do not block: skip the Moonlight pkgs offer, keep server policy and
        // NetBird requirements enforced.
        const QString code = QStringLiteral("update_verification_unavailable");
        const QString message = UpdateManifestParser::errorMessageFor(code);
        qInfo() << "Moonlight package offer disabled:" << code;
        m_moonlightUpdateError = message;
        clearManifestOffer();
        m_moonlightRequiredManifest = false;
        evaluateMoonlightRequirement();
        m_checkError = code;
        stopRetry();
        m_retryDelayMs = kRetryMinMs;
        finishCheck();
        emit onUpdateFailed(code, message);
        return;
    }

    fetchManifest(manifestUrl);
}

void AutoUpdateChecker::fetchManifest(const QString &url)
{
    if (url.trimmed().isEmpty()) {
        finishCheck();
        return;
    }

    QNetworkRequest request{QUrl(url)};
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                         QNetworkRequest::NoLessSafeRedirectPolicy);
    request.setRawHeader("User-Agent", "LegionGames-Moonlight");
    QNetworkReply *reply = m_Nam->get(request);
    m_manifestReply = reply;
    attachTimeout(reply, kManifestTimeoutMs);
    connect(reply, &QNetworkReply::finished, this, [this, reply]() {
        handleManifestReply(reply);
    });
}

bool AutoUpdateChecker::commitsEqual(const QString &a, const QString &b)
{
    const QString left = a.trimmed().toLower();
    const QString right = b.trimmed().toLower();
    if (left.isEmpty() || right.isEmpty()) {
        return false;
    }

    // Tags are short SHAs while the embedded commit may be the full SHA (or
    // vice versa), so accept a prefix match in either direction.
    return left == right || left.startsWith(right) || right.startsWith(left);
}

QString AutoUpdateChecker::platformAssetKey()
{
#if defined(Q_OS_WIN32)
    return QStringLiteral("windows");
#elif defined(Q_OS_DARWIN) || defined(Q_OS_MACOS)
    return QStringLiteral("macos");
#elif defined(Q_PROCESSOR_ARM_64)
    return QStringLiteral("linux_arm64");
#else
    return QStringLiteral("linux");
#endif
}

void AutoUpdateChecker::handleManifestReply(QNetworkReply *reply)
{
    Q_ASSERT(reply->isFinished());
    if (m_manifestReply == reply) {
        m_manifestReply = nullptr;
    }

    const QVariant statusAttribute =
        reply->attribute(QNetworkRequest::HttpStatusCodeAttribute);
    const int httpStatus = statusAttribute.toInt();
    const bool networkFailure = isNetworkReplyFailure(reply);
    const QByteArray payload = reply->readAll();
    reply->deleteLater();

    if (reply->error() != QNetworkReply::NoError ||
            httpStatus < 200 || httpStatus >= 300) {
        qWarning() << "Update manifest fetch failed:"
                   << reply->error() << reply->errorString()
                   << "HTTP" << httpStatus;
        m_offline = networkFailure;
        m_checkError = networkFailure ? QStringLiteral("offline")
                                      : QStringLiteral("update_download_failed");
        finishCheck();
        scheduleRetry();
        emit onUpdateFailed(QStringLiteral("update_download_failed"),
                            UpdateManifestParser::errorMessageFor(
                                QStringLiteral("update_download_failed")));
        return;
    }

    UpdateManifest manifest;
    QString errorCode;
    if (!UpdateManifestParser::verifyAndParse(payload, &manifest, &errorCode)) {
        qWarning() << "Update manifest rejected:" << errorCode;
        m_checkError = errorCode;
        m_moonlightUpdateError = UpdateManifestParser::errorMessageFor(errorCode);
        clearManifestOffer();
        evaluateMoonlightRequirement();
        if (errorCode != QLatin1String("update_verification_unavailable")) {
            m_moonlightRequiredManifest = false;
            evaluateMoonlightRequirement();
        }
        finishCheck();
        if (errorCode == QLatin1String("update_verification_unavailable")) {
            stopRetry();
            m_retryDelayMs = kRetryMinMs;
        }
        else {
            scheduleRetry();
        }
        emit onUpdateFailed(errorCode, m_moonlightUpdateError);
        return;
    }

    if (manifest.disabled) {
        qInfo() << "Update manifest is signed and marked disabled; no update offered";
        m_moonlightLatestVersion.clear();
        m_moonlightRequiredManifest = false;
        m_moonlightUpdateError.clear();
        clearManifestOffer();
        evaluateMoonlightRequirement();
        stopRetry();
        m_retryDelayMs = kRetryMinMs;
        finishCheck();
        return;
    }

    const QString latestVersion = manifest.version;
    const QString latestCommit = manifest.commitFull;
    const int latestBuild = manifest.build;

    m_moonlightLatestVersion = latestVersion;
    m_moonlightUpdateError.clear();
    m_moonlightRequiredManifest =
        manifest.minSupportedBuild > m_CurrentBuild;
    evaluateMoonlightRequirement();

    if (latestBuild < m_CurrentBuild) {
        // Signed, but older than this build. Never downgrade.
        qInfo() << "Ignoring older signed manifest: build" << latestBuild
                << "current" << m_CurrentBuild;
        clearManifestOffer();
        stopRetry();
        m_retryDelayMs = kRetryMinMs;
        finishCheck();
        return;
    }

    if (latestBuild == m_CurrentBuild && commitsEqual(m_CurrentCommit, latestCommit)) {
        qDebug() << "Moonlight is up to date (build" << m_CurrentBuild << ")";
        clearManifestOffer();
        stopRetry();
        m_retryDelayMs = kRetryMinMs;
        finishCheck();
        return;
    }

    if (m_CurrentBuild < manifest.minSupportedBuild) {
        qWarning() << "This build" << m_CurrentBuild
                   << "is below the supported floor" << manifest.minSupportedBuild
                   << "- an update is required";
    }

    const QMap<QString, UpdateAsset> &assets = manifest.assets;
    const QString key = platformAssetKey();
    if (!assets.contains(key)) {
        qInfo() << "Signed manifest has no asset for platform" << key;
        clearManifestOffer();
        stopRetry();
        m_retryDelayMs = kRetryMinMs;
        finishCheck();
        return;
    }

    m_PendingAsset = assets.value(key);
    m_HasPendingAsset = true;

    m_updateAvailable = true;
    m_updateVersion = latestVersion.isEmpty() ? latestCommit : latestVersion;
    m_updateUrl = m_PendingAsset.url;
    emit updateStateChanged();

    qDebug() << "Update available: version" << latestVersion << "build" << latestBuild
             << m_PendingAsset.url;
    emit onUpdateAvailable(m_updateVersion, m_updateUrl);

    stopRetry();
    m_retryDelayMs = kRetryMinMs;
    finishCheck();
}

void AutoUpdateChecker::evaluateMoonlightRequirement()
{
    m_moonlightUpdateRequired =
        m_moonlightRequiredPolicy || m_moonlightRequiredManifest;
}

QString AutoUpdateChecker::randomTempPath()
{
    QString tempDir = QStandardPaths::writableLocation(QStandardPaths::TempLocation);
    if (tempDir.isEmpty()) {
        tempDir = QDir::tempPath();
    }

    const QString suffix =
#if defined(Q_OS_WIN32)
        QStringLiteral(".exe");
#else
        QStringLiteral(".AppImage");
#endif

    const QString name =
        QStringLiteral("lgupdate-%1-%2%3")
            .arg(QDateTime::currentMSecsSinceEpoch())
            .arg(QRandomGenerator::global()->generate64(), 16, 16, QLatin1Char('0'))
            .arg(suffix);

    return QDir(tempDir).filePath(name);
}

void AutoUpdateChecker::rejectUpdate(const QString &code, const QString &message)
{
    const QString resolved = message.isEmpty()
        ? UpdateManifestParser::errorMessageFor(code)
        : message;
    qWarning() << "Update rejected:" << code << resolved;
    m_moonlightInstalling = false;
    m_moonlightUpdateError = resolved;
    clearManifestOffer();
    emit updateStateChanged();
    emit onUpdateFailed(code, resolved);
}

void AutoUpdateChecker::clearManifestOffer()
{
    const bool changed = m_updateAvailable || !m_updateVersion.isEmpty() ||
                         !m_updateUrl.isEmpty() || m_HasPendingAsset;
    m_updateAvailable = false;
    m_updateVersion.clear();
    m_updateUrl.clear();
    m_HasPendingAsset = false;
    m_PendingAsset = UpdateAsset();
    if (changed) {
        emit updateStateChanged();
    }
}

void AutoUpdateChecker::installUpdate(const QString &url)
{
    if (m_UpdatesDisabled) {
        return;
    }
    if (m_streamActive) {
        emit onUpdateFailed(QStringLiteral("update_stream_active"),
                            QStringLiteral("Нельзя обновлять приложение во время активной игры."));
        return;
    }
    if (m_moonlightInstalling) {
        return;
    }

    if (!m_HasPendingAsset || m_PendingAsset.url != url) {
        // Only a URL that came out of a verified manifest can ever be executed.
        rejectUpdate(QStringLiteral("update_unverified"),
                     QStringLiteral("Обновление не проверено и не будет установлено."));
        return;
    }

    // Find the asset entry again so a stale signal cannot cross-wire manifests.
    const UpdateAsset asset = m_PendingAsset;
    m_moonlightUpdateError.clear();
    m_moonlightInstalling = true;
    emit updateStateChanged();

#if !defined(Q_OS_WIN32) && !defined(APP_IMAGE)
    // Nothing executable is downloaded here: the browser handles the file and
    // the platform's own package flow. No verification gap on this path.
    QDesktopServices::openUrl(QUrl(asset.url));
    m_moonlightInstalling = false;
    emit updateStateChanged();
#else
    downloadVerifiedAsset(asset);
#endif
}

void AutoUpdateChecker::downloadVerifiedAsset(const UpdateAsset &asset)
{
    const QString targetPath = randomTempPath();
    if (targetPath.isEmpty()) {
        rejectUpdate(QStringLiteral("update_download_failed"),
                     QStringLiteral("Не удалось выбрать папку для загрузки."));
        return;
    }

    qInfo() << "Downloading verified update to" << targetPath << "from" << asset.url;

    QNetworkRequest request{QUrl(asset.url)};
    request.setAttribute(QNetworkRequest::RedirectPolicyAttribute,
                         QNetworkRequest::NoLessSafeRedirectPolicy);
    request.setRawHeader("User-Agent", "LegionGames-Moonlight");
#if QT_VERSION >= QT_VERSION_CHECK(5, 15, 0)
    request.setTransferTimeout(600000);
#endif

    QFile *file = new QFile(targetPath);
    if (!file->open(QIODevice::WriteOnly | QIODevice::Truncate)) {
        qWarning() << "Failed to open update path for writing:" << targetPath;
        delete file;
        rejectUpdate(QStringLiteral("update_download_failed"),
                     QStringLiteral("Не удалось сохранить файл обновления."));
        return;
    }

    // Owner-only permissions on Unix; on Windows the per-user temp directory
    // already restricts access and the ACL is tightened by the installer flow.
    QFile::setPermissions(targetPath, QFileDevice::ReadOwner | QFileDevice::WriteOwner);

    QNetworkReply *reply = m_Nam->get(request);

    // Stream chunks to disk so the UI never blocks on a large download.
    connect(reply, &QNetworkReply::readyRead, file, [reply, file]() {
        file->write(reply->readAll());
    });

    connect(reply, &QNetworkReply::finished, this,
            [this, reply, file, targetPath, asset]() {
                file->close();
                const qint64 size = file->size();
                file->deleteLater();
                reply->deleteLater();

                if (reply->error() != QNetworkReply::NoError) {
                    qWarning() << "Update download failed:" << reply->errorString();
                    QFile::remove(targetPath);
                    rejectUpdate(QStringLiteral("update_download_failed"),
                                 QStringLiteral("Не удалось скачать обновление."));
                    return;
                }

                if (size != asset.size) {
                    qWarning() << "Update size mismatch: got" << size << "expected"
                               << asset.size;
                    QFile::remove(targetPath);
                    rejectUpdate(QStringLiteral("update_size_mismatch"),
                                 UpdateManifestParser::errorMessageFor(
                                     QStringLiteral("update_size_mismatch")));
                    return;
                }

                QFile downloaded(targetPath);
                if (!downloaded.open(QIODevice::ReadOnly)) {
                    QFile::remove(targetPath);
                    rejectUpdate(QStringLiteral("update_download_failed"),
                                 QStringLiteral("Не удалось проверить файл обновления."));
                    return;
                }

                QCryptographicHash hash(QCryptographicHash::Sha256);
                const bool hashed = hash.addData(&downloaded);
                downloaded.close();

                if (!hashed ||
                    QString::fromLatin1(hash.result().toHex()).compare(asset.sha256,
                                                                       Qt::CaseInsensitive) != 0) {
                    qWarning() << "Update SHA-256 mismatch for" << targetPath;
                    QFile::remove(targetPath);
                    rejectUpdate(QStringLiteral("update_hash_mismatch"),
                                 UpdateManifestParser::errorMessageFor(
                                     QStringLiteral("update_hash_mismatch")));
                    return;
                }

#if defined(Q_OS_WIN32)
                // Run the WiX Burn bundle interactively (NOT /quiet) so the user
                // sees the standard installer UI. The bundle's LaunchTarget adds
                // a default-checked "Launch Moonlight" action. /norestart
                // suppresses any reboot prompt. Quit now so the installer can
                // replace the running binary.
                qInfo() << "Launching verified installer:" << targetPath;
                QProcess::startDetached(targetPath,
                                        QStringList() << QStringLiteral("/norestart"));
                QCoreApplication::quit();
#else
                // AppImage: the manifest and the artifact are both verified, so
                // replacing the running bundle is safe.
                QFile::setPermissions(targetPath,
                                      QFileDevice::ReadOwner | QFileDevice::WriteOwner |
                                          QFileDevice::ExeOwner | QFileDevice::ReadGroup |
                                          QFileDevice::ExeGroup | QFileDevice::ReadOther |
                                          QFileDevice::ExeOther);

                const QString appImagePath = qEnvironmentVariable("APPIMAGE");
                if (appImagePath.isEmpty() || !QFile::exists(appImagePath)) {
                    qWarning() << "APPIMAGE env var not set; keeping the download at"
                               << targetPath;
                    QDesktopServices::openUrl(QUrl(QStringLiteral(LG_FALLBACK_URL)));
                    m_moonlightInstalling = false;
                    emit updateStateChanged();
                    return;
                }

                if (!QFile::rename(targetPath, appImagePath)) {
                    // rename() is atomic on the same filesystem; if the temp dir
                    // is elsewhere, fall back to remove+rename and accept the
                    // small window.
                    QFile::remove(appImagePath);
                    if (!QFile::rename(targetPath, appImagePath)) {
                        qWarning() << "Failed to replace AppImage:" << appImagePath;
                        QDesktopServices::openUrl(QUrl(QStringLiteral(LG_FALLBACK_URL)));
                        m_moonlightInstalling = false;
                        emit updateStateChanged();
                        return;
                    }
                }

                qInfo() << "Relaunching updated AppImage:" << appImagePath;
                QProcess::startDetached(appImagePath, QStringList());
                QCoreApplication::quit();
#endif
            });
}

// ---------------------------------------------------------------------------
// NetBird client update CLI
// ---------------------------------------------------------------------------

QString AutoUpdateChecker::findNetbirdExecutable()
{
    QString exe = QStandardPaths::findExecutable(QStringLiteral("netbird"));
    if (!exe.isEmpty()) {
        return exe;
    }
#ifdef Q_OS_WIN32
    const QString candidate =
        qEnvironmentVariable("ProgramFiles") + QStringLiteral("/NetBird/netbird.exe");
    if (QFileInfo::exists(candidate)) {
        return candidate;
    }
#elif defined(Q_OS_MACOS)
    const QString candidate =
        QStringLiteral("/Applications/NetBird.app/Contents/MacOS/netbird");
    if (QFileInfo::exists(candidate)) {
        return candidate;
    }
#else
    for (const QString &candidate : {QStringLiteral("/usr/bin/netbird"),
                                     QStringLiteral("/usr/local/bin/netbird")}) {
        if (QFileInfo::exists(candidate)) {
            return candidate;
        }
    }
#endif
    return QString();
}

QString AutoUpdateChecker::processOutputText(const QByteArray &output)
{
    QString text = QString::fromUtf8(output).simplified();
    if (text.size() > 240) {
        text = text.left(240);
    }
    return text;
}

void AutoUpdateChecker::runNetbirdStatusCheck(bool installPoll)
{
    if (m_netbirdStatusProcess != nullptr) {
        if (installPoll && m_netbirdInstallPolling && m_netbirdPollTimer != nullptr) {
            m_netbirdPollTimer->start(kNetbirdPollIntervalMs);
        }
        return;
    }

    const QString exe = findNetbirdExecutable();
    if (exe.isEmpty()) {
        if (installPoll) {
            failNetbirdInstall(QStringLiteral("NetBird не найден на этом компьютере."));
            return;
        }
        applyNetbirdStatus(NetbirdUpdateStatus(), false);
        return;
    }

    QProcess *process = new QProcess(this);
    m_netbirdStatusProcess = process;

    connect(process, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished), this,
            [this, process, installPoll](int exitCode, QProcess::ExitStatus status) {
                handleNetbirdStatusFinished(process, exitCode, status, installPoll);
            });
    connect(process, &QProcess::errorOccurred, this,
            [this, process, installPoll](QProcess::ProcessError error) {
                if (m_netbirdStatusProcess != process) {
                    return;
                }
                if (error == QProcess::FailedToStart) {
                    m_netbirdStatusProcess = nullptr;
                    process->deleteLater();
                    if (installPoll) {
                        failNetbirdInstall(QStringLiteral("Не удалось запустить NetBird CLI."));
                    }
                    else {
                        // Missing/unknown command is not an error gate.
                        applyNetbirdStatus(NetbirdUpdateStatus(), false);
                    }
                }
            });

    attachProcessTimeout(process, kNetbirdStatusTimeoutMs);
    process->start(exe, QStringList() << QStringLiteral("client-update")
                                      << QStringLiteral("status")
                                      << QStringLiteral("--json"));
}

void AutoUpdateChecker::handleNetbirdStatusFinished(QProcess *process, int exitCode,
                                                     QProcess::ExitStatus status,
                                                     bool installPoll)
{
    if (m_netbirdStatusProcess != process) {
        return;
    }
    m_netbirdStatusProcess = nullptr;

    const QByteArray out = process->readAllStandardOutput();
    const QByteArray err = process->readAllStandardError();
    process->deleteLater();

    NetbirdUpdateStatus parsedStatus;
    QString parseError;
    bool parsed = UpdatePolicy::parseNetbirdStatus(out, &parsedStatus, &parseError);
    if (!parsed && !err.isEmpty()) {
        parsed = UpdatePolicy::parseNetbirdStatus(err, &parsedStatus, &parseError);
    }
    if (!parsed && !out.isEmpty() && !err.isEmpty()) {
        parsed = UpdatePolicy::parseNetbirdStatus(out + '\n' + err,
                                                  &parsedStatus, &parseError);
    }
    Q_UNUSED(exitCode);
    Q_UNUSED(status);

    if (installPoll && m_netbirdInstallPolling) {
        if (parsed && parsedStatus.installing) {
            applyNetbirdStatus(parsedStatus, true);
            m_netbirdInstalling = true;
            if (m_netbirdPollAttempts < kNetbirdMaxPollAttempts) {
                m_netbirdPollTimer->start(kNetbirdPollIntervalMs);
            }
            else {
                failNetbirdInstall(QStringLiteral("Превышено время ожидания обновления NetBird."));
            }
            emit updateStateChanged();
            return;
        }
        if (!parsed) {
            // A daemon restart during install can make one status probe fail;
            // keep polling until the bounded retry budget is exhausted.
            if (m_netbirdPollAttempts < kNetbirdMaxPollAttempts) {
                m_netbirdPollTimer->start(kNetbirdPollIntervalMs);
                return;
            }
            failNetbirdInstall(QStringLiteral("Не удалось проверить статус NetBird после обновления."));
            return;
        }

        applyNetbirdStatus(parsedStatus, true);
        m_netbirdInstallPolling = false;
        m_netbirdInstalling = false;
        emit updateStateChanged();

        if (!parsedStatus.error.isEmpty() &&
                parsedStatus.currentVersion == m_netbirdInstallStartVersion) {
            failNetbirdInstall(parsedStatus.error);
            return;
        }

        const QString newVersion = m_netbirdCurrentVersion;
        const bool changed = !newVersion.isEmpty() &&
                             newVersion != m_netbirdInstallStartVersion;
        if (changed) {
            m_netbirdError.clear();
            m_netbirdMessage = QStringLiteral("NetBird обновлён: %1").arg(newVersion);
            emit netbirdUpdateInstalled(newVersion);
            emit updateStateChanged();
        }
        else if (m_netbirdUpdateRequired || m_netbirdUpdateAvailable) {
            failNetbirdInstall(!parsedStatus.error.isEmpty()
                                   ? parsedStatus.error
                                   : QStringLiteral("Обновление NetBird не установлено."));
            return;
        }
        else {
            m_netbirdError.clear();
            emit updateStateChanged();
        }

        // Re-check policy and NetBird status after the update completes.
        QTimer::singleShot(0, this, [this]() {
            checkForUpdates();
        });
        return;
    }

    if (parsed) {
        applyNetbirdStatus(parsedStatus, true);
        if (parsedStatus.installing && !m_netbirdInstallPolling &&
                m_netbirdInstallProcess == nullptr) {
            m_netbirdInstalling = true;
            m_netbirdInstallStartVersion = m_netbirdCurrentVersion;
            m_netbirdInstallPolling = true;
            m_netbirdPollAttempts = 0;
            startNetbirdInstallPoll();
        }
        emit updateStateChanged();
    }
    else {
        // Missing executable, unknown command or non-JSON output: tolerate it
        // and never turn it into a blocking error.
        qInfo() << "NetBird client-update status unavailable:"
                << processOutputText(out + '\n' + err);
        applyNetbirdStatus(NetbirdUpdateStatus(), false);
    }
}

void AutoUpdateChecker::applyNetbirdStatus(const NetbirdUpdateStatus &status, bool parsed)
{
    if (parsed) {
        m_netbirdSupported = status.supported;
        if (!status.currentVersion.isEmpty()) {
            m_netbirdCurrentVersion = status.currentVersion;
            AccountClient::setNetbirdVersion(m_netbirdCurrentVersion);
        }
        m_netbirdCliRequired = status.required;
        m_netbirdCliUpdateAvailable = status.updateAvailable;
        m_netbirdCliLatestVersion = status.latestVersion;
        if (!status.error.isEmpty() && !m_netbirdInstalling) {
            // A daemon status error is informational, never a startup gate.
            m_netbirdMessage = status.error;
        }
    }
    else {
        m_netbirdSupported = false;
        m_netbirdCliRequired = false;
        m_netbirdCliUpdateAvailable = false;
        m_netbirdCliLatestVersion.clear();
    }
    evaluateNetbirdState();
    emit updateStateChanged();
}

void AutoUpdateChecker::evaluateNetbirdState()
{
    const QString platform = UpdatePolicy::platformKey();
    m_netbirdMinimumVersion =
        m_policy.minimumFor(QStringLiteral("netbird"), platform);

    // Rebuild the decision from the stored CLI flags and the policy minimum.
    const bool policyRequired =
        !m_netbirdMinimumVersion.isEmpty() &&
        !m_netbirdCurrentVersion.isEmpty() &&
        UpdatePolicy::compareVersions(m_netbirdCurrentVersion,
                                      m_netbirdMinimumVersion) < 0;
    m_netbirdUpdateRequired = m_netbirdCliRequired || policyRequired;
    m_netbirdUpdateAvailable = m_netbirdUpdateRequired ||
        m_netbirdCliUpdateAvailable ||
        (!m_netbirdMinimumVersion.isEmpty() &&
         !m_netbirdCurrentVersion.isEmpty() &&
         UpdatePolicy::compareVersions(m_netbirdCurrentVersion,
                                       m_netbirdMinimumVersion) < 0);

    if (!m_netbirdCliLatestVersion.isEmpty()) {
        m_netbirdLatestVersion = m_netbirdCliLatestVersion;
    }
    else if (!m_netbirdMinimumVersion.isEmpty()) {
        m_netbirdLatestVersion = m_netbirdMinimumVersion;
    }
    else {
        m_netbirdLatestVersion.clear();
    }
}

void AutoUpdateChecker::installNetbirdUpdate()
{
    if (m_UpdatesDisabled) {
        return;
    }
    if (m_streamActive) {
        emit onUpdateFailed(QStringLiteral("update_stream_active"),
                            QStringLiteral("Нельзя обновлять NetBird во время активной игры."));
        return;
    }
    if (m_netbirdInstalling || m_netbirdInstallProcess != nullptr) {
        return;
    }

    const QString exe = findNetbirdExecutable();
    if (exe.isEmpty()) {
        failNetbirdInstall(QStringLiteral("NetBird не найден на этом компьютере."));
        return;
    }

    m_netbirdError.clear();
    m_netbirdMessage = QStringLiteral("Установка NetBird…");
    m_netbirdInstalling = true;
    m_netbirdInstallStartVersion = m_netbirdCurrentVersion;
    m_netbirdPollAttempts = 0;
    m_netbirdInstallPolling = false;
    emit updateStateChanged();

    QProcess *process = new QProcess(this);
    m_netbirdInstallProcess = process;

    connect(process, QOverload<int, QProcess::ExitStatus>::of(&QProcess::finished), this,
            [this, process](int exitCode, QProcess::ExitStatus status) {
                handleNetbirdInstallFinished(process, exitCode, status);
            });
    connect(process, &QProcess::errorOccurred, this,
            [this, process](QProcess::ProcessError error) {
                if (m_netbirdInstallProcess != process) {
                    return;
                }
                if (error == QProcess::FailedToStart) {
                    m_netbirdInstallProcess = nullptr;
                    process->deleteLater();
                    failNetbirdInstall(QStringLiteral("Не удалось запустить NetBird CLI."));
                }
            });

    attachProcessTimeout(process, kNetbirdInstallTimeoutMs);
    process->start(exe, QStringList() << QStringLiteral("client-update")
                                      << QStringLiteral("install")
                                      << QStringLiteral("--json"));
}

void AutoUpdateChecker::handleNetbirdInstallFinished(QProcess *process, int exitCode,
                                                      QProcess::ExitStatus status)
{
    if (m_netbirdInstallProcess != process) {
        return;
    }
    m_netbirdInstallProcess = nullptr;

    const QByteArray out = process->readAllStandardOutput();
    const QByteArray err = process->readAllStandardError();
    process->deleteLater();

    NetbirdInstallResult result;
    QString parseError;
    bool parsed = UpdatePolicy::parseNetbirdInstall(out, &result, &parseError);
    if (!parsed && !err.isEmpty()) {
        parsed = UpdatePolicy::parseNetbirdInstall(err, &result, &parseError);
    }
    if (!parsed) {
        parsed = UpdatePolicy::parseNetbirdInstall(out + '\n' + err,
                                                   &result, &parseError);
    }
    Q_UNUSED(exitCode);
    Q_UNUSED(status);

    if (!result.latestVersion.isEmpty()) {
        m_netbirdCliLatestVersion = result.latestVersion;
    }
    if (!result.message.isEmpty()) {
        m_netbirdMessage = result.message;
    }

    if (!parsed) {
        const QString text = processOutputText(out + '\n' + err);
        failNetbirdInstall(text.isEmpty()
                               ? QStringLiteral("NetBird не поддерживает обновление через CLI.")
                               : text);
        return;
    }
    if (!result.ok && !result.installing) {
        failNetbirdInstall(!result.error.isEmpty()
                               ? result.error
                               : (!result.message.isEmpty()
                                      ? result.message
                                      : QStringLiteral("Не удалось обновить NetBird.")));
        return;
    }

    m_netbirdError.clear();
    m_netbirdInstalling = true;
    if (m_netbirdMessage.isEmpty()) {
        m_netbirdMessage = QStringLiteral("Установка NetBird…");
    }
    m_netbirdInstallPolling = true;
    m_netbirdPollAttempts = 0;
    evaluateNetbirdState();
    emit updateStateChanged();
    startNetbirdInstallPoll();
}

void AutoUpdateChecker::startNetbirdInstallPoll()
{
    if (m_netbirdPollTimer == nullptr) {
        m_netbirdPollTimer = new QTimer(this);
        m_netbirdPollTimer->setSingleShot(true);
        connect(m_netbirdPollTimer, &QTimer::timeout, this, [this]() {
            if (!m_netbirdInstallPolling) {
                return;
            }
            ++m_netbirdPollAttempts;
            if (m_netbirdPollAttempts > kNetbirdMaxPollAttempts) {
                failNetbirdInstall(QStringLiteral("Превышено время ожидания обновления NetBird."));
                return;
            }
            runNetbirdStatusCheck(true);
        });
    }
    m_netbirdPollTimer->start(m_netbirdPollAttempts == 0
                                  ? kNetbirdInstallInitialDelayMs
                                  : kNetbirdPollIntervalMs);
}

void AutoUpdateChecker::failNetbirdInstall(const QString &message)
{
    if (m_netbirdPollTimer != nullptr) {
        m_netbirdPollTimer->stop();
    }
    m_netbirdInstallPolling = false;
    m_netbirdInstalling = false;
    m_netbirdError = message.isEmpty()
        ? QStringLiteral("Не удалось обновить NetBird.")
        : message;
    emit updateStateChanged();
    emit netbirdInstallFailed(m_netbirdError);
}

void AutoUpdateChecker::finishCheck()
{
    m_checkInProgress = false;
    emit updateStateChanged();
}

void AutoUpdateChecker::scheduleRetry()
{
    if (m_UpdatesDisabled || !m_retryTimer) {
        return;
    }
    if (m_retryTimer->isActive()) {
        return;
    }
    m_retryTimer->start(m_retryDelayMs);
    m_retryDelayMs = qMin(m_retryDelayMs * 2, kRetryMaxMs);
}

void AutoUpdateChecker::stopRetry()
{
    if (m_retryTimer != nullptr) {
        m_retryTimer->stop();
    }
}

void AutoUpdateChecker::setStreamActive(bool active)
{
    if (m_streamActive == active) {
        return;
    }
    m_streamActive = active;
    emit streamActiveChanged();
    emit updateStateChanged();
}
