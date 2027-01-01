#pragma once
// Native services for the Cerynth shell: system status, installed apps,
// launching, screen-lock authentication, global shortcuts and power.
#include <QAbstractListModel>
#include <QElapsedTimer>
#include <QFutureWatcher>
#include <QObject>
#include <QQuickImageProvider>
#include <QTimer>
#include <QVariantMap>

class SystemStatus final : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString user READ user CONSTANT)
    Q_PROPERTY(QString fullName READ fullName CONSTANT)
    Q_PROPERTY(QString host READ host CONSTANT)
    Q_PROPERTY(QString kernel READ kernel CONSTANT)
    Q_PROPERTY(double cpu READ cpu NOTIFY changed)
    Q_PROPERTY(double memory READ memory NOTIFY changed)
    Q_PROPERTY(qint64 memoryTotal READ memoryTotal NOTIFY changed)
    Q_PROPERTY(int battery READ battery NOTIFY changed)
    Q_PROPERTY(bool charging READ charging NOTIFY changed)
    Q_PROPERTY(QString network READ network NOTIFY changed)
    Q_PROPERTY(QVariantList cpuHistory READ cpuHistory NOTIFY changed)
  public:
    explicit SystemStatus(QObject *parent = nullptr);
    QString user() const { return m_user; }
    QString fullName() const { return m_fullName; }
    QString host() const { return m_host; }
    QString kernel() const { return m_kernel; }
    double cpu() const { return m_cpu; }
    double memory() const { return m_memory; }
    qint64 memoryTotal() const { return m_memoryTotal; }
    int battery() const { return m_battery; }
    bool charging() const { return m_charging; }
    QString network() const { return m_network; }
    QVariantList cpuHistory() const { return m_history; }
  signals:
    void changed();

  private:
    void sample();
    QString m_user, m_fullName, m_host, m_kernel, m_network;
    double m_cpu = 0, m_memory = 0;
    qint64 m_memoryTotal = 0;
    int m_battery = -1;
    bool m_charging = false;
    quint64 m_idle = 0, m_total = 0;
    QVariantList m_history;
    QTimer m_timer;
};

// Installed applications from XDG desktop entries.
class AppModel final : public QAbstractListModel {
    Q_OBJECT
    Q_PROPERTY(int count READ rowCount NOTIFY countChanged)
  public:
    enum Role {
        IdRole = Qt::UserRole + 1,
        NameRole,
        CommentRole,
        IconRole,
        ExecRole,
        KeywordsRole,
        CategoriesRole
    };
    explicit AppModel(QObject *parent = nullptr);
    int rowCount(const QModelIndex &parent = {}) const override;
    QVariant data(const QModelIndex &index, int role) const override;
    QHash<int, QByteArray> roleNames() const override;
    Q_INVOKABLE void reload();
    // Apps whose name, comment or keywords contain every word of `query`.
    Q_INVOKABLE QVariantList search(const QString &query, int limit = 48) const;
    // The first installed entry among `ids` (desktop ids without ".desktop").
    Q_INVOKABLE QVariantMap first(const QStringList &ids) const;
    Q_INVOKABLE QVariantMap find(const QString &id) const;
  signals:
    void countChanged();

  private:
    QList<QVariantMap> m_apps;
};

// Starts applications as clients of this compositor (or of the host desktop
// in preview mode). Field codes are removed; nothing goes through a shell.
class AppLauncher final : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString waylandDisplay READ waylandDisplay WRITE setWaylandDisplay NOTIFY changed)
  public:
    explicit AppLauncher(QObject *parent = nullptr);
    QString waylandDisplay() const { return m_display; }
    void setWaylandDisplay(const QString &display);
    Q_INVOKABLE bool launch(const QString &exec);
    Q_INVOKABLE bool launchCommand(const QStringList &argv);
  signals:
    void changed();
    void failed(const QString &message);

  private:
    QString m_display;
};

// Screen-lock password check through PAM on a worker thread.
class Authenticator final : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool busy READ busy NOTIFY changed)
    Q_PROPERTY(QString service READ service CONSTANT)
  public:
    explicit Authenticator(QObject *parent = nullptr);
    bool busy() const { return m_busy; }
    QString service() const { return m_service; }
    Q_INVOKABLE void check(const QString &password);
  signals:
    void changed();
    void succeeded();
    void rejected(const QString &message);

  private:
    QString m_service;
    bool m_busy = false;
    QFutureWatcher<QString> m_task;
};

// Compositor-wide shortcuts. Meta (or Ctrl+Alt when nested in another
// desktop that keeps Meta for itself) combinations never reach clients.
class KeyGrabber final : public QObject {
    Q_OBJECT
  public:
    explicit KeyGrabber(QObject *parent = nullptr);
    bool eventFilter(QObject *watched, QEvent *event) override;
  signals:
    void shortcut(const QString &combo);
    void altReleased();

  private:
    bool m_metaAlone = false;
};

class Power final : public QObject {
    Q_OBJECT
  public:
    using QObject::QObject;
    Q_INVOKABLE void powerOff();
    Q_INVOKABLE void reboot();
    Q_INVOKABLE void suspend();
    Q_INVOKABLE void logOut();
};

// Theme icons by name for desktop entries: image://icon/<name>.
class IconProvider final : public QQuickImageProvider {
  public:
    IconProvider() : QQuickImageProvider(QQuickImageProvider::Pixmap) {}
    QPixmap requestPixmap(const QString &id, QSize *size, const QSize &requested) override;
};

// The terrain on the CPU (software rendering, VMs without a GPU):
// image://terrain/<width>x<height>. Same field as shaders/terrain.frag.
class TerrainProvider final : public QQuickImageProvider {
  public:
    TerrainProvider() : QQuickImageProvider(QQuickImageProvider::Image) {}
    QImage requestImage(const QString &id, QSize *size, const QSize &requested) override;
};

// Shell glyphs recoloured at any size: image://glyph/<name>/<rrggbb>.
class GlyphProvider final : public QQuickImageProvider {
  public:
    GlyphProvider() : QQuickImageProvider(QQuickImageProvider::Image) {}
    QImage requestImage(const QString &id, QSize *size, const QSize &requested) override;
};

// Everything QML needs, as one singleton: Native.monitor, Native.apps, ...
class Native final : public QObject {
    Q_OBJECT
    Q_PROPERTY(QObject *monitor MEMBER monitor CONSTANT)
    Q_PROPERTY(QObject *guard MEMBER guard CONSTANT)
    Q_PROPERTY(QObject *controller MEMBER controller CONSTANT)
    Q_PROPERTY(QObject *system MEMBER system CONSTANT)
    Q_PROPERTY(QObject *apps MEMBER apps CONSTANT)
    Q_PROPERTY(QObject *launcher MEMBER launcher CONSTANT)
    Q_PROPERTY(QObject *auth MEMBER auth CONSTANT)
    Q_PROPERTY(QObject *keys MEMBER keys CONSTANT)
    Q_PROPERTY(QObject *power MEMBER power CONSTANT)
    Q_PROPERTY(bool compositor MEMBER compositor CONSTANT)
    Q_PROPERTY(bool demo MEMBER demo CONSTANT)
    Q_PROPERTY(QString version MEMBER version CONSTANT)
    Q_PROPERTY(QString socketName MEMBER socketName CONSTANT)
    Q_PROPERTY(QStringList tour MEMBER tour CONSTANT)
  public:
    using QObject::QObject;
    QObject *monitor = nullptr, *guard = nullptr, *controller = nullptr, *system = nullptr, *apps = nullptr,
            *launcher = nullptr, *auth = nullptr, *keys = nullptr, *power = nullptr;
    bool compositor = false, demo = false;
    QString version = QStringLiteral("0.1");
    QString socketName;
    QStringList tour;
};
