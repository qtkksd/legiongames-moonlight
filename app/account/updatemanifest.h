#pragma once

#include <QByteArray>
#include <QJsonObject>
#include <QMap>
#include <QString>

struct UpdateAsset
{
    QString url;
    qint64 size = 0;
    QString sha256;

    bool isValid() const;
};

struct UpdateManifest
{
    bool disabled = false;
    QString schema;
    QString version;
    int build = 0;
    QString commitFull;
    int minSupportedBuild = 0;
    QMap<QString, UpdateAsset> assets;
};

// Ed25519 + RSA-PSS signed update manifest verification.
//
// Manifest layout (schema 2):
//   {"schema":2,"version":"1.2.3","build":456,"commit_full":"<sha>",
//    "min_supported_build":400,
//    "signatures":[
//      {"alg":"ed25519","key_id":"prod-2026-01","signature":"<base64url>"},
//      {"alg":"rsa-pss-sha256","key_id":"prod-rsa-2026-01","signature":"<base64url>"}
//    ],
//    "assets":{"windows":{"url":"https://...","size":123,"sha256":"<hex>"},
//              "linux":{...}}}
//
// Both signatures cover the canonical sorted-keys JSON of the object with the
// `signatures` member removed (see CryptoUtil::canonicalJson). Both are
// required: Ed25519 gives the existing fast signature, RSA-PSS gives an
// independent signature family. The signatures are verified before any field
// is trusted, then the artifact size and SHA-256 are checked after download.
//
// Ed25519 keys are raw 32-byte public keys. RSA-PSS keys are DER-encoded
// SubjectPublicKeyInfo (i.e. the output of `openssl pkey -pubout -outform DER`)
// with at least 3072 bits. RSA signatures use SHA-256 and PSS with a digest
// length salt.
namespace UpdateManifestParser
{
    enum class UpdateKeyAlgorithm {
        Ed25519,
        RsaPssSha256,
    };

    bool verificationConfigured();
    bool verifyAndParse(const QByteArray &raw, UpdateManifest *out, QString *errorCode);
    bool parseVerified(const QJsonObject &object, UpdateManifest *out, QString *errorCode);

    QByteArray canonicalSignedBytes(const QJsonObject &objectWithoutSignatures);
    bool verifyEd25519(const QByteArray &message, const QByteArray &signature,
                       const QByteArray &publicKey, QString *errorCode);
    bool verifyRsaPss(const QByteArray &message, const QByteArray &signature,
                      const QByteArray &publicKeyDer, QString *errorCode);
    bool pinnedKey(const QString &keyId, UpdateKeyAlgorithm algorithm,
                   QByteArray *publicKey);

    QString sha256Hex(const QByteArray &data);
    QString errorMessageFor(const QString &code);
};
