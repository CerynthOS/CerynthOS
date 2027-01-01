#pragma once
#include <QDir>
#include <QElapsedTimer>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLocalSocket>
#include <stdexcept>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

namespace observer {
// Use the same absolute path for validation and Qt. Relative QLocalSocket names
// would otherwise resolve under the system temporary directory.
inline bool privateDirectory(const QString &directory) {
    const QFileInfo info(directory);
    struct stat st{};
    return !directory.isEmpty() && info.canonicalFilePath() == info.absoluteFilePath() &&
           ::lstat(QFile::encodeName(info.absoluteFilePath()).constData(), &st) == 0 && S_ISDIR(st.st_mode) &&
           st.st_uid == ::getuid() && (st.st_mode & 0077) == 0;
}
class ReadRejected final : public std::runtime_error {
  public:
    ReadRejected() : std::runtime_error("Service rejected this read operation") {}
};
inline QJsonValue request(const QElapsedTimer &cycle, const QString &directory, const QString &socketName,
                          const QJsonObject &operation) {
    if (cycle.elapsed() >= 3500)
        throw std::runtime_error("Refresh deadline exceeded");
    if (!privateDirectory(directory))
        throw std::runtime_error("Private service directory unavailable");
    const auto path = QFile::encodeName(QDir(directory).absoluteFilePath(socketName));
    struct stat metadata{};
    if (::lstat(path.constData(), &metadata) != 0 || !S_ISSOCK(metadata.st_mode) ||
        metadata.st_uid != ::getuid() || (metadata.st_mode & 0077) != 0)
        throw std::runtime_error("Private owner socket unavailable");
    QLocalSocket socket;
    socket.setReadBufferSize(4 * 1024 * 1024 + 1);
    socket.connectToServer(QString::fromLocal8Bit(path));
    if (!socket.waitForConnected(800))
        throw std::runtime_error("Service unavailable");
    struct ucred peer{};
    socklen_t size = sizeof(peer);
    if (::getsockopt(socket.socketDescriptor(), SOL_SOCKET, SO_PEERCRED, &peer, &size) != 0 ||
        size != sizeof(peer) || peer.uid != ::getuid())
        throw std::runtime_error("Service identity mismatch");
    const bool guard = socketName == "guard.sock";
    const auto frame =
        QJsonDocument(guard ? operation : QJsonObject{{"version", 1}, {"operation", operation}})
            .toJson(QJsonDocument::Compact) +
        '\n';
    if (socket.write(frame) != frame.size() || !socket.waitForBytesWritten(800))
        throw std::runtime_error("Service request failed");
    QByteArray bytes;
    QElapsedTimer deadline;
    deadline.start();
    while (!bytes.contains('\n')) {
        if (socket.bytesAvailable() == 0 && socket.state() == QLocalSocket::UnconnectedState)
            throw std::runtime_error("Service disconnected");
        if (cycle.elapsed() >= 3500 || deadline.elapsed() > 2500)
            throw std::runtime_error("Service response deadline exceeded");
        if (socket.bytesAvailable() == 0 && !socket.waitForReadyRead(250))
            continue;
        bytes += socket.read(qMin<qint64>(socket.bytesAvailable(), 4 * 1024 * 1024 + 1 - bytes.size()));
        if (bytes.size() > 4 * 1024 * 1024)
            throw std::runtime_error("Service response exceeds limit");
    }
    QJsonParseError error{};
    const auto envelope = QJsonDocument::fromJson(bytes.left(bytes.indexOf('\n')), &error).object();
    if (error.error == QJsonParseError::NoError && guard && !envelope.isEmpty())
        return envelope;
    if (error.error != QJsonParseError::NoError || envelope.value("version").toInt() != 1)
        throw std::runtime_error("Unsupported service response");
    const auto result = envelope.value("result").toObject();
    if (result.size() != 1 || !result.contains("Ok"))
        throw ReadRejected();
    return result.value("Ok");
}

} // namespace observer
