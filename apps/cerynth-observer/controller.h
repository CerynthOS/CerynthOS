#pragma once
#include <QFutureWatcher>
#include <QObject>
#include <QTimer>
#include <QVariantMap>
#include <functional>

// Session lifecycle and terminal control through agentd. The daemon owns every
// decision (sandbox, Guard registration, budgets); this client only asks.
class Controller final : public QObject {
    Q_OBJECT
    Q_PROPERTY(bool busy READ busy NOTIFY changed)
    Q_PROPERTY(QString status READ status NOTIFY changed)
    Q_PROPERTY(QString terminalSession READ terminalSession NOTIFY terminalChanged)
    Q_PROPERTY(QString terminal READ terminal NOTIFY terminalChanged)
    Q_PROPERTY(QString terminalStatus READ terminalStatus NOTIFY terminalChanged)
    Q_PROPERTY(QString defaultWorkspace READ defaultWorkspace CONSTANT)
    Q_PROPERTY(QVariantList harnesses READ harnesses CONSTANT)
  public:
    explicit Controller(QString agentDirectory, QObject *parent = nullptr);
    ~Controller() override;
    bool busy() const { return m_busy; }
    QString status() const { return m_status; }
    QString terminalSession() const { return m_session; }
    QString terminal() const { return m_terminal; }
    QString terminalStatus() const { return m_terminalStatus; }
    QString defaultWorkspace() const;
    QVariantList harnesses() const;
    // generic_pty runs `command`; a harness gets `model` and `prompt`.
    // budget (all optional): priority ("background", "normal", "high"),
    // memoryMiB, cpuPercent (of one CPU), minutes (wall-clock limit).
    Q_INVOKABLE void launch(const QString &name, const QString &harness, const QString &workspace,
                            const QString &command, const QString &model, const QString &prompt,
                            const QVariantMap &budget = {});
    Q_INVOKABLE void stop(const QString &session);
    Q_INVOKABLE void cleanup(const QString &session);
    Q_INVOKABLE void attach(const QString &session);
    Q_INVOKABLE void detach();
    // Sends one line (a newline is appended) to the attached session.
    Q_INVOKABLE void send(const QString &line);
    // Sends Ctrl+C (ETX) to the attached session.
    Q_INVOKABLE void interrupt();
    // Display helper, exposed for tests: strips terminal escape sequences.
    Q_INVOKABLE static QString plain(const QString &raw);
  signals:
    void changed();
    void terminalChanged();
    void launched(const QString &session);

  private:
    void run(std::function<QVariantMap()> job);
    void poll();
    void write(const QByteArray &bytes);
    QString m_agent, m_status, m_session, m_terminal, m_terminalStatus, m_carry;
    bool m_busy = false, m_polling = false;
    quint64 m_offset = 0, m_generation = 0;
    QFutureWatcher<QVariantMap> m_job, m_read;
    QTimer m_timer;
};
