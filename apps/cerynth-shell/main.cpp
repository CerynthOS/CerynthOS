// Cerynth shell: the CerynthOS desktop. As a Wayland compositor it hosts real
// applications next to the built-in agent apps; with --preview it opens as a
// window on the current desktop without hosting clients.
#include "approvals.h"
#include "controller.h"
#include "monitor.h"
#include "native.h"
#include <QBuffer>
#include <QCommandLineParser>
#include <QDir>
#include <QFile>
#include <QFontDatabase>
#include <QGuiApplication>
#include <QIcon>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QTimer>
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

namespace {
// First free "cerynth-N" socket name in the runtime directory.
QString freeSocket() {
    const QString runtime = qEnvironmentVariable("XDG_RUNTIME_DIR");
    for (int n = 0; n < 32; ++n) {
        const auto name = QStringLiteral("cerynth-%1").arg(n);
        const auto lock = QFile::encodeName(runtime + "/" + name + ".lock");
        if (!QFile::exists(runtime + "/" + name + ".lock"))
            return name;
        // A lock nobody holds is left over from a compositor that exited;
        // libwayland replaces such sockets itself.
        const int fd = ::open(lock.constData(), O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
            const bool stale = ::flock(fd, LOCK_EX | LOCK_NB) == 0;
            ::close(fd);
            if (stale)
                return name;
        }
    }
    return QStringLiteral("cerynth-x");
}

QString guardDirectory(const QString &explicitDir) {
    QStringList candidates{explicitDir, qEnvironmentVariable("CERYNTH_GUARD_DIR"),
                           qEnvironmentVariable("XDG_RUNTIME_DIR") + "/cerynth-guard", "/run/cerynth-guard"};
    for (const auto &dir : candidates) {
        if (dir.isEmpty())
            continue;
        struct stat st{};
        const auto path = QFile::encodeName(dir + "/guard.sock");
        if (::lstat(path.constData(), &st) == 0 && S_ISSOCK(st.st_mode) && st.st_uid == ::getuid())
            return dir;
    }
    return {};
}
} // namespace

int main(int argc, char **argv) {
    ::umask(0077);
    QQuickStyle::setStyle("Basic");
    QGuiApplication app(argc, argv);
    app.setApplicationName("Cerynth");
    app.setOrganizationName("CerynthOS");
    app.setDesktopFileName("io.cerynth.Shell");

    QCommandLineParser parser;
    parser.setApplicationDescription("The CerynthOS desktop");
    parser.addHelpOption();
    const QString state = qEnvironmentVariable("XDG_STATE_HOME", QDir::homePath() + "/.local/state");
    parser.addOption({"preview", "Open as a window on the current desktop; do not host applications"});
    parser.addOption({"demo", "Show synthetic agents, approvals and models (no services)"});
    parser.addOption({"fullscreen", "Fill the screen (nested compositor or preview)"});
    parser.addOption({"agent-directory", "agentd state/socket directory", "path",
                      qEnvironmentVariable("CERYNTH_AGENT_DIR", state + "/cerynth/agentd")});
    parser.addOption({"inference-directory", "inferenced state/socket directory", "path",
                      qEnvironmentVariable("CERYNTH_INFERENCE_DIR", state + "/cerynth/inferenced")});
    parser.addOption({"guard-directory", "Guard control socket directory (found automatically)", "path"});
    parser.addOption(
        {"tour", "With --demo: comma-separated windows and overlays to open (screenshots)", "steps"});
    parser.addOption({"exit-after-ms", "Quit after this many milliseconds (tests)", "ms"});
    parser.addOption(
        {"screenshot", "With --demo --preview and --exit-after-ms: save a PNG before quitting", "path"});
    parser.process(app);

    for (const auto *font : {":/fonts/SchibstedGrotesk.ttf", ":/fonts/SchibstedGrotesk-Italic.ttf",
                             ":/fonts/InstrumentSerif-Regular.ttf", ":/fonts/InstrumentSerif-Italic.ttf"})
        QFontDatabase::addApplicationFont(QString::fromLatin1(font));
    QGuiApplication::setFont(QFont("Schibsted Grotesk", 11));
    // Without a desktop platform theme (eglfs, offscreen) Qt knows no icon folders.
    QStringList iconPaths{QDir::homePath() + "/.local/share/icons", QDir::homePath() + "/.icons"};
    for (const auto &dir : qEnvironmentVariable("XDG_DATA_DIRS", "/usr/local/share:/usr/share").split(':'))
        if (!dir.isEmpty())
            iconPaths.append(dir + "/icons");
    for (const auto &path : QIcon::themeSearchPaths())
        if (!iconPaths.contains(path))
            iconPaths.append(path);
    QIcon::setThemeSearchPaths(iconPaths);
    QIcon::setFallbackThemeName("hicolor");
    QIcon::setFallbackSearchPaths({"/usr/share/pixmaps"});
    if (QIcon::themeName().isEmpty() || QIcon::themeName() == "hicolor")
        for (const auto *theme : {"Papirus-Dark", "breeze-dark", "Adwaita"})
            if (QDir(QStringLiteral("/usr/share/icons/") + theme).exists()) {
                QIcon::setThemeName(theme);
                break;
            }

#ifdef CERYNTH_COMPOSITOR
    const bool compositor = !parser.isSet("preview");
#else
    const bool compositor = false;
#endif
    const bool demo = parser.isSet("demo");
    const auto agentDir = parser.value("agent-directory");
    const auto guardDir = demo ? QString() : guardDirectory(parser.value("guard-directory"));

    Monitor monitor(demo ? QString() : agentDir, demo ? QString() : parser.value("inference-directory"));
    Approvals approvals(agentDir, guardDir);
    Controller controller(agentDir);
    SystemStatus system;
    AppModel apps;
    AppLauncher launcher;
    Authenticator auth;
    KeyGrabber keys;
    Power power;
    QTimer guardTimer;
    if (!guardDir.isEmpty()) {
        QObject::connect(&guardTimer, &QTimer::timeout, &approvals, &Approvals::refresh);
        guardTimer.start(4000);
        QTimer::singleShot(0, &approvals, &Approvals::refresh);
    }

    Native native;
    native.monitor = &monitor;
    native.guard = guardDir.isEmpty() ? nullptr : &approvals;
    native.controller = &controller;
    native.system = &system;
    native.apps = &apps;
    native.launcher = &launcher;
    native.auth = &auth;
    native.keys = &keys;
    native.power = &power;
    native.compositor = compositor;
    native.demo = demo;
    native.socketName = compositor ? freeSocket() : QString();
    if (demo)
        native.tour = parser.value("tour").split(',', Qt::SkipEmptyParts);
    qmlRegisterSingletonInstance("Cerynth.Native", 1, 0, "Native", &native);

    QQmlApplicationEngine engine;
    engine.addImageProvider("icon", new IconProvider);
    engine.addImageProvider("terrain", new TerrainProvider);
    engine.addImageProvider("glyph", new GlyphProvider);
    QVariantMap properties{{"fullscreen", parser.isSet("fullscreen")}};
    engine.setInitialProperties(properties);
    engine.loadFromModule("Cerynth.Shell", compositor ? "Shell" : "Preview");
    if (engine.rootObjects().isEmpty())
        return 1;
    if (compositor) {
        launcher.setWaylandDisplay(native.socketName);
        qInfo("Cerynth compositor listening on socket=%s", qPrintable(native.socketName));
    }

    if (parser.isSet("exit-after-ms")) {
        bool ok = false;
        const int ms = parser.value("exit-after-ms").toInt(&ok);
        if (!ok || ms < 500 || ms > 120000)
            return 2;
        const auto shot = parser.value("screenshot");
        if (!shot.isEmpty() && !demo)
            return 2; // never capture real agent data
        QTimer::singleShot(ms, &app, [&, shot] {
            if (!shot.isEmpty()) {
                QQuickWindow *window = qobject_cast<QQuickWindow *>(engine.rootObjects().first());
                if (!window)
                    window = engine.rootObjects().first()->findChild<QQuickWindow *>();
                if (!window || !window->grabWindow().save(shot, "PNG")) {
                    app.exit(4);
                    return;
                }
            }
            app.quit();
        });
    }
    return app.exec();
}
