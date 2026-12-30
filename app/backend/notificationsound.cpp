#include "notificationsound.h"

#include <QByteArray>
#include <QDebug>
#include <QFile>

NotificationSound *NotificationSound::s_instance = nullptr;

NotificationSound::NotificationSound(QObject *parent)
    : QObject(parent)
{
    s_instance = this;
}

NotificationSound::~NotificationSound()
{
    if (m_device != 0) {
        SDL_CloseAudioDevice(m_device);
        m_device = 0;
    }
    if (m_ownedAudioSubsystem) {
        SDL_QuitSubSystem(SDL_INIT_AUDIO);
    }
    if (s_instance == this) {
        s_instance = nullptr;
    }
}

NotificationSound *NotificationSound::instance()
{
    return s_instance;
}

QByteArray NotificationSound::loadWav(const QString &kind, SDL_AudioSpec *spec)
{
    QString fileKind = kind;
    if (fileKind != QStringLiteral("warning") &&
            fileKind != QStringLiteral("critical")) {
        fileKind = QStringLiteral("info");
    }

    QFile file(QStringLiteral(":/res/sounds/notice_%1.wav").arg(fileKind));
    if (!file.open(QIODevice::ReadOnly)) {
        qWarning() << "Notification sound missing:" << file.fileName();
        return {};
    }
    const QByteArray bytes = file.readAll();
    if (bytes.isEmpty()) {
        return {};
    }

    SDL_AudioSpec loaded = {};
    Uint8 *buffer = nullptr;
    Uint32 length = 0;
    SDL_RWops *rw = SDL_RWFromConstMem(bytes.constData(), bytes.size());
    if (rw == nullptr || SDL_LoadWAV_RW(rw, 1, &loaded, &buffer, &length) == nullptr) {
        qWarning() << "Notification sound decode failed:" << file.fileName();
        if (rw != nullptr) {
            SDL_FreeRW(rw);
        }
        return {};
    }

    QByteArray pcm(reinterpret_cast<const char *>(buffer), static_cast<int>(length));
    SDL_FreeWAV(buffer);
    if (spec != nullptr) {
        *spec = loaded;
    }
    return pcm;
}

bool NotificationSound::ensureDevice(const SDL_AudioSpec &spec)
{
    if (m_device != 0) {
        return true;
    }

    if (SDL_WasInit(SDL_INIT_AUDIO) == 0) {
        if (SDL_InitSubSystem(SDL_INIT_AUDIO) != 0) {
            qWarning() << "Notification sound: SDL audio init failed:" << SDL_GetError();
            return false;
        }
        m_ownedAudioSubsystem = true;
    }

    SDL_AudioSpec desired = spec;
    desired.callback = nullptr;
    desired.userdata = nullptr;
    m_device = SDL_OpenAudioDevice(nullptr, 0, &desired, &m_spec, 0);
    if (m_device == 0) {
        qWarning() << "Notification sound: audio device open failed:" << SDL_GetError();
        return false;
    }
    SDL_PauseAudioDevice(m_device, 0);
    return true;
}

void NotificationSound::play(const QString &kind)
{
    SDL_AudioSpec spec = {};
    const QByteArray pcm = loadWav(kind, &spec);
    if (pcm.isEmpty() || !ensureDevice(spec)) {
        return;
    }

    // Notification sounds are interruptions, not a queue. Replace any
    // previous short cue so a repeated health sample cannot build a backlog.
    if (SDL_GetQueuedAudioSize(m_device) > 0) {
        SDL_ClearQueuedAudio(m_device);
    }
    if (SDL_QueueAudio(m_device, pcm.constData(), pcm.size()) != 0) {
        qWarning() << "Notification sound: queue failed:" << SDL_GetError();
        return;
    }
    SDL_PauseAudioDevice(m_device, 0);
}
