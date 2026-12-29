#include "updatemanifest.h"

#include "cryptoutil.h"

#include <QCryptographicHash>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonValue>
#include <QRegularExpression>
#include <QUrl>

#include <openssl/evp.h>
#include <openssl/rsa.h>
#include <openssl/x509.h>

// ---------------------------------------------------------------------------
// UPDATE TRUST ANCHORS
//
// `kUpdateKeys` pins the Ed25519 and RSA-PSS public keys that sign the update
// manifest. Real keys are installed for both environments (staging keys under
// LG_STAGING_BUILD, production keys otherwise). Private keys live in OpenBao
// under stg/moonlight and prod/moonlight; only public keys are compiled in.
// During rotation add a second entry with a new key id and keep the old one
// until the cohort has moved.
//
// Do not weaken this to "accept if not configured": a client that downloads and
// executes an unverified installer hands full vault access to the update
// channel.
// ---------------------------------------------------------------------------
#ifdef LG_STAGING_BUILD
static const unsigned char kStagingKey[32] = {
    0x90, 0x44, 0xa5, 0x78, 0x26, 0x7a, 0xd5, 0x46,
    0xfa, 0x52, 0x77, 0xe7, 0x27, 0x07, 0x48, 0x33,
    0xa0, 0xd6, 0x58, 0xc7, 0xa6, 0xf1, 0x58, 0xb9,
    0xba, 0x5d, 0xa0, 0xa4, 0x10, 0x2a, 0x78, 0xb3,
};
static const unsigned char kStagingRsaKey[550] = {
    0x30, 0x82, 0x02, 0x22, 0x30, 0x0d, 0x06, 0x09,
    0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01,
    0x01, 0x05, 0x00, 0x03, 0x82, 0x02, 0x0f, 0x00,
    0x30, 0x82, 0x02, 0x0a, 0x02, 0x82, 0x02, 0x01,
    0x00, 0xd1, 0x79, 0x42, 0x83, 0xda, 0x7f, 0x81,
    0xdc, 0xee, 0x0e, 0x15, 0x83, 0xde, 0x9e, 0x1d,
    0x1f, 0x9f, 0xce, 0x6a, 0x74, 0x9d, 0xe0, 0x5f,
    0x9e, 0x35, 0xa4, 0x2b, 0x6d, 0x68, 0x23, 0x69,
    0x1c, 0xee, 0x69, 0x36, 0x97, 0x05, 0x74, 0xea,
    0x26, 0xd7, 0xa6, 0xb4, 0xf6, 0xf4, 0x3b, 0x96,
    0x1f, 0x58, 0xb4, 0xd2, 0x75, 0x25, 0x2c, 0x3c,
    0xae, 0xa2, 0x8f, 0xa0, 0x0e, 0xcd, 0xc1, 0xae,
    0xb8, 0xda, 0xf7, 0x3c, 0xdd, 0x95, 0xb6, 0x68,
    0xd5, 0x6f, 0x6e, 0x08, 0xdb, 0x88, 0xff, 0xdf,
    0x02, 0x89, 0xd8, 0x50, 0x88, 0x4c, 0x70, 0xf7,
    0x0b, 0x05, 0x02, 0xe3, 0xa4, 0x7d, 0xd5, 0x34,
    0x8f, 0x48, 0x8b, 0x55, 0xa6, 0xe9, 0x7e, 0xcc,
    0x0e, 0x74, 0x95, 0x59, 0x78, 0x30, 0x1c, 0x78,
    0x1e, 0x92, 0x87, 0xb2, 0x96, 0xbd, 0xb5, 0x40,
    0xc0, 0x13, 0x7c, 0x52, 0x3c, 0x41, 0xad, 0x49,
    0x4f, 0x87, 0x6e, 0xb9, 0xf8, 0xbc, 0x09, 0xdd,
    0x66, 0xad, 0x06, 0x22, 0xac, 0x43, 0x0d, 0xb8,
    0x09, 0xe0, 0x45, 0x5c, 0x43, 0x2f, 0x14, 0x95,
    0x30, 0xe6, 0xe1, 0x6d, 0xc0, 0x61, 0x13, 0xb2,
    0x43, 0x04, 0x1c, 0x7f, 0xd1, 0x09, 0xb9, 0xa7,
    0xfa, 0x50, 0xdf, 0xbb, 0xc2, 0x02, 0x6b, 0xd0,
    0x41, 0xd6, 0x73, 0x5a, 0xe7, 0x50, 0xda, 0xc5,
    0xc8, 0xbd, 0x0e, 0xf7, 0x4f, 0x95, 0x79, 0x36,
    0xcf, 0xea, 0x89, 0xc5, 0xa6, 0xb2, 0x1a, 0xd5,
    0xa0, 0x94, 0xf2, 0x4b, 0x49, 0xbc, 0x59, 0x55,
    0xf8, 0x62, 0x65, 0xe2, 0x93, 0x1e, 0x40, 0x1e,
    0x99, 0xa3, 0x72, 0xdb, 0xd4, 0x05, 0x09, 0xcf,
    0xde, 0x15, 0x22, 0xab, 0x5f, 0x90, 0x18, 0xe7,
    0x13, 0xe1, 0xb7, 0xad, 0x28, 0x77, 0x17, 0x6e,
    0x5b, 0x36, 0x6a, 0x1f, 0xeb, 0x04, 0xa3, 0xb8,
    0x44, 0x40, 0xba, 0x4d, 0xe7, 0x8b, 0x3e, 0x09,
    0xa7, 0xb5, 0xd4, 0x94, 0x44, 0x9f, 0xc2, 0x29,
    0xd1, 0x4a, 0x38, 0xc9, 0x6f, 0x09, 0x8c, 0x7a,
    0xef, 0x24, 0xad, 0xec, 0xf1, 0xad, 0xe2, 0xcb,
    0xd6, 0x0b, 0xcd, 0xc3, 0x1d, 0x8e, 0x12, 0x0e,
    0x3c, 0x22, 0x42, 0x59, 0xb2, 0x41, 0x6c, 0xfd,
    0xea, 0x6a, 0x73, 0xbe, 0x09, 0x20, 0xaa, 0x58,
    0x67, 0xee, 0x97, 0x79, 0xa0, 0x0d, 0x3e, 0x0e,
    0xaa, 0xd3, 0x36, 0xdd, 0x0a, 0x88, 0xc6, 0xd0,
    0x67, 0xfd, 0xd0, 0x51, 0xc2, 0x45, 0x9f, 0x17,
    0xd9, 0x65, 0xc3, 0xf2, 0x46, 0x61, 0x83, 0x45,
    0x9f, 0x06, 0xb4, 0x77, 0x0b, 0x22, 0x6b, 0x8f,
    0x9e, 0xf4, 0xab, 0x7f, 0x63, 0xac, 0xde, 0x6a,
    0xff, 0xd1, 0xb1, 0x27, 0xc7, 0xaa, 0x5c, 0x7d,
    0xb7, 0xe2, 0x96, 0xf8, 0x03, 0xfd, 0xb9, 0x8c,
    0xc1, 0x03, 0x56, 0x8e, 0x85, 0xb0, 0xaf, 0xda,
    0xc8, 0x5e, 0xcc, 0xec, 0xe3, 0x94, 0x4c, 0xc8,
    0x50, 0xa6, 0x53, 0x27, 0x21, 0x65, 0xe5, 0xe1,
    0x90, 0x0b, 0x1e, 0xf4, 0x47, 0xe1, 0x82, 0xd1,
    0x68, 0x27, 0xed, 0x41, 0x84, 0xab, 0x9b, 0x4f,
    0x5f, 0xcd, 0xc3, 0xce, 0xfb, 0x5f, 0xb8, 0x60,
    0x21, 0x83, 0xcf, 0x58, 0x20, 0x10, 0x1e, 0x2e,
    0x9c, 0x5e, 0x99, 0xe4, 0xd9, 0xca, 0xeb, 0x80,
    0xa7, 0x1a, 0x05, 0xbb, 0xf6, 0x28, 0x71, 0x09,
    0xfc, 0x4f, 0xa9, 0xa7, 0x45, 0x92, 0x71, 0xee,
    0x90, 0x34, 0x31, 0x02, 0xb6, 0xe2, 0x91, 0xa3,
    0x1f, 0x1f, 0x81, 0xcc, 0x1c, 0x6c, 0x1e, 0x02,
    0x56, 0x1e, 0xe5, 0xcc, 0xfe, 0x64, 0x9c, 0xde,
    0xc3, 0x9f, 0xa1, 0x89, 0xc6, 0xf2, 0x9e, 0x51,
    0xda, 0xe2, 0xd7, 0xcb, 0xb0, 0x5c, 0x05, 0x69,
    0x27, 0xc6, 0x61, 0xe5, 0x54, 0x72, 0xe2, 0x70,
    0x2c, 0xf9, 0xac, 0xe6, 0x70, 0x39, 0x15, 0x20,
    0x5e, 0xf8, 0x0b, 0x0b, 0x6b, 0x8f, 0x06, 0xca,
    0xf9, 0x02, 0x03, 0x01, 0x00, 0x01,
};
#else
static const unsigned char kProdKey[32] = {
    0xce, 0xbd, 0x8a, 0x37, 0x59, 0xc2, 0x04, 0xbc,
    0xda, 0x89, 0x3b, 0x1c, 0x4b, 0x22, 0x3b, 0x8d,
    0xc9, 0x78, 0xc3, 0x3f, 0x4d, 0x2c, 0x1a, 0x85,
    0xd4, 0xe9, 0xfd, 0xbb, 0x52, 0x10, 0x29, 0x7d,
};
static const unsigned char kProdRsaKey[550] = {
    0x30, 0x82, 0x02, 0x22, 0x30, 0x0d, 0x06, 0x09,
    0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01,
    0x01, 0x05, 0x00, 0x03, 0x82, 0x02, 0x0f, 0x00,
    0x30, 0x82, 0x02, 0x0a, 0x02, 0x82, 0x02, 0x01,
    0x00, 0xbe, 0x5e, 0xa0, 0x05, 0x2f, 0x4d, 0xf5,
    0x05, 0x76, 0x51, 0xbd, 0x2b, 0x66, 0x8a, 0xe5,
    0xbd, 0x97, 0x0d, 0x78, 0xee, 0xc7, 0x0b, 0xac,
    0xd4, 0xdf, 0xd9, 0x0e, 0x0a, 0xc2, 0x76, 0xab,
    0xed, 0x0f, 0x7c, 0xf7, 0x82, 0x3f, 0x5f, 0xe1,
    0x18, 0x8a, 0x1f, 0x38, 0x95, 0x23, 0xc2, 0xab,
    0x3c, 0xc2, 0x27, 0xc9, 0x6b, 0x75, 0x0f, 0x2e,
    0x17, 0x25, 0x93, 0xcd, 0xd2, 0x2c, 0x85, 0xfe,
    0x00, 0x8e, 0x4e, 0xab, 0xbb, 0x2e, 0xed, 0xf5,
    0x29, 0x63, 0xce, 0xe2, 0x78, 0xf6, 0x7f, 0x53,
    0xb4, 0xf5, 0xdf, 0x53, 0x5c, 0xe0, 0xf0, 0xc4,
    0x4b, 0x2d, 0x98, 0x41, 0xe5, 0x4b, 0x98, 0x76,
    0x7d, 0x41, 0xdc, 0x79, 0xc6, 0x3d, 0xec, 0x60,
    0xf7, 0x2e, 0x77, 0x96, 0x92, 0xab, 0xa7, 0xc2,
    0xf4, 0x6e, 0xec, 0x07, 0xd5, 0xad, 0xe3, 0x62,
    0x10, 0x35, 0xc3, 0x40, 0x58, 0xc1, 0xe0, 0x09,
    0x5c, 0x5f, 0xc4, 0x7f, 0xc5, 0x52, 0xd1, 0xb2,
    0x28, 0xff, 0x44, 0xf2, 0xfa, 0x80, 0x76, 0x74,
    0x98, 0x61, 0x01, 0xbf, 0x6f, 0x33, 0x79, 0xe8,
    0x24, 0xcd, 0xe3, 0xfe, 0x70, 0xa7, 0x73, 0xcd,
    0x7e, 0x9b, 0x68, 0x04, 0x0f, 0x8f, 0x45, 0x12,
    0x12, 0xbc, 0x94, 0xee, 0xae, 0x29, 0xbf, 0x4a,
    0x2b, 0x1c, 0xeb, 0xe6, 0x9e, 0x05, 0x1f, 0x03,
    0x5e, 0x05, 0x05, 0x3c, 0x02, 0x9a, 0xb0, 0xbf,
    0x27, 0xe4, 0x80, 0x89, 0x0e, 0x7a, 0xcb, 0xdb,
    0x93, 0x07, 0xc9, 0x2e, 0x28, 0x19, 0x9d, 0x3c,
    0xa6, 0x8d, 0x79, 0xbc, 0x1b, 0x2e, 0x24, 0xb3,
    0xde, 0xbd, 0x5b, 0x5b, 0x64, 0x4d, 0x8d, 0xb9,
    0x2b, 0xe0, 0x0d, 0xf0, 0x25, 0x52, 0xb6, 0xca,
    0xc7, 0x68, 0xfd, 0x36, 0xe3, 0xf4, 0x00, 0x93,
    0x4d, 0xa8, 0xf3, 0x48, 0xb0, 0xdf, 0x8e, 0xa5,
    0xc5, 0xdd, 0x0a, 0xff, 0x66, 0xbd, 0xa6, 0x51,
    0x51, 0xa0, 0x6e, 0xe6, 0x89, 0x76, 0xbe, 0xa5,
    0xd6, 0x47, 0x98, 0x6e, 0x10, 0x8c, 0x8b, 0x2f,
    0x7e, 0xa3, 0xa6, 0x14, 0x0b, 0xb8, 0x16, 0x28,
    0x18, 0xf0, 0xaf, 0x22, 0x4d, 0x58, 0x38, 0x6b,
    0xd7, 0x1c, 0x3e, 0x21, 0x93, 0xc7, 0xf0, 0xbf,
    0x2b, 0x78, 0x02, 0xd5, 0xd3, 0x73, 0xf5, 0xf6,
    0x14, 0x61, 0xdf, 0x6b, 0x96, 0x7a, 0x2e, 0xe7,
    0x94, 0xad, 0xdf, 0x45, 0x49, 0xf4, 0x0a, 0xe6,
    0x63, 0x63, 0xb5, 0xd4, 0x03, 0x07, 0x20, 0x7f,
    0xaa, 0x1c, 0x01, 0xd1, 0x4f, 0x33, 0x98, 0xf0,
    0x5f, 0xf8, 0xcc, 0x2c, 0xd7, 0xa2, 0xbb, 0x27,
    0x5e, 0x37, 0x80, 0x23, 0x87, 0x6e, 0x0e, 0x48,
    0xf2, 0x03, 0x91, 0xbf, 0xc8, 0xb5, 0xf2, 0x72,
    0x8c, 0x81, 0x9f, 0x4d, 0xa0, 0x68, 0x7c, 0x8d,
    0xb3, 0x37, 0xe2, 0x8c, 0xf6, 0x94, 0xd2, 0x00,
    0x54, 0x03, 0x6c, 0x0b, 0x88, 0x7b, 0x89, 0x78,
    0xed, 0xba, 0x27, 0x23, 0x2b, 0x86, 0x3f, 0x33,
    0x6d, 0xcb, 0x64, 0x53, 0x86, 0x67, 0x1c, 0x6e,
    0xf4, 0x34, 0xe6, 0x3a, 0xbd, 0x6c, 0x13, 0x8e,
    0x03, 0x3e, 0x85, 0x0f, 0xfe, 0x65, 0x18, 0xbf,
    0x75, 0x02, 0x92, 0xf6, 0x99, 0xd0, 0xa2, 0xcf,
    0x35, 0x14, 0x80, 0x5c, 0x89, 0x9f, 0x0a, 0x73,
    0x03, 0x33, 0xe8, 0xc5, 0x1d, 0xb3, 0xb1, 0x2c,
    0xc2, 0x96, 0x8d, 0x1a, 0xb8, 0xb6, 0x58, 0xe2,
    0x61, 0xcc, 0x90, 0x4b, 0xfd, 0xfe, 0x5e, 0x5a,
    0x6c, 0xad, 0x0e, 0x0d, 0xc5, 0xcc, 0x2d, 0xf3,
    0xba, 0x97, 0xe4, 0xda, 0xff, 0xa3, 0xf0, 0x8a,
    0xaf, 0x87, 0xb8, 0x51, 0x7d, 0xa6, 0xee, 0x20,
    0xbb, 0x55, 0xba, 0x7f, 0x24, 0xe8, 0x71, 0x15,
    0xee, 0x63, 0x06, 0xd8, 0xbf, 0xfa, 0x55, 0xde,
    0x99, 0x95, 0xc3, 0x19, 0x69, 0xd0, 0x34, 0x7f,
    0x39, 0x5f, 0x88, 0xa8, 0x2d, 0x69, 0x48, 0x7c,
    0x2b, 0x02, 0x03, 0x01, 0x00, 0x01,
};
#endif

namespace {

struct PinnedKey
{
    const char *id;
    UpdateManifestParser::UpdateKeyAlgorithm algorithm;
    const unsigned char *bytes;
    int size;
};

const PinnedKey kUpdateKeys[] = {
#ifdef LG_STAGING_BUILD
    { "stg-2026-01", UpdateManifestParser::UpdateKeyAlgorithm::Ed25519,
      kStagingKey, 32 },
    { "stg-rsa-2026-01", UpdateManifestParser::UpdateKeyAlgorithm::RsaPssSha256,
      kStagingRsaKey, static_cast<int>(sizeof(kStagingRsaKey)) },
#else
    { "prod-2026-01", UpdateManifestParser::UpdateKeyAlgorithm::Ed25519,
      kProdKey, 32 },
    { "prod-rsa-2026-01", UpdateManifestParser::UpdateKeyAlgorithm::RsaPssSha256,
      kProdRsaKey, static_cast<int>(sizeof(kProdRsaKey)) },
#endif
};

bool isPlaceholder(const QByteArray &key)
{
    if (key.isEmpty()) {
        return true;
    }
    for (const char byte : key) {
        if (byte != 0) {
            return false;
        }
    }
    return true;
}

bool isValidSha256Hex(const QString &value)
{
    static const QRegularExpression hex(QStringLiteral("^[0-9a-fA-F]{64}$"));
    return hex.match(value).hasMatch();
}

bool decodeSignature(const QString &encoded, QByteArray *out)
{
    if (encoded.isEmpty()) {
        return false;
    }

    QByteArray decoded = CryptoUtil::base64UrlDecode(encoded.toLatin1());
    if (decoded.isEmpty()) {
        QByteArray padded = encoded.toLatin1();
        while (padded.size() % 4 != 0) {
            padded.append('=');
        }
        decoded = QByteArray::fromBase64(padded);
    }
    if (decoded.isEmpty() || decoded.size() > 1024) {
        return false;
    }
    *out = decoded;
    return true;
}

bool hasSignatureAlgorithm(const QJsonArray &signatures, const QString &algorithm,
                           QString *errorCode)
{
    for (const QJsonValue &value : signatures) {
        if (!value.isObject()) {
            if (errorCode) {
                *errorCode = QStringLiteral("update_manifest_malformed");
            }
            return false;
        }
        const QJsonObject entry = value.toObject();
        if (entry.value(QStringLiteral("alg")).toString() == algorithm) {
            return true;
        }
    }
    return false;
}

bool verifySignatures(const QByteArray &message, const QJsonArray &signatures,
                      QString *errorCode)
{
    bool validEd25519 = false;
    bool validRsaPss = false;
    bool unknownKey = false;

    for (const QJsonValue &value : signatures) {
        const QJsonObject entry = value.toObject();
        const QString algorithm = entry.value(QStringLiteral("alg")).toString();
        const QString keyId = entry.value(QStringLiteral("key_id")).toString();
        QByteArray signature;
        if (!decodeSignature(entry.value(QStringLiteral("signature")).toString(),
                             &signature)) {
            if (errorCode) {
                *errorCode = QStringLiteral("update_signature_invalid");
            }
            return false;
        }

        if (algorithm == QLatin1String("ed25519")) {
            QByteArray publicKey;
            if (!UpdateManifestParser::pinnedKey(
                    keyId, UpdateManifestParser::UpdateKeyAlgorithm::Ed25519,
                    &publicKey)) {
                unknownKey = true;
                continue;
            }
            if (UpdateManifestParser::verifyEd25519(
                    message, signature, publicKey, errorCode)) {
                validEd25519 = true;
            }
        }
        else if (algorithm == QLatin1String("rsa-pss-sha256")) {
            QByteArray publicKey;
            if (!UpdateManifestParser::pinnedKey(
                    keyId, UpdateManifestParser::UpdateKeyAlgorithm::RsaPssSha256,
                    &publicKey)) {
                unknownKey = true;
                continue;
            }
            if (UpdateManifestParser::verifyRsaPss(
                    message, signature, publicKey, errorCode)) {
                validRsaPss = true;
            }
        }
    }

    if (!validEd25519 || !validRsaPss) {
        if (errorCode) {
            *errorCode = unknownKey ? QStringLiteral("update_key_unknown")
                                    : QStringLiteral("update_signature_invalid");
        }
        return false;
    }
    return true;
}

} // namespace

bool UpdateAsset::isValid() const
{
    if (url.isEmpty() || size <= 0 || !isValidSha256Hex(sha256)) {
        return false;
    }
    const QUrl parsed(url);
    return parsed.isValid() &&
           parsed.scheme().compare(QLatin1String("https"), Qt::CaseInsensitive) == 0 &&
           !parsed.host().isEmpty();
}

bool UpdateManifestParser::verificationConfigured()
{
    bool hasEd25519 = false;
    bool hasRsaPss = false;
    for (const PinnedKey &key : kUpdateKeys) {
        const QByteArray bytes(reinterpret_cast<const char *>(key.bytes), key.size);
        if (isPlaceholder(bytes)) {
            continue;
        }
        if (key.algorithm == UpdateKeyAlgorithm::Ed25519) {
            hasEd25519 = true;
        }
        else if (key.algorithm == UpdateKeyAlgorithm::RsaPssSha256) {
            hasRsaPss = true;
        }
    }
    return hasEd25519 && hasRsaPss;
}

bool UpdateManifestParser::pinnedKey(const QString &keyId, UpdateKeyAlgorithm algorithm,
                                     QByteArray *publicKey)
{
    if (keyId.isEmpty()) {
        return false;
    }

    for (const PinnedKey &key : kUpdateKeys) {
        if (keyId != QLatin1String(key.id) || key.algorithm != algorithm) {
            continue;
        }
        const QByteArray bytes(reinterpret_cast<const char *>(key.bytes), key.size);
        if (isPlaceholder(bytes)) {
            return false;
        }
        if (publicKey) {
            *publicKey = bytes;
        }
        return true;
    }

    return false;
}

QByteArray UpdateManifestParser::canonicalSignedBytes(const QJsonObject &objectWithoutSignatures)
{
    return CryptoUtil::canonicalJson(objectWithoutSignatures);
}

QString UpdateManifestParser::sha256Hex(const QByteArray &data)
{
    return QString::fromLatin1(CryptoUtil::sha256(data).toHex());
}

bool UpdateManifestParser::verifyEd25519(const QByteArray &message,
                                         const QByteArray &signature,
                                         const QByteArray &publicKey, QString *errorCode)
{
    if (signature.size() != 64 || publicKey.size() != 32) {
        if (errorCode) {
            *errorCode = QStringLiteral("update_signature_invalid");
        }
        return false;
    }

#if OPENSSL_VERSION_NUMBER >= 0x10101000L
    EVP_PKEY *key = EVP_PKEY_new_raw_public_key(
        EVP_PKEY_ED25519, nullptr,
        reinterpret_cast<const unsigned char *>(publicKey.constData()),
        static_cast<size_t>(publicKey.size()));
    if (key == nullptr) {
        if (errorCode) {
            *errorCode = QStringLiteral("update_verification_unavailable");
        }
        return false;
    }

    bool valid = false;
    EVP_MD_CTX *ctx = EVP_MD_CTX_new();
    if (ctx != nullptr) {
        if (EVP_DigestVerifyInit(ctx, nullptr, nullptr, nullptr, key) == 1) {
            const int result = EVP_DigestVerify(
                ctx,
                reinterpret_cast<const unsigned char *>(signature.constData()),
                static_cast<size_t>(signature.size()),
                reinterpret_cast<const unsigned char *>(message.constData()),
                static_cast<size_t>(message.size()));
            valid = (result == 1);
        }
        EVP_MD_CTX_free(ctx);
    }
    EVP_PKEY_free(key);

    if (!valid && errorCode) {
        *errorCode = QStringLiteral("update_signature_invalid");
    }
    return valid;
#else
    // The pinned build toolchain always ships OpenSSL 1.1.1+ (macOS 3.x,
    // Windows 3.x, Linux pkg-config). Refuse rather than skip verification.
    if (errorCode) {
        *errorCode = QStringLiteral("update_verification_unavailable");
    }
    return false;
#endif
}

bool UpdateManifestParser::verifyRsaPss(const QByteArray &message,
                                        const QByteArray &signature,
                                        const QByteArray &publicKeyDer,
                                        QString *errorCode)
{
    if (signature.isEmpty() || publicKeyDer.isEmpty()) {
        if (errorCode) {
            *errorCode = QStringLiteral("update_signature_invalid");
        }
        return false;
    }

#if OPENSSL_VERSION_NUMBER >= 0x10101000L
    const unsigned char *der = reinterpret_cast<const unsigned char *>(
        publicKeyDer.constData());
    EVP_PKEY *key = d2i_PUBKEY(nullptr, &der, publicKeyDer.size());
    if (key == nullptr) {
        if (errorCode) {
            *errorCode = QStringLiteral("update_verification_unavailable");
        }
        return false;
    }

    bool valid = false;
    if (EVP_PKEY_base_id(key) == EVP_PKEY_RSA && EVP_PKEY_bits(key) >= 3072) {
        EVP_MD_CTX *ctx = EVP_MD_CTX_new();
        EVP_PKEY_CTX *pkeyContext = nullptr;
        if (ctx != nullptr &&
            EVP_DigestVerifyInit(ctx, &pkeyContext, EVP_sha256(), nullptr, key) == 1 &&
            EVP_PKEY_CTX_set_rsa_padding(pkeyContext, RSA_PKCS1_PSS_PADDING) > 0 &&
            EVP_PKEY_CTX_set_rsa_pss_saltlen(
                pkeyContext, RSA_PSS_SALTLEN_DIGEST) > 0) {
            const int result = EVP_DigestVerify(
                ctx,
                reinterpret_cast<const unsigned char *>(signature.constData()),
                static_cast<size_t>(signature.size()),
                reinterpret_cast<const unsigned char *>(message.constData()),
                static_cast<size_t>(message.size()));
            valid = (result == 1);
        }
        EVP_MD_CTX_free(ctx);
    }
    EVP_PKEY_free(key);

    if (!valid && errorCode) {
        *errorCode = QStringLiteral("update_signature_invalid");
    }
    return valid;
#else
    // The pinned build toolchain always ships OpenSSL 1.1.1+ (macOS 3.x,
    // Windows 3.x, Linux pkg-config). Refuse rather than skip verification.
    if (errorCode) {
        *errorCode = QStringLiteral("update_verification_unavailable");
    }
    return false;
#endif
}

bool UpdateManifestParser::verifyAndParse(const QByteArray &raw, UpdateManifest *out,
                                          QString *errorCode)
{
    if (out == nullptr) {
        if (errorCode) {
            *errorCode = QStringLiteral("update_manifest_malformed");
        }
        return false;
    }
    *out = UpdateManifest();

    QJsonParseError parseError;
    const QJsonDocument document = QJsonDocument::fromJson(raw, &parseError);
    if (document.isNull() || !document.isObject()) {
        if (errorCode) {
            *errorCode = QStringLiteral("update_manifest_malformed");
        }
        return false;
    }

    const QJsonObject object = document.object();

    const QJsonValue signaturesValue = object.value(QStringLiteral("signatures"));
    if (!signaturesValue.isArray()) {
        if (errorCode) {
            *errorCode = QStringLiteral("update_manifest_malformed");
        }
        return false;
    }
    const QJsonArray signatures = signaturesValue.toArray();

    if (!hasSignatureAlgorithm(signatures, QStringLiteral("ed25519"), errorCode) ||
        !hasSignatureAlgorithm(signatures, QStringLiteral("rsa-pss-sha256"), errorCode)) {
        if (errorCode && errorCode->isEmpty()) {
            *errorCode = QStringLiteral("update_signatures_missing");
        }
        return false;
    }

    if (!verificationConfigured()) {
        if (errorCode) {
            *errorCode = QStringLiteral("update_verification_unavailable");
        }
        return false;
    }

    QJsonObject signedObject = object;
    signedObject.remove(QStringLiteral("signatures"));

    const QByteArray message = canonicalSignedBytes(signedObject);
    if (!verifySignatures(message, signatures, errorCode)) {
        return false;
    }

    return parseVerified(signedObject, out, errorCode);
}

bool UpdateManifestParser::parseVerified(const QJsonObject &object, UpdateManifest *out,
                                         QString *errorCode)
{
    if (out == nullptr) {
        if (errorCode) {
            *errorCode = QStringLiteral("update_manifest_malformed");
        }
        return false;
    }

    UpdateManifest manifest;
    manifest.disabled = object.value(QStringLiteral("disabled")).toBool(false);

    const QJsonValue schemaValue = object.value(QStringLiteral("schema"));
    if (schemaValue.isString()) {
        manifest.schema = schemaValue.toString();
    }
    else if (schemaValue.isDouble()) {
        manifest.schema = QString::number(static_cast<qint64>(schemaValue.toDouble()));
    }

    if (manifest.schema != QLatin1String("2")) {
        if (errorCode) {
            *errorCode = QStringLiteral("update_schema_unsupported");
        }
        return false;
    }

    if (manifest.disabled) {
        // A signed "disabled" manifest is a valid way to stop update offers
        // without inventing asset metadata.
        *out = manifest;
        if (errorCode) {
            errorCode->clear();
        }
        return true;
    }

    manifest.version = object.value(QStringLiteral("version")).toString();
    manifest.build = static_cast<int>(object.value(QStringLiteral("build")).toDouble(0));
    manifest.commitFull = object.value(QStringLiteral("commit_full")).toString();
    manifest.minSupportedBuild =
        static_cast<int>(object.value(QStringLiteral("min_supported_build")).toDouble(0));

    if (manifest.version.isEmpty() || manifest.build <= 0 ||
        manifest.commitFull.isEmpty() || manifest.minSupportedBuild < 0) {
        if (errorCode) {
            *errorCode = QStringLiteral("update_manifest_malformed");
        }
        return false;
    }

    if (manifest.build < manifest.minSupportedBuild) {
        if (errorCode) {
            *errorCode = QStringLiteral("update_manifest_invalid");
        }
        return false;
    }

    const QJsonValue assetsValue = object.value(QStringLiteral("assets"));
    if (!assetsValue.isObject()) {
        if (errorCode) {
            *errorCode = QStringLiteral("update_manifest_malformed");
        }
        return false;
    }

    const QJsonObject assets = assetsValue.toObject();
    for (auto it = assets.constBegin(); it != assets.constEnd(); ++it) {
        const QJsonObject entry = it.value().toObject();
        UpdateAsset asset;
        asset.url = entry.value(QStringLiteral("url")).toString();
        asset.size = static_cast<qint64>(entry.value(QStringLiteral("size")).toDouble(0));
        asset.sha256 = entry.value(QStringLiteral("sha256")).toString();
        if (!asset.isValid()) {
            if (errorCode) {
                *errorCode = QStringLiteral("update_manifest_invalid");
            }
            return false;
        }
        asset.sha256 = asset.sha256.toLower();
        manifest.assets.insert(it.key(), asset);
    }

    if (manifest.assets.isEmpty()) {
        if (errorCode) {
            *errorCode = QStringLiteral("update_manifest_invalid");
        }
        return false;
    }

    *out = manifest;
    if (errorCode) {
        errorCode->clear();
    }
    return true;
}

QString UpdateManifestParser::errorMessageFor(const QString &code)
{
    if (code == QLatin1String("update_verification_unavailable")) {
        return QStringLiteral("Обновления отключены: не настроен ключ проверки подписи.");
    }
    if (code == QLatin1String("update_key_unknown")) {
        return QStringLiteral("Обновление подписано неизвестным ключом и отклонено.");
    }
    if (code == QLatin1String("update_signature_invalid")) {
        return QStringLiteral("Подпись обновления неверна. Обновление отклонено.");
    }
    if (code == QLatin1String("update_signatures_missing")) {
        return QStringLiteral("Обновление не содержит обязательных подписей. Обновление отклонено.");
    }
    if (code == QLatin1String("update_schema_unsupported")) {
        return QStringLiteral("Формат обновления не поддерживается. Обновите вручную.");
    }
    if (code == QLatin1String("update_hash_mismatch")) {
        return QStringLiteral("Файл обновления повреждён. Обновление отменено.");
    }
    if (code == QLatin1String("update_size_mismatch")) {
        return QStringLiteral("Размер файла обновления не совпадает. Обновление отменено.");
    }
    return QStringLiteral("Не удалось проверить обновление. Обновление отменено.");
}
