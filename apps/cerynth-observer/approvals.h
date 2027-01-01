#pragma once
#include <QFutureWatcher>
#include <QSet>
#include <QVariantMap>

class Approvals final : public QObject {
    Q_OBJECT
    Q_PROPERTY(QVariantList items READ items NOTIFY changed)
    Q_PROPERTY(bool busy READ busy NOTIFY changed)
    Q_PROPERTY(QString status READ status NOTIFY changed)
  public:
    Approvals(QString agent, QString guard);
    bool busy() const { return m_busy; }
    QVariantList items() const { return m_items; }
    QString status() const { return m_status; }
    Q_INVOKABLE void refresh();
    Q_INVOKABLE void submit(const QString &key, const QString &answer);
  signals:
    void changed();

  private:
    void start(QVariantMap item = {}, QString answer = {});
    QString m_agent, m_guard, m_status;
    QVariantList m_items;
    bool m_busy = false;
    QSet<QString> m_submitted;
    QFutureWatcher<QVariantMap> m_task;
};
