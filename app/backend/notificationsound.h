#pragma once

#include <QObject>
#include <QString>

#define SDL_MAIN_HANDLED
#include <SDL.h>

// Tiny SDL notification mixer. The stream already owns SDL's audio subsystem;
// this class uses a separate SDL audio device and SDL_QueueAudio for short
// bundled WAV files, so it never touches the stream's audio callback or QML.
class NotificationSound : public QObject
{
    Q_OBJECT

public:
    explicit NotificationSound(QObject *parent = nullptr);
    ~NotificationSound() override;

    static NotificationSound *instance();

    // kind: info | warning | critical
    Q_INVOKABLE void play(const QString &kind);

private:
    bool ensureDevice(const SDL_AudioSpec &spec);
    QByteArray loadWav(const QString &kind, SDL_AudioSpec *spec);

    static NotificationSound *s_instance;
    SDL_AudioDeviceID m_device = 0;
    SDL_AudioSpec m_spec = {};
    bool m_ownedAudioSubsystem = false;
};
