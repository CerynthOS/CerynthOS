#include "native.h"
#include <QCoreApplication>
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusPendingCall>
#include <QDir>
#include <QDirIterator>
#include <QFile>
#include <QGuiApplication>
#include <QIcon>
#include <QKeyEvent>
#include <QKeySequence>
#include <QPainter>
#include <QProcess>
#include <QStandardPaths>
#include <QSvgRenderer>
#include <QSysInfo>
#include <QThread>
#include <QWindow>
#include <QtConcurrent>
#include <cmath>
#include <pwd.h>
#include <security/pam_appl.h>
#include <unistd.h>

namespace {
QString readFirstLine(const QString &path) {
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly))
        return {};
    return QString::fromUtf8(f.readLine()).trimmed();
}

// Desktop-entry Exec splitting: double quotes with backslash escapes, no
// expansion. Field codes are removed as the specification requires.
QStringList execWords(const QString &exec) {
    QStringList out;
    QString word;
    bool quoted = false, inWord = false;
    for (qsizetype i = 0; i < exec.size(); ++i) {
        const QChar c = exec.at(i);
        if (quoted) {
            if (c == u'"')
                quoted = false;
            else if (c == u'\\' && i + 1 < exec.size())
                word += exec.at(++i);
            else
                word += c;
        } else if (c == u'"') {
            quoted = inWord = true;
        } else if (c.isSpace()) {
            if (inWord)
                out.append(word);
            word.clear();
            inWord = false;
        } else {
            word += c;
            inWord = true;
        }
    }
    if (inWord)
        out.append(word);
    QStringList result;
    for (auto w : out) {
        static const QRegularExpression code(R"(%[fFuUdDnNickvm])");
        if (code.match(w).hasMatch() && w.size() == 2)
            continue;
        w.remove(code);
        w.replace("%%", "%");
        if (!w.isEmpty())
            result.append(w);
    }
    return result;
}
} // namespace

// ---- SystemStatus ----------------------------------------------------------

SystemStatus::SystemStatus(QObject *parent) : QObject(parent) {
    if (const passwd *pw = ::getpwuid(::getuid())) {
        m_user = QString::fromLocal8Bit(pw->pw_name);
        m_fullName = QString::fromLocal8Bit(pw->pw_gecos).section(',', 0, 0).trimmed();
    }
    if (m_fullName.isEmpty())
        m_fullName = m_user;
    m_host = QSysInfo::machineHostName();
    m_kernel = QSysInfo::kernelVersion();
    connect(&m_timer, &QTimer::timeout, this, &SystemStatus::sample);
    m_timer.start(2000);
    sample();
}

void SystemStatus::sample() {
    const auto cpu = readFirstLine("/proc/stat").split(' ', Qt::SkipEmptyParts);
    if (cpu.size() > 5 && cpu.first() == "cpu") {
        quint64 total = 0;
        for (int i = 1; i < cpu.size(); ++i)
            total += cpu.at(i).toULongLong();
        const quint64 idle = cpu.at(4).toULongLong() + (cpu.size() > 5 ? cpu.at(5).toULongLong() : 0);
        if (m_total && total > m_total)
            m_cpu = 1.0 - double(idle - m_idle) / double(total - m_total);
        m_total = total;
        m_idle = idle;
    }
    m_history.append(m_cpu);
    while (m_history.size() > 30)
        m_history.removeFirst();
    QFile meminfo("/proc/meminfo");
    if (meminfo.open(QIODevice::ReadOnly)) {
        qint64 total = 0, available = 0;
        for (const auto &line : QString::fromUtf8(meminfo.readAll()).split('\n')) {
            const auto parts = line.split(' ', Qt::SkipEmptyParts);
            if (parts.size() >= 2 && parts[0] == "MemTotal:")
                total = parts[1].toLongLong() * 1024;
            else if (parts.size() >= 2 && parts[0] == "MemAvailable:")
                available = parts[1].toLongLong() * 1024;
        }
        m_memoryTotal = total;
        m_memory = total ? 1.0 - double(available) / double(total) : 0;
    }
    m_battery = -1;
    for (const auto &entry : QDir("/sys/class/power_supply").entryList({"BAT*"}, QDir::Dirs | QDir::System)) {
        bool ok = false;
        const int value = readFirstLine("/sys/class/power_supply/" + entry + "/capacity").toInt(&ok);
        if (ok) {
            m_battery = value;
            const auto status = readFirstLine("/sys/class/power_supply/" + entry + "/status");
            m_charging = status == "Charging" || status == "Full";
            break;
        }
    }
    m_network = "Offline";
    for (const auto &iface :
         QDir("/sys/class/net").entryList(QDir::Dirs | QDir::System | QDir::NoDotAndDotDot)) {
        if (iface == "lo" || iface.startsWith("docker") || iface.startsWith("veth") ||
            iface.startsWith("virbr"))
            continue;
        if (readFirstLine("/sys/class/net/" + iface + "/operstate") == "up") {
            m_network = QDir("/sys/class/net/" + iface + "/wireless").exists() ? "Wi-Fi" : "Wired";
            if (m_network == "Wi-Fi")
                break;
        }
    }
    emit changed();
}

// ---- AppModel --------------------------------------------------------------

AppModel::AppModel(QObject *parent) : QAbstractListModel(parent) { reload(); }

int AppModel::rowCount(const QModelIndex &parent) const { return parent.isValid() ? 0 : int(m_apps.size()); }

QHash<int, QByteArray> AppModel::roleNames() const {
    return {{IdRole, "appId"},  {NameRole, "name"},         {CommentRole, "comment"},      {IconRole, "icon"},
            {ExecRole, "exec"}, {KeywordsRole, "keywords"}, {CategoriesRole, "categories"}};
}

QVariant AppModel::data(const QModelIndex &index, int role) const {
    if (!index.isValid() || index.row() >= m_apps.size())
        return {};
    const auto &app = m_apps.at(index.row());
    switch (role) {
    case IdRole:
        return app.value("appId");
    case NameRole:
        return app.value("name");
    case CommentRole:
        return app.value("comment");
    case IconRole:
        return app.value("icon");
    case ExecRole:
        return app.value("exec");
    case KeywordsRole:
        return app.value("keywords");
    case CategoriesRole:
        return app.value("categories");
    }
    return {};
}

void AppModel::reload() {
    beginResetModel();
    m_apps.clear();
    QSet<QString> seen;
    const auto dirs = QStandardPaths::locateAll(QStandardPaths::GenericDataLocation, "applications",
                                                QStandardPaths::LocateDirectory);
    for (const auto &dir : dirs) {
        QDirIterator it(dir, {"*.desktop"}, QDir::Files, QDirIterator::Subdirectories);
        while (it.hasNext()) {
            const auto path = it.next();
            auto id = QDir(dir).relativeFilePath(path);
            id.chop(8);
            id.replace('/', '-');
            if (seen.contains(id))
                continue;
            seen.insert(id); // earlier directories take precedence, even when hidden
            QFile file(path);
            if (!file.open(QIODevice::ReadOnly) || file.size() > 256 * 1024)
                continue;
            QVariantMap entry{{"appId", id}};
            bool inMain = false;
            for (const auto &raw : QString::fromUtf8(file.readAll()).split('\n')) {
                const auto line = raw.trimmed();
                if (line.startsWith('[')) {
                    inMain = line == "[Desktop Entry]";
                    continue;
                }
                if (!inMain || line.startsWith('#'))
                    continue;
                const auto eq = line.indexOf('=');
                if (eq <= 0)
                    continue;
                const auto key = line.left(eq).trimmed();
                const auto value = line.mid(eq + 1).trimmed();
                static const QStringList keys{"Name",       "GenericName", "Comment",   "Icon",   "Exec",
                                              "TryExec",    "Type",        "NoDisplay", "Hidden", "Keywords",
                                              "Categories", "Terminal",    "OnlyShowIn"};
                if (keys.contains(key) && !entry.contains(key))
                    entry.insert(key, value);
            }
            if (entry.value("Type") != "Application" || entry.value("NoDisplay") == "true" ||
                entry.value("Hidden") == "true" || entry.value("Terminal") == "true" ||
                entry.value("Exec").toString().isEmpty())
                continue;
            const auto onlyShow = entry.value("OnlyShowIn").toString();
            if (!onlyShow.isEmpty() && !onlyShow.contains("KDE") && !onlyShow.contains("Cerynth"))
                continue;
            const auto tryExec = entry.value("TryExec").toString();
            if (!tryExec.isEmpty() && QStandardPaths::findExecutable(tryExec).isEmpty() &&
                !QFile::exists(tryExec))
                continue;
            m_apps.append(QVariantMap{{"appId", id},
                                      {"name", entry.value("Name")},
                                      {"comment", entry.value("Comment", entry.value("GenericName"))},
                                      {"icon", entry.value("Icon")},
                                      {"exec", entry.value("Exec")},
                                      {"keywords", entry.value("Keywords").toString() + ";" +
                                                       entry.value("GenericName").toString()},
                                      {"categories", entry.value("Categories")}});
        }
    }
    std::sort(m_apps.begin(), m_apps.end(), [](const QVariantMap &a, const QVariantMap &b) {
        return a.value("name").toString().localeAwareCompare(b.value("name").toString()) < 0;
    });
    endResetModel();
    emit countChanged();
}

QVariantList AppModel::search(const QString &query, int limit) const {
    const auto words = query.toLower().split(' ', Qt::SkipEmptyParts);
    QVariantList hits, later;
    for (const auto &app : m_apps) {
        const auto name = app.value("name").toString().toLower();
        const auto hay = name + " " + app.value("comment").toString().toLower() + " " +
                         app.value("keywords").toString().toLower() + " " +
                         app.value("appId").toString().toLower();
        if (!std::all_of(words.begin(), words.end(), [&](const QString &w) { return hay.contains(w); }))
            continue;
        // Name matches first, then the rest.
        (words.isEmpty() || name.startsWith(words.first()) ? hits : later).append(app);
    }
    hits.append(later);
    return hits.mid(0, limit);
}

QVariantMap AppModel::first(const QStringList &ids) const {
    for (const auto &id : ids)
        for (const auto &app : m_apps)
            if (app.value("appId").toString().compare(id, Qt::CaseInsensitive) == 0)
                return app;
    return {};
}

QVariantMap AppModel::find(const QString &id) const { return first({id}); }

// ---- AppLauncher -----------------------------------------------------------

AppLauncher::AppLauncher(QObject *parent) : QObject(parent) {}

void AppLauncher::setWaylandDisplay(const QString &display) {
    if (display == m_display)
        return;
    m_display = display;
    emit changed();
}

bool AppLauncher::launch(const QString &exec) { return launchCommand(execWords(exec)); }

bool AppLauncher::launchCommand(const QStringList &argv) {
    if (argv.isEmpty()) {
        emit failed("Nothing to start");
        return false;
    }
    QProcess process;
    process.setProgram(argv.first());
    process.setArguments(argv.mid(1));
    process.setWorkingDirectory(QDir::homePath());
    auto env = QProcessEnvironment::systemEnvironment();
    if (!m_display.isEmpty()) {
        // Clients of this compositor: Wayland only, never the host's X server.
        env.insert("WAYLAND_DISPLAY", m_display);
        env.insert("XDG_SESSION_TYPE", "wayland");
        env.insert("XDG_CURRENT_DESKTOP", "Cerynth:KDE");
        env.insert("QT_QPA_PLATFORM", "wayland");
        env.insert("GDK_BACKEND", "wayland");
        env.insert("SDL_VIDEODRIVER", "wayland");
        env.insert("MOZ_ENABLE_WAYLAND", "1");
        env.insert("ELECTRON_OZONE_PLATFORM_HINT", "wayland");
        env.remove("DISPLAY");
    }
    process.setProcessEnvironment(env);
    process.setStandardOutputFile(QProcess::nullDevice());
    process.setStandardErrorFile(QProcess::nullDevice());
    if (!process.startDetached()) {
        emit failed("Could not start " + QFileInfo(argv.first()).fileName());
        return false;
    }
    return true;
}

// ---- Authenticator ---------------------------------------------------------

namespace {
struct Secret {
    QByteArray password;
};

int converse(int count, const pam_message **messages, pam_response **responses, void *data) {
    auto *secret = static_cast<Secret *>(data);
    auto *replies = static_cast<pam_response *>(calloc(size_t(count), sizeof(pam_response)));
    if (!replies)
        return PAM_BUF_ERR;
    for (int i = 0; i < count; ++i) {
        if (messages[i]->msg_style == PAM_PROMPT_ECHO_OFF || messages[i]->msg_style == PAM_PROMPT_ECHO_ON)
            replies[i].resp = strdup(secret->password.constData());
    }
    *responses = replies;
    return PAM_SUCCESS;
}

QString authenticate(QString service, QString user, QByteArray password) {
    Secret secret{password};
    pam_conv conversation{converse, &secret};
    pam_handle_t *handle = nullptr;
    int status = pam_start(service.toUtf8().constData(), user.toUtf8().constData(), &conversation, &handle);
    if (status == PAM_SUCCESS)
        status = pam_authenticate(handle, 0);
    if (status == PAM_SUCCESS)
        status = pam_acct_mgmt(handle, 0);
    const QString message =
        status == PAM_SUCCESS ? QString() : QString::fromUtf8(pam_strerror(handle, status));
    if (handle)
        pam_end(handle, status);
    secret.password.fill('\0');
    if (!message.isEmpty())
        QThread::msleep(1200); // slow down guessing
    return message;
}
} // namespace

Authenticator::Authenticator(QObject *parent) : QObject(parent) {
    for (const auto &candidate : {"cerynth-shell", "vlock", "login"})
        if (QFile::exists(QStringLiteral("/etc/pam.d/") + candidate)) {
            m_service = candidate;
            break;
        }
    connect(&m_task, &QFutureWatcher<QString>::finished, this, [this] {
        m_busy = false;
        emit changed();
        const auto message = m_task.result();
        if (message.isEmpty())
            emit succeeded();
        else
            emit rejected(message);
    });
}

void Authenticator::check(const QString &password) {
    if (m_busy)
        return;
    if (m_service.isEmpty()) {
        emit rejected("No PAM service for unlocking");
        return;
    }
    m_busy = true;
    emit changed();
    const passwd *pw = ::getpwuid(::getuid());
    const QString user = pw ? QString::fromLocal8Bit(pw->pw_name) : QString();
    m_task.setFuture(QtConcurrent::run(authenticate, m_service, user, password.toUtf8()));
}

// ---- KeyGrabber ------------------------------------------------------------

KeyGrabber::KeyGrabber(QObject *parent) : QObject(parent) { qApp->installEventFilter(this); }

bool KeyGrabber::eventFilter(QObject *watched, QEvent *event) {
    // Only the window-level delivery; items receive the same event again.
    if (!qobject_cast<QWindow *>(watched))
        return false;
    if (event->type() != QEvent::KeyPress && event->type() != QEvent::KeyRelease)
        return false;
    auto *key = static_cast<QKeyEvent *>(event);
    const int code = key->key();
    const auto mods = key->modifiers();
    const bool isMeta = code == Qt::Key_Meta || code == Qt::Key_Super_L || code == Qt::Key_Super_R;
    if (event->type() == QEvent::KeyRelease) {
        if (isMeta && m_metaAlone && !key->isAutoRepeat()) {
            m_metaAlone = false;
            emit shortcut("Meta");
            return true;
        }
        if (code == Qt::Key_Alt)
            emit altReleased();
        return false;
    }
    if (isMeta) {
        m_metaAlone = true;
        return false;
    }
    m_metaAlone = false;
    if ((mods & Qt::AltModifier) && (code == Qt::Key_Tab || code == Qt::Key_Backtab) &&
        !(mods & Qt::ControlModifier)) {
        emit shortcut((mods & Qt::ShiftModifier) || code == Qt::Key_Backtab ? "Alt+Shift+Tab" : "Alt+Tab");
        return true;
    }
    const bool meta = mods & Qt::MetaModifier;
    const bool ctrlAlt = (mods & Qt::ControlModifier) && (mods & Qt::AltModifier);
    if (!meta && !ctrlAlt)
        return false;
    if (code == Qt::Key_Control || code == Qt::Key_Alt || code == Qt::Key_Shift)
        return false;
    QString name;
    if (code >= Qt::Key_0 && code <= Qt::Key_9)
        name = QString::number(code - Qt::Key_0);
    else if (code == Qt::Key_Space)
        name = "Space";
    else
        name = QKeySequence(code).toString();
    emit shortcut(QStringLiteral("Meta+") + ((mods & Qt::ShiftModifier) ? "Shift+" : "") + name);
    return true;
}

// ---- Power -----------------------------------------------------------------

namespace {
void logind(const QString &method, bool withFlag = true) {
    auto msg = QDBusMessage::createMethodCall("org.freedesktop.login1", "/org/freedesktop/login1",
                                              "org.freedesktop.login1.Manager", method);
    if (withFlag)
        msg << true; // interactive: polkit may ask
    QDBusConnection::systemBus().asyncCall(msg);
}
} // namespace

void Power::powerOff() { logind("PowerOff"); }
void Power::reboot() { logind("Reboot"); }
void Power::suspend() { logind("Suspend"); }
void Power::logOut() { QCoreApplication::quit(); }

// ---- IconProvider ----------------------------------------------------------

QPixmap IconProvider::requestPixmap(const QString &id, QSize *size, const QSize &requested) {
    const int edge = requested.isValid() && requested.width() > 0 ? requested.width() : 64;
    QIcon icon = QFileInfo(id).isAbsolute() ? QIcon(id) : QIcon::fromTheme(id);
    if (icon.isNull())
        icon = QIcon::fromTheme("application-x-executable");
    const auto pixmap = icon.pixmap(QSize(edge, edge));
    if (size)
        *size = pixmap.size();
    return pixmap;
}

// ---- TerrainProvider -------------------------------------------------------

namespace {
double hashf(double x, double y) {
    const double s = std::sin(x * 127.1 + y * 311.7) * 43758.5453;
    return s - std::floor(s);
}
double noisef(double x, double y) {
    const double ix = std::floor(x), iy = std::floor(y), fx = x - ix, fy = y - iy;
    const double ux = fx * fx * (3 - 2 * fx), uy = fy * fy * (3 - 2 * fy);
    const double a = hashf(ix, iy), b = hashf(ix + 1, iy), c = hashf(ix, iy + 1), d = hashf(ix + 1, iy + 1);
    return (a + (b - a) * ux) * (1 - uy) + (c + (d - c) * ux) * uy;
}
double fbmf(double x, double y) {
    double v = 0, a = 0.5;
    for (int i = 0; i < 4; ++i) {
        v += a * noisef(x, y);
        x = x * 2.03 + 17;
        y = y * 2.03 + 9;
        a *= 0.5;
    }
    return v;
}
} // namespace

QImage TerrainProvider::requestImage(const QString &id, QSize *size, const QSize &requested) {
    const auto parts = id.section('/', 0, 0).split('x');
    int w = parts.value(0).toInt(), h = parts.value(1).toInt();
    if (requested.isValid() && requested.width() > 0) {
        w = requested.width();
        h = requested.height();
    }
    w = std::clamp(w, 16, 3840);
    h = std::clamp(h, 16, 2160);
    bool ok = false;
    double density = id.section('/', 1, 1).toDouble(&ok);
    density = ok ? std::clamp(density, 6.0, 40.0) : 18.0;
    const double aspect = double(w) / h;
    std::vector<double> field(size_t(w) * h);
    for (int y = 0; y < h; ++y)
        for (int x = 0; x < w; ++x) {
            const double px = (x + 0.5) / w, py = (y + 0.5) / h;
            field[size_t(y) * w + x] = fbmf(px * aspect * 1.55, py * 1.55) * 0.95;
        }
    QImage image(w, h, QImage::Format_RGB32);
    const auto mix = [](double a, double b, double t) { return a + (b - a) * t; };
    const auto smooth = [](double e0, double e1, double x) {
        const double t = std::clamp((x - e0) / (e1 - e0), 0.0, 1.0);
        return t * t * (3 - 2 * t);
    };
    for (int y = 0; y < h; ++y) {
        auto *row = reinterpret_cast<QRgb *>(image.scanLine(y));
        for (int x = 0; x < w; ++x) {
            const double hv = field[size_t(y) * w + x];
            const double px = (x + 0.5) / w, py = (y + 0.5) / h;
            const double v = hv * density;
            const double gx = (field[size_t(y) * w + std::min(x + 1, w - 1)] - hv) * density;
            const double gy = (field[size_t(std::min(y + 1, h - 1)) * w + x] - hv) * density;
            const double fw = std::abs(gx) + std::abs(gy) + 1e-6;
            const double f = v - std::floor(v);
            const double edge = std::min(f, 1 - f);
            const double line = 1 - smooth(0, fw * 1.3, edge);
            const double major = std::fmod(std::floor(v + 0.5), 5.0) < 0.5 ? 1 : 0;
            const double t = smooth(0.15, 0.95, hv);
            double r = mix(0.075, 0.137, t), g = mix(0.133, 0.224, t), b = mix(0.157, 0.220, t);
            const double dx = px - 0.82, dy = py - 0.12;
            const double moon = std::exp(-(dx * dx + dy * dy) * 3.2) * 0.10;
            r += 0.46 * moon;
            g += 0.40 * moon;
            b += 0.55 * moon;
            const double vx = (px - 0.5) * 1.1, vy = (py - 0.5) * 1.3;
            const double vig = mix(0.72, 1.0, smooth(1.25, 0.35, std::sqrt(vx * vx + vy * vy)));
            const double s = (0.11 + 0.20 * major) * line;
            r = r * vig + 0.435 * s;
            g = g * vig + 0.718 * s;
            b = b * vig + 0.631 * s;
            row[x] = qRgb(int(std::clamp(r, 0.0, 1.0) * 255), int(std::clamp(g, 0.0, 1.0) * 255),
                          int(std::clamp(b, 0.0, 1.0) * 255));
        }
    }
    if (size)
        *size = image.size();
    return image;
}

// ---- GlyphProvider ---------------------------------------------------------

QImage GlyphProvider::requestImage(const QString &id, QSize *size, const QSize &requested) {
    const auto name = id.section('/', 0, 0);
    auto color = id.section('/', 1, 1);
    static const QRegularExpression safeName(R"(\A[a-z0-9-]{1,32}\z)"),
        hex(R"(\A[0-9a-fA-F]{6}([0-9a-fA-F]{2})?\z)");
    if (!safeName.match(name).hasMatch())
        return {};
    if (!hex.match(color).hasMatch())
        color = "E8EEF0";
    QFile file(":/icons/" + name + ".svg");
    if (!file.open(QIODevice::ReadOnly))
        return {};
    auto svg = file.readAll();
    // #AARRGGBB from QML becomes a stroke colour plus opacity.
    QByteArray stroke = "#" + color.right(6).toLatin1(), opacity = "1";
    if (color.size() == 8)
        opacity = QByteArray::number(color.left(2).toInt(nullptr, 16) / 255.0);
    svg.replace("stroke=\"#E8EEF0\"", "stroke=\"" + stroke + "\" stroke-opacity=\"" + opacity + "\"");
    QSvgRenderer renderer(svg);
    const QSize out = requested.isValid() && requested.width() > 0 ? requested : QSize(48, 48);
    QImage image(out, QImage::Format_ARGB32_Premultiplied);
    image.fill(Qt::transparent);
    QPainter painter(&image);
    painter.setRenderHint(QPainter::Antialiasing);
    renderer.render(&painter);
    if (size)
        *size = image.size();
    return image;
}
