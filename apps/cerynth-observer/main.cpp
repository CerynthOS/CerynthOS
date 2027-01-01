#include "approvals.h"
#include "controller.h"
#include "monitor.h"
#include "projection.h"
#include "transport.h"
#include <QBuffer>
#include <QCommandLineParser>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusPendingCall>
#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QHash>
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

// Desktop notification through the freedesktop service; silently skipped
// when no session bus or notification daemon is present.
static void notify(const QString &summary, const QString &body) {
    auto bus = QDBusConnection::sessionBus();
    if (!bus.isConnected())
        return;
    auto message =
        QDBusMessage::createMethodCall("org.freedesktop.Notifications", "/org/freedesktop/Notifications",
                                       "org.freedesktop.Notifications", "Notify");
    message << QStringLiteral("Cerynth") << 0u << QStringLiteral("security-medium") << summary << body
            << QStringList{} << QVariantMap{{"urgency", QVariant::fromValue<uchar>(1)}} << 10000;
    bus.asyncCall(message);
}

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
    parser.addOption(
        {"control", "Enable session launch, stop, cleanup and the agent terminal through agentd"});
    parser.addOption({"no-notifications", "Do not show desktop notifications for new approval requests"});
    parser.process(app);
    const bool exporting =
        parser.isSet("capture") || parser.isSet("snapshot-json") || parser.isSet("frame-metrics");
    if ((exporting && (!parser.isSet("exit-after-ms") || parser.isSet("guard-directory") ||
                       parser.isSet("prototype") || parser.isSet("control"))) ||
        (parser.isSet("control") && parser.isSet("prototype")) ||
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
    Controller controller(parser.value("agent-directory"));
    QQmlApplicationEngine engine;
    QVariantMap properties{{"backend", QVariant::fromValue(&monitor)}};
    QTimer guardTimer;
    if (parser.isSet("guard-directory")) {
        properties["guard"] = QVariant::fromValue(&guard);
        // Keep pending requests, grants and pauses current on every page.
        guardTimer.setInterval(5000);
        QObject::connect(&guardTimer, &QTimer::timeout, &guard, &Approvals::refresh);
        guardTimer.start();
        QTimer::singleShot(0, &guard, &Approvals::refresh);
        if (!parser.isSet("no-notifications") && QGuiApplication::platformName() != "offscreen")
            QObject::connect(&guard, &Approvals::arrived, &app,
                             [](const QString &action, const QString &risk) {
                                 notify("Approval needed", action + "  ·  " + risk + " risk");
                             });
    }
    // Tell the person when a session they could see fails, once per session.
    QHash<QString, QString> lastState;
    if (!parser.isSet("no-notifications") && !exporting && QGuiApplication::platformName() != "offscreen")
        QObject::connect(&monitor, &Monitor::changed, &app, [&monitor, &lastState] {
            const auto data = monitor.data();
            if (data.value("stale").toBool())
                return;
            QHash<QString, QString> now;
            for (const auto &value : data.value("sessions").toList()) {
                const auto session = value.toMap();
                const auto id = session.value("id").toString();
                const auto state = session.value("state").toString();
                now.insert(id, state);
                if (state == "failed" && lastState.contains(id) && lastState.value(id) != "failed")
                    notify("Agent session failed", session.value("spec").toMap().value("name").toString());
            }
            lastState = now;
        });
    if (parser.isSet("control")) {
        properties["controller"] = QVariant::fromValue(&controller);
        QObject::connect(&controller, &Controller::launched, &monitor, [&monitor](const QString &session) {
            monitor.setSelectedSession(session);
            monitor.refresh();
        });
    }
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
