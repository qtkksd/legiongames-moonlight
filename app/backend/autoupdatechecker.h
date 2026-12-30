#pragma once

#include <QObject>
#include <QNetworkAccessManager>
#include <QProcess>
#include <QString>

#include "account/updatemanifest.h"
#include "account/updatepolicy.h"

class QNetworkReply;
class QTimer;

// Client-side update coordinator.
//
// - Fetches the public server update policy (`GET /app/v1/updates`) and the
//   signed Moonlight manifest from the policy's pkgs URL.
// - Queries the installed NetBird daemon CLI (`client-update status --json`)
//   and triggers headless updates only from an explicit user action.
// - Never installs anything silently or in the background.
// - Never runs an install while `streamActive` is true.
// - Retries failed policy checks automatically so a critical update blocker
//   appears when connectivity returns after an offline start.
class AutoUpdateChecker : public QObject
{
    Q_OBJECT
    Q_PROPERTY(bool updateAvailable READ updateAvailable NOTIFY updateStateChanged)
    Q_PROPERTY(QString updateVersion READ updateVersion NOTIFY updateStateChanged)
    Q_PROPERTY(QString updateUrl READ updateUrl NOTIFY updateStateChanged)

    Q_PROPERTY(QString moonlightCurrentVersion READ moonlightCurrentVersion NOTIFY updateStateChanged)
    Q_PROPERTY(int moonlightCurrentBuild READ moonlightCurrentBuild NOTIFY updateStateChanged)
    Q_PROPERTY(QString moonlightLatestVersion READ moonlightLatestVersion NOTIFY updateStateChanged)
    Q_PROPERTY(QString moonlightMinimumVersion READ moonlightMinimumVersion NOTIFY updateStateChanged)
    Q_PROPERTY(bool moonlightUpdateRequired READ moonlightUpdateRequired NOTIFY updateStateChanged)
    Q_PROPERTY(bool moonlightInstalling READ moonlightInstalling NOTIFY updateStateChanged)
    Q_PROPERTY(QString moonlightUpdateError READ moonlightUpdateError NOTIFY updateStateChanged)

    Q_PROPERTY(bool netbirdSupported READ netbirdSupported NOTIFY updateStateChanged)
    Q_PROPERTY(bool netbirdUpdateAvailable READ netbirdUpdateAvailable NOTIFY updateStateChanged)
    Q_PROPERTY(bool netbirdUpdateRequired READ netbirdUpdateRequired NOTIFY updateStateChanged)
    Q_PROPERTY(QString netbirdCurrentVersion READ netbirdCurrentVersion NOTIFY updateStateChanged)
    Q_PROPERTY(QString netbirdLatestVersion READ netbirdLatestVersion NOTIFY updateStateChanged)
    Q_PROPERTY(QString netbirdMinimumVersion READ netbirdMinimumVersion NOTIFY updateStateChanged)
    Q_PROPERTY(bool netbirdInstalling READ netbirdInstalling NOTIFY updateStateChanged)
    Q_PROPERTY(QString netbirdMessage READ netbirdMessage NOTIFY updateStateChanged)
    Q_PROPERTY(QString netbirdError READ netbirdError NOTIFY updateStateChanged)

    Q_PROPERTY(bool criticalUpdateRequired READ criticalUpdateRequired NOTIFY updateStateChanged)
    Q_PROPERTY(QString criticalComponent READ criticalComponent NOTIFY updateStateChanged)
    Q_PROPERTY(bool checkInProgress READ checkInProgress NOTIFY updateStateChanged)
    Q_PROPERTY(bool policyLoaded READ policyLoaded NOTIFY updateStateChanged)
    Q_PROPERTY(bool offline READ offline NOTIFY updateStateChanged)
    Q_PROPERTY(QString checkError READ checkError NOTIFY updateStateChanged)

    Q_PROPERTY(bool streamActive READ streamActive WRITE setStreamActive NOTIFY streamActiveChanged)

public:
    explicit AutoUpdateChecker(QObject *parent = nullptr);

    Q_INVOKABLE void start();
    Q_INVOKABLE void checkForUpdates();

    bool updateAvailable() const { return m_updateAvailable; }
    QString updateVersion() const { return m_updateVersion; }
    QString updateUrl() const { return m_updateUrl; }

    QString moonlightCurrentVersion() const { return m_moonlightCurrentVersion; }
    int moonlightCurrentBuild() const { return m_CurrentBuild; }
    QString moonlightLatestVersion() const { return m_moonlightLatestVersion; }
    QString moonlightMinimumVersion() const { return m_moonlightMinimumVersion; }
    bool moonlightUpdateRequired() const { return m_moonlightUpdateRequired; }
    bool moonlightInstalling() const { return m_moonlightInstalling; }
    QString moonlightUpdateError() const { return m_moonlightUpdateError; }

    bool netbirdSupported() const { return m_netbirdSupported; }
    bool netbirdUpdateAvailable() const { return m_netbirdUpdateAvailable; }
    bool netbirdUpdateRequired() const { return m_netbirdUpdateRequired; }
    QString netbirdCurrentVersion() const { return m_netbirdCurrentVersion; }
    QString netbirdLatestVersion() const { return m_netbirdLatestVersion; }
    QString netbirdMinimumVersion() const { return m_netbirdMinimumVersion; }
    bool netbirdInstalling() const { return m_netbirdInstalling; }
    QString netbirdMessage() const { return m_netbirdMessage; }
    QString netbirdError() const { return m_netbirdError; }

    bool criticalUpdateRequired() const { return m_moonlightUpdateRequired || m_netbirdUpdateRequired; }
    QString criticalComponent() const;
    bool checkInProgress() const { return m_checkInProgress; }
    bool policyLoaded() const { return m_policyLoaded; }
    bool offline() const { return m_offline; }
    QString checkError() const { return m_checkError; }

    bool streamActive() const { return m_streamActive; }

    // Downloads, verifies and launches the installer on Windows, or replaces
    // the running AppImage on Linux. Other platforms open the verified asset
    // URL. Only a URL that came out of a verified manifest is accepted.
    Q_INVOKABLE void installUpdate(const QString &url);
    // Runs `netbird client-update install --json` headlessly. Only invoked by
    // an explicit user button click; ignored while streaming or installing.
    Q_INVOKABLE void installNetbirdUpdate();

    // False when updates were explicitly disabled at build/run time
    // (LG_UPDATES_DISABLED). A disabled updater never executes anything.
    Q_INVOKABLE bool updatesEnabled() const { return !m_UpdatesDisabled; }

    // False while either pinned signature key is still the placeholder. In
    // that state the updater fails closed: no manifest is trusted, no
    // installer runs. Server policy and NetBird checks still work.
    Q_INVOKABLE bool verificationConfigured() const;

    Q_INVOKABLE void setStreamActive(bool active);

signals:
    void onUpdateAvailable(QString newVersion, QString url);
    void onUpdateFailed(QString code, QString message);
    void updateStateChanged();
    void streamActiveChanged();
    void netbirdInstallFailed(QString message);
    void netbirdUpdateInstalled(QString version);

private:
    void fetchPolicy();
    void handlePolicyReply(QNetworkReply *reply);
    void fetchManifest(const QString &url);
    void handleManifestReply(QNetworkReply *reply);
    void evaluateMoonlightRequirement();
    void evaluateNetbirdState();
    void finishCheck();

    void runNetbirdStatusCheck(bool installPoll);
    void handleNetbirdStatusFinished(QProcess *process, int exitCode,
                                     QProcess::ExitStatus status, bool installPoll);
    void applyNetbirdStatus(const NetbirdUpdateStatus &status, bool parsed);
    void startNetbirdInstallPoll();
    void handleNetbirdInstallFinished(QProcess *process, int exitCode,
                                      QProcess::ExitStatus status);
    void failNetbirdInstall(const QString &message);

    void scheduleRetry();
    void stopRetry();
    void downloadVerifiedAsset(const UpdateAsset &asset);
    void rejectUpdate(const QString &code, const QString &message);
    void clearManifestOffer();

    static bool commitsEqual(const QString &a, const QString &b);
    static QString platformAssetKey();
    static QString randomTempPath();
    static QString findNetbirdExecutable();
    static QString processOutputText(const QByteArray &output);

    QString m_CurrentCommit;
    int m_CurrentBuild;
    QNetworkAccessManager *m_Nam;

    QNetworkReply *m_policyReply = nullptr;
    QNetworkReply *m_manifestReply = nullptr;
    QTimer *m_retryTimer = nullptr;
    int m_retryDelayMs = 5000;
    bool m_started = false;
    bool m_checkInProgress = false;
    bool m_policyLoaded = false;
    bool m_offline = false;
    QString m_checkError;
    ServerUpdatePolicy m_policy;

    UpdateAsset m_PendingAsset;
    bool m_HasPendingAsset = false;
    bool m_UpdatesDisabled = false;
    bool m_updateAvailable = false;
    QString m_updateVersion;
    QString m_updateUrl;

    bool m_moonlightRequiredPolicy = false;
    bool m_moonlightRequiredManifest = false;
    bool m_moonlightUpdateRequired = false;
    QString m_moonlightCurrentVersion;
    QString m_moonlightLatestVersion;
    QString m_moonlightMinimumVersion;
    QString m_moonlightUpdateError;
    bool m_moonlightInstalling = false;
    bool m_moonlightManifestFloor = false;

    QProcess *m_netbirdStatusProcess = nullptr;
    QProcess *m_netbirdInstallProcess = nullptr;
    QTimer *m_netbirdPollTimer = nullptr;
    bool m_netbirdInstallPolling = false;
    int m_netbirdPollAttempts = 0;
    bool m_netbirdSupported = false;
    bool m_netbirdCliRequired = false;
    bool m_netbirdCliUpdateAvailable = false;
    QString m_netbirdCliLatestVersion;
    bool m_netbirdUpdateAvailable = false;
    bool m_netbirdUpdateRequired = false;
    QString m_netbirdCurrentVersion;
    QString m_netbirdLatestVersion;
    QString m_netbirdMinimumVersion;
    bool m_netbirdInstalling = false;
    QString m_netbirdMessage;
    QString m_netbirdError;
    QString m_netbirdInstallStartVersion;

    bool m_streamActive = false;
};
