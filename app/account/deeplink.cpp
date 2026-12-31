#include "deeplink.h"

#include <QDir>
#include <QLocalServer>
#include <QLocalSocket>
#include <QRegularExpression>
#include <QSharedMemory>
#include <QUrl>
#include <QtDebug>

#ifdef Q_OS_LINUX
#include <QCoreApplication>
#include <QFile>
#include <QProcess>
#include <QStandardPaths>
#endif

namespace {

const char kScheme[] = "legiongames";
const char kPaymentHost[] = "payment";
const char kReferralHost[] = "ref";
#ifdef LG_STAGING_BUILD
const char kServerName[] = "ru.legiongames.moonlight.staging.deeplink";
const char kSharedMemoryKey[] = "ru.legiongames.moonlight.staging.deeplink.v1";
#else
const char kServerName[] = "ru.legiongames.moonlight.deeplink";
const char kSharedMemoryKey[] = "ru.legiongames.moonlight.deeplink.v1";
#endif
const int kPaymentHostLength = 7;

bool isPaymentUuid(const QString &value)
{
    static const QRegularExpression uuid(
        QStringLiteral("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-"
                       "[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"));
    return uuid.match(value).hasMatch();
}

bool isReferralCode(const QString &value)
{
    static const QRegularExpression code(QStringLiteral("^[A-Za-z0-9_-]{3,32}$"));
    return code.match(value).hasMatch();
}

QString hostPathValue(const QUrl &parsed, const QString &host)
{
    QString candidate;
    if (parsed.host().compare(host, Qt::CaseInsensitive) == 0) {
        candidate = parsed.path();
        while (candidate.startsWith(QLatin1Char('/'))) {
            candidate.remove(0, 1);
        }
        return candidate;
    }

    // Also accept the opaque form legiongames:<host>/<value>.
    QString path = parsed.path();
    while (path.startsWith(QLatin1Char('/'))) {
        path.remove(0, 1);
    }
    QString prefix = host;
    prefix += QLatin1Char('/');
    if (path.startsWith(prefix, Qt::CaseInsensitive)) {
        return path.mid(prefix.size());
    }
    return QString();
}

} // namespace

DeepLink::DeepLink(QObject *parent) :
    QObject(parent)
{
}

DeepLink::~DeepLink()
{
    if (m_server != nullptr) {
        m_server->close();
    }
}

QString DeepLink::paymentIdFromUrl(const QString &url)
{
    if (url.isEmpty()) {
        return QString();
    }

    const QUrl parsed(url.trimmed(), QUrl::StrictMode);
    if (!parsed.isValid() ||
        parsed.scheme().compare(QLatin1String(kScheme), Qt::CaseInsensitive) != 0) {
        return QString();
    }

    QString candidate;
    if (parsed.host().compare(QLatin1String(kPaymentHost), Qt::CaseInsensitive) == 0) {
        candidate = parsed.path();
        while (candidate.startsWith(QLatin1Char('/'))) {
            candidate.remove(0, 1);
        }
    }
    else {
        // Also accept the opaque form legiongames:payment/<uuid>.
        QString path = parsed.path();
        while (path.startsWith(QLatin1Char('/'))) {
            path.remove(0, 1);
        }
        QString paymentPrefix = QString::fromLatin1(kPaymentHost);
        paymentPrefix += QLatin1Char('/');
        if (path.startsWith(paymentPrefix)) {
            candidate = path.mid(kPaymentHostLength + 1);
        }
    }

    return isPaymentUuid(candidate) ? candidate.toLower() : QString();
}

QString DeepLink::referralCodeFromUrl(const QString &url)
{
    if (url.isEmpty()) {
        return QString();
    }

    const QUrl parsed(url.trimmed(), QUrl::StrictMode);
    if (!parsed.isValid() ||
        parsed.scheme().compare(QLatin1String(kScheme), Qt::CaseInsensitive) != 0) {
        return QString();
    }

    const QString candidate = hostPathValue(parsed, QString::fromLatin1(kReferralHost));
    return isReferralCode(candidate) ? candidate.toUpper() : QString();
}

QString DeepLink::canonicalReferralUrl(const QString &code)
{
    if (!isReferralCode(code)) {
        return QString();
    }

    QString url = QStringLiteral("legiongames://");
    url += QLatin1String(kReferralHost);
    url += QLatin1Char('/');
    url += code.toUpper();
    return url;
}

QString DeepLink::canonicalPaymentUrl(const QString &paymentId)
{
    if (!isPaymentUuid(paymentId)) {
        return QString();
    }

    QString url = QStringLiteral("legiongames://");
    url += QLatin1String(kPaymentHost);
    url += QLatin1Char('/');
    url += paymentId.toLower();
    return url;
}

bool DeepLink::isDeepLinkLaunch(const QStringList &arguments)
{
    for (int i = 0; i < arguments.size(); ++i) {
        const QString &argument = arguments.at(i);
        if (argument.startsWith(QLatin1String("legiongames:"), Qt::CaseInsensitive)) {
            return true;
        }
        if (argument == QLatin1String("--url") || argument.startsWith(QLatin1String("--url="))) {
            return true;
        }
    }
    return false;
}

QString DeepLink::paymentIdFromArguments(const QStringList &arguments)
{
    for (int i = 0; i < arguments.size(); ++i) {
        const QString &argument = arguments.at(i);

        if (argument == QLatin1String("--url") && i + 1 < arguments.size()) {
            const QString id = paymentIdFromUrl(arguments.at(i + 1));
            if (!id.isEmpty()) {
                return id;
            }
            continue;
        }

        if (argument.startsWith(QLatin1String("--url="))) {
            const QString id = paymentIdFromUrl(argument.mid(6));
            if (!id.isEmpty()) {
                return id;
            }
            continue;
        }

        if (argument.startsWith(QLatin1String("legiongames:"), Qt::CaseInsensitive)) {
            const QString id = paymentIdFromUrl(argument);
            if (!id.isEmpty()) {
                return id;
            }
        }
    }

    return QString();
}

QString DeepLink::referralCodeFromArguments(const QStringList &arguments)
{
    for (int i = 0; i < arguments.size(); ++i) {
        const QString &argument = arguments.at(i);

        if (argument == QLatin1String("--url") && i + 1 < arguments.size()) {
            const QString code = referralCodeFromUrl(arguments.at(i + 1));
            if (!code.isEmpty()) {
                return code;
            }
            continue;
        }

        if (argument.startsWith(QLatin1String("--url="))) {
            const QString code = referralCodeFromUrl(argument.mid(6));
            if (!code.isEmpty()) {
                return code;
            }
            continue;
        }

        if (argument.startsWith(QLatin1String("legiongames:"), Qt::CaseInsensitive)) {
            const QString code = referralCodeFromUrl(argument);
            if (!code.isEmpty()) {
                return code;
            }
        }
    }

    return QString();
}

void DeepLink::ensureLinuxUrlHandler()
{
#ifdef Q_OS_LINUX
    QString target = qEnvironmentVariable("APPIMAGE").trimmed();
    if (target.isEmpty()) {
        target = QCoreApplication::applicationFilePath();
    }
    if (target.isEmpty()) {
        return;
    }

    const QString appsDir = QStandardPaths::writableLocation(
        QStandardPaths::GenericDataLocation) + QStringLiteral("/applications");
    if (!QDir().mkpath(appsDir)) {
        qWarning() << "DeepLink: cannot create applications directory" << appsDir;
        return;
    }

    const QString desktopId = QStringLiteral("legiongames-moonlight.desktop");
    const QString desktopPath = appsDir + QLatin1Char('/') + desktopId;
    QString escaped = target;
    escaped.replace(QLatin1Char('\\'), QStringLiteral("\\\\"));
    escaped.replace(QLatin1Char('"'), QStringLiteral("\\\""));
    const QString content = QStringLiteral(
        "[Desktop Entry]\n"
        "Type=Application\n"
        "Name=Moonlight\n"
        "Comment=LegionGames Moonlight\n"
        "Exec=\"%1\" %%U\n"
        "Icon=applications-games\n"
        "Terminal=false\n"
        "Categories=Game;\n"
        "MimeType=x-scheme-handler/legiongames;\n").arg(escaped);

    bool changed = true;
    QFile file(desktopPath);
    if (file.exists() && file.open(QIODevice::ReadOnly)) {
        changed = QString::fromUtf8(file.readAll()) != content;
        file.close();
    }
    if (changed) {
        if (!file.open(QIODevice::WriteOnly | QIODevice::Truncate)) {
            qWarning() << "DeepLink: cannot write desktop entry" << desktopPath;
            return;
        }
        file.write(content.toUtf8());
        file.close();
    }

    const QString updater = QStandardPaths::findExecutable(
        QStringLiteral("update-desktop-database"));
    if (!updater.isEmpty() && changed) {
        QProcess process;
        process.start(updater, QStringList{appsDir});
        process.waitForFinished(2000);
    }

    const QString xdgMime = QStandardPaths::findExecutable(
        QStringLiteral("xdg-mime"));
    if (xdgMime.isEmpty()) {
        qWarning() << "DeepLink: xdg-mime not found; legiongames:// handler may not be default";
        return;
    }

    QProcess query;
    query.start(xdgMime, QStringList{QStringLiteral("query"), QStringLiteral("default"),
                                     QStringLiteral("x-scheme-handler/legiongames")});
    query.waitForFinished(1500);
    const QString current = QString::fromUtf8(
        query.readAllStandardOutput()).trimmed();
    if (current != desktopId) {
        QProcess setDefault;
        setDefault.start(xdgMime, QStringList{QStringLiteral("default"), desktopId,
                                              QStringLiteral("x-scheme-handler/legiongames")});
        setDefault.waitForFinished(2500);
        if (setDefault.exitStatus() != QProcess::NormalExit ||
            setDefault.exitCode() != 0) {
            qWarning() << "DeepLink: xdg-mime default failed:"
                       << QString::fromUtf8(setDefault.readAllStandardError()).trimmed();
        }
    }
#endif
}

QString DeepLink::serverName()
{
    return QString::fromLatin1(kServerName);
}

QString DeepLink::sharedMemoryKey()
{
    return QString::fromLatin1(kSharedMemoryKey);
}

QString DeepLink::takePendingPaymentId()
{
    const QString pending = m_pendingPaymentId;
    m_pendingPaymentId.clear();
    return pending;
}

QString DeepLink::takePendingReferralCode()
{
    const QString pending = m_pendingReferralCode;
    m_pendingReferralCode.clear();
    return pending;
}

bool DeepLink::forwardToPrimary(const QString &url, int timeoutMs)
{
    if (url.isEmpty()) {
        return false;
    }

    QLocalSocket socket;
    socket.connectToServer(serverName());
    if (!socket.waitForConnected(timeoutMs)) {
        return false;
    }

    QByteArray payload = url.toUtf8();
    payload.append('\n');
    socket.write(payload);
    socket.flush();

    const bool written = socket.waitForBytesWritten(timeoutMs);
    socket.disconnectFromServer();
    return written;
}

bool DeepLink::startPrimary()
{
    if (m_primary) {
        return true;
    }

    m_shared = new QSharedMemory(sharedMemoryKey(), this);

    bool ownsMarker = m_shared->create(1);
    if (!ownsMarker) {
        // Live primary? The socket is the liveness source of truth.
        QLocalSocket probe;
        probe.connectToServer(serverName());
        if (probe.waitForConnected(300)) {
            probe.disconnectFromServer();
            return false;
        }

        // A crashed primary can leave the shared segment behind. Detaching as
        // the last process removes it on Unix; on Windows the segment dies
        // with the process.
        if (m_shared->attach()) {
            m_shared->detach();
        }
        ownsMarker = m_shared->create(1);
    }

    if (ownsMarker) {
        // Only remove a stale socket file when we own the marker; otherwise a
        // live primary could still be starting up.
        QLocalServer::removeServer(serverName());
    }

    m_server = new QLocalServer(this);
    m_server->setSocketOptions(QLocalServer::UserAccessOption);
    if (!m_server->listen(serverName())) {
        qWarning() << "DeepLink: cannot listen on" << serverName()
                   << m_server->errorString();
        if (m_shared->isAttached()) {
            m_shared->detach();
        }
        delete m_server;
        m_server = nullptr;
        return false;
    }

    connect(m_server, &QLocalServer::newConnection, this, &DeepLink::handleConnection);
    m_primary = true;
    return true;
}

void DeepLink::handleConnection()
{
    while (m_server != nullptr && m_server->hasPendingConnections()) {
        QLocalSocket *socket = m_server->nextPendingConnection();
        if (socket == nullptr) {
            return;
        }

        m_buffers.insert(socket, QByteArray());
        connect(socket, &QLocalSocket::readyRead, this, [this, socket]() {
            handleSocketData(socket);
        });
        connect(socket, &QLocalSocket::disconnected, this, [this, socket]() {
            handleSocketData(socket);
            m_buffers.remove(socket);
            socket->deleteLater();
        });

        // Data may already be buffered before the readyRead connection.
        if (socket->bytesAvailable() > 0) {
            handleSocketData(socket);
        }
    }
}

void DeepLink::handleSocketData(QLocalSocket *socket)
{
    if (socket == nullptr) {
        return;
    }

    QByteArray &buffer = m_buffers[socket];
    buffer += socket->readAll();

    int newline = buffer.indexOf('\n');
    while (newline >= 0) {
        const QByteArray line = buffer.left(newline).trimmed();
        buffer.remove(0, newline + 1);

        const QString paymentId = paymentIdFromUrl(QString::fromUtf8(line));
        if (!paymentId.isEmpty()) {
            m_pendingPaymentId = paymentId;
            emit paymentUrlReceived(paymentId);
        }
        else {
            const QString referralCode = referralCodeFromUrl(QString::fromUtf8(line));
            if (!referralCode.isEmpty()) {
                m_pendingReferralCode = referralCode;
                emit referralCodeReceived(referralCode);
            }
        }

        newline = buffer.indexOf('\n');
    }
}
