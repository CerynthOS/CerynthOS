#pragma once
#include <QElapsedTimer>
#include <QFutureWatcher>
#include <QObject>
#include <QTimer>
#include <QVariantMap>

class Monitor final : public QObject {
    Q_OBJECT
    Q_PROPERTY(QVariantMap data READ data NOTIFY changed)
    Q_PROPERTY(QString peerSession READ peerSession WRITE setPeerSession NOTIFY changed)
    Q_PROPERTY(bool refreshing READ refreshing NOTIFY changed)
    Q_PROPERTY(QString selectedSession READ selectedSession WRITE setSelectedSession NOTIFY changed)
  public:
    explicit Monitor(QString agentDirectory, QString inferenceDirectory, QObject *parent = nullptr);
    ~Monitor() override;
    QVariantMap data() const { return m_data; }
    bool refreshing() const { return m_busy; }
    QString selectedSession() const { return m_selected; }
    QString peerSession() const { return m_peer; }
    void setPeerSession(const QString &session);
    void setSelectedSession(const QString &session);
    Q_INVOKABLE void refresh();
  signals:
    void changed();

  private:
    QString m_peer;
    QString m_agentDirectory, m_inferenceDirectory, m_selected;
    bool m_busy = false;
    quint64 m_revision = 0, m_requested = 0;
    QVariantMap m_data;
    QMap<QString, quint64> m_cursors;
    QFutureWatcher<QVariantMap> m_watcher;
    QTimer m_timer;
    QElapsedTimer m_catalog;
};
