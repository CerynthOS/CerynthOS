#pragma once
#include <QFutureWatcher>
#include <QSet>
#include <QVariantMap>

// Guard client for the Approval Center: pending requests, scoped decisions,
// standing grants and pause/resume. Guard owns every decision; this client
// only shows a request in full and forwards the person's explicit answer.
class Approvals final : public QObject {
    Q_OBJECT
    Q_PROPERTY(QVariantList items READ items NOTIFY changed)
    Q_PROPERTY(QVariantList grants READ grants NOTIFY changed)
    Q_PROPERTY(QVariantMap paused READ paused NOTIFY changed)
    Q_PROPERTY(bool busy READ busy NOTIFY changed)
    Q_PROPERTY(QString status READ status NOTIFY changed)
  public:
    Approvals(QString agent, QString guard);
    bool busy() const { return m_busy; }
    QVariantList items() const { return m_items; }
    QVariantList grants() const { return m_grants; }
    QVariantMap paused() const { return m_paused; }
    QString status() const { return m_status; }
    Q_INVOKABLE void refresh();
    // A one-time decision.
    Q_INVOKABLE void submit(const QString &key, const QString &answer);
    // scope: "once", "task" (needs the request's task) or "session".
    Q_INVOKABLE void submitScoped(const QString &key, const QString &answer, const QString &scope);
    Q_INVOKABLE void revokeGrant(const QString &grant);
    Q_INVOKABLE void pause(const QString &session);
    Q_INVOKABLE void resume(const QString &session);
  signals:
    void changed();
    // A request this process has not shown before (for desktop notifications).
    void arrived(const QString &action, const QString &risk);

  private:
    void start(QVariantMap item = {}, QString answer = {}, QString scope = {});
    void command(const QString &kind, const QString &target);
    QString m_agent, m_guard, m_status;
    QVariantList m_items, m_grants;
    QVariantMap m_paused;
    bool m_busy = false;
    QSet<QString> m_submitted, m_announced;
    QFutureWatcher<QVariantMap> m_task;
};
