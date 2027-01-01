#include "approvals.h"
#include "monitor.h"
#include "projection.h"
#include "transport.h"
#include <QBuffer>
#include <QCommandLineParser>
#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QTemporaryFile>
#include <sys/stat.h>
#include <unistd.h>

// Private atomic exports only. Avoid following existing symlinks or opening special files.
static bool savePrivate(const QString &path, const QByteArray &bytes) {
    const QFileInfo info(path);
    if (path.isEmpty() || !observer::privateDirectory(info.absolutePath()))
        return false;
    // Publish only the completed inode. link() fails atomically for any existing
    // destination, including symlinks, and never opens it for writing.
    QTemporaryFile file(info.absolutePath() + "/.observer-XXXXXX");
    return file.open() && file.setPermissions(QFile::ReadOwner | QFile::WriteOwner) &&
           file.write(bytes) == bytes.size() && file.flush() &&
           ::link(QFile::encodeName(file.fileName()).constData(),
                  QFile::encodeName(info.absoluteFilePath()).constData()) == 0;
}

int main(int argc, char **argv) {
    ::umask(0077);
    QQuickStyle::setStyle("Basic");
    QGuiApplication app(argc, argv);
    app.setApplicationName("Cerynth Observer");
    QCommandLineParser parser;
    parser.addHelpOption();
    // Match agentd and inferenced when their state directories are relocated.
    const QString state = qEnvironmentVariable("XDG_STATE_HOME", QDir::homePath() + "/.local/state");
    parser.addOption({"agent-directory", "Private owner agent state/socket directory", "path",
                      qEnvironmentVariable("CERYNTH_AGENT_DIR", state + "/cerynth/agentd")});
    parser.addOption({"inference-directory", "Private owner inference state/socket directory", "path",
                      qEnvironmentVariable("CERYNTH_INFERENCE_DIR", state + "/cerynth/inferenced")});
    parser.addOption({"capture", "Save a local fixture screenshot after refresh", "path"});
    parser.addOption({"select-session", "Initially selected session UUID", "uuid"});
    parser.addOption({"snapshot-json", "Export a private fixture snapshot to a new file", "path"});
    parser.addOption({"frame-metrics", "Measure rendered frame intervals during a bounded fixture", "path"});
    parser.addOption({"exit-after-ms", "Bounded demo/test duration", "milliseconds"});
    parser.addOption(
        {"prototype", "Open the interactive synthetic session preview without connecting to services"});
    parser.addOption(
        {"guard-directory", "Enable one-time decisions on the private Guard control socket", "path"});
    parser.addOption(
        {"compare-session", "Second session UUID for comparison with the selected session", "uuid"});
    parser.process(app);
    const bool exporting =
        parser.isSet("capture") || parser.isSet("snapshot-json") || parser.isSet("frame-metrics");
    if ((exporting &&
         (!parser.isSet("exit-after-ms") || parser.isSet("guard-directory") || parser.isSet("prototype"))) ||
        (parser.isSet("guard-directory") &&
         (parser.isSet("prototype") || parser.value("guard-directory").isEmpty())) ||
        (parser.isSet("select-session") && !observer::validId(parser.value("select-session"))) ||
        (parser.isSet("compare-session") &&
         (!parser.isSet("select-session") || !observer::validId(parser.value("compare-session")) ||
          parser.value("compare-session") == parser.value("select-session"))))
        return 2;
    if (parser.isSet("prototype")) {
        QQmlApplicationEngine preview;
        preview.loadFromModule("Cerynth.Observer", "Prototype");
        if (preview.rootObjects().isEmpty())
            return 1;
        if (parser.isSet("exit-after-ms")) {
            bool ok = false;
            const int ms = parser.value("exit-after-ms").toInt(&ok);
            if (!ok || ms < 1000 || ms > 60000)
                return 2;
            QTimer::singleShot(ms, &app, &QCoreApplication::quit);
        }
        return app.exec();
    }
    Monitor monitor(parser.value("agent-directory"), parser.value("inference-directory"));
    if (parser.isSet("select-session"))
        monitor.setSelectedSession(parser.value("select-session"));
    if (parser.isSet("compare-session"))
        monitor.setPeerSession(parser.value("compare-session"));
    Approvals guard(parser.value("agent-directory"), parser.value("guard-directory"));
    QQmlApplicationEngine engine;
    QVariantMap properties{{"backend", QVariant::fromValue(&monitor)}};
    if (parser.isSet("guard-directory"))
        properties["guard"] = QVariant::fromValue(&guard);
    engine.setInitialProperties(properties);
    engine.loadFromModule("Cerynth.Observer", "Main");
    if (engine.rootObjects().isEmpty())
        return 1;
    QTimer frameTimer;
    QElapsedTimer elapsed;
    QJsonArray intervals;
    int frameCount = 0;
    qint64 lastFrame = 0;
    if (parser.isSet("frame-metrics")) {
        auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().first());
        if (!window)
            return 2;
        elapsed.start();
        frameTimer.setInterval(16);
        frameTimer.setTimerType(Qt::PreciseTimer);
        QObject::connect(&frameTimer, &QTimer::timeout, window, &QQuickWindow::update);
        QObject::connect(window, &QQuickWindow::frameSwapped, &app, [&] {
            const qint64 now = elapsed.nsecsElapsed();
            if (lastFrame)
                intervals.append(double(now - lastFrame) / 1000000.0);
            lastFrame = now;
            ++frameCount;
        });
        frameTimer.start();
    }
    if (parser.isSet("exit-after-ms")) {
        bool ok = false;
        const int duration = parser.value("exit-after-ms").toInt(&ok);
        if (!ok || duration < 1000 || duration > 60000)
            return 2;
        QTimer::singleShot(duration, &app, [&] {
            if (parser.isSet("frame-metrics")) {
                frameTimer.stop();
                const auto metrics =
                    QJsonDocument(QJsonObject{{"frames", frameCount},
                                              {"elapsed_ms", double(elapsed.nsecsElapsed()) / 1000000.0},
                                              {"frame_intervals_ms", intervals},
                                              {"synthetic_repaint_timer", true},
                                              {"platform", QGuiApplication::platformName()}})
                        .toJson();
                if (!savePrivate(parser.value("frame-metrics"), metrics)) {
                    app.exit(3);
                    return;
                }
            }
            if (parser.isSet("snapshot-json")) {
                if (!savePrivate(parser.value("snapshot-json"),
                                 QJsonDocument::fromVariant(monitor.data()).toJson())) {
                    app.exit(3);
                    return;
                }
            }
            if (parser.isSet("capture")) {
                auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().first());
                QBuffer buffer;
                if (!window || !buffer.open(QIODevice::WriteOnly) ||
                    !window->grabWindow().save(&buffer, "PNG") ||
                    !savePrivate(parser.value("capture"), buffer.data())) {
                    app.exit(4);
                    return;
                }
            }
            app.quit();
        });
    }
    return app.exec();
}
