#include "controller.h"
#include "projection.h"
#include "transport.h"
#include <QDir>
#include <QStandardPaths>
#include <QUuid>
#include <QtConcurrent>
#include <optional>

namespace {
constexpr qsizetype terminalLimit = 200 * 1024;
constexpr int readLimit = 32 * 1024;

const QStringList harnessKinds{"generic_pty", "opencode", "hermes", "codex", "claude_code"};

// Shell-style word splitting without expansion: whitespace separates words,
// single quotes are literal, double quotes allow \" and \\, a backslash
// escapes the next character. Returns nothing for unbalanced quotes.
std::optional<QStringList> words(const QString &command) {
    QStringList out;
    QString word;
    bool inWord = false;
    QChar quote;
    for (qsizetype i = 0; i < command.size(); ++i) {
        const QChar c = command.at(i);
        if (quote == u'\'') {
            if (c == u'\'')
                quote = QChar();
            else
                word += c;
        } else if (quote == u'"') {
            if (c == u'"')
                quote = QChar();
            else if (c == u'\\' && i + 1 < command.size() &&
                     (command.at(i + 1) == u'"' || command.at(i + 1) == u'\\'))
                word += command.at(++i);
            else
                word += c;
        } else if (c == u'\'' || c == u'"') {
            quote = c;
            inWord = true;
        } else if (c == u'\\') {
            if (i + 1 >= command.size())
                return std::nullopt;
            word += command.at(++i);
            inWord = true;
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
    if (!quote.isNull())
        return std::nullopt;
    if (inWord)
        out.append(word);
    return out;
}

QString uuid() { return QUuid::createUuid().toString(QUuid::WithoutBraces); }

bool cleanText(const QString &value, qsizetype limit) {
    return !value.trimmed().isEmpty() && value.size() <= limit &&
           std::none_of(value.begin(), value.end(),
                        [](QChar c) { return c.category() == QChar::Other_Control; });
}

// Split raw terminal output into displayable text and an unfinished escape
// sequence that must wait for the next chunk.
std::pair<QString, QString> render(const QString &raw) {
    QString out;
    out.reserve(raw.size());
    qsizetype i = 0;
    const auto n = raw.size();
    while (i < n) {
        const QChar c = raw.at(i);
        if (c == u'\x1b') {
            if (i + 1 >= n)
                return {out, raw.mid(i)};
            const QChar kind = raw.at(i + 1);
            qsizetype j = i + 2;
            if (kind == u'[') { // CSI: parameters, intermediates, one final byte
                while (j < n && raw.at(j).unicode() >= 0x20 && raw.at(j).unicode() <= 0x3f)
                    ++j;
                while (j < n && raw.at(j).unicode() >= 0x20 && raw.at(j).unicode() <= 0x2f)
                    ++j;
                if (j >= n)
                    return {out, raw.mid(i)};
                i = j + 1;
            } else if (kind == u']' || kind == u'P' || kind == u'_' ||
                       kind == u'^') { // OSC/DCS: until BEL or ST
                while (j < n && raw.at(j) != u'\x07' &&
                       !(raw.at(j) == u'\x1b' && j + 1 < n && raw.at(j + 1) == u'\\'))
                    ++j;
                if (j >= n || (raw.at(j) == u'\x1b' && j + 1 >= n))
                    return {out, raw.mid(i)};
                i = raw.at(j) == u'\x07' ? j + 1 : j + 2;
            } else if (kind == u'(' || kind == u')' || kind == u'#' ||
                       kind == u'%') { // charset: one more byte
                if (j >= n)
                    return {out, raw.mid(i)};
                i = j + 1;
            } else {
                i += 2;
            }
            continue;
        }
        if (c == u'\r') {
            // "\r\n" is a newline; a lone carriage return is dropped.
            ++i;
            continue;
        }
        if (c == u'\b') {
            if (!out.isEmpty() && out.back() != u'\n')
                out.chop(1);
            ++i;
            continue;
        }
        if (c == u'\n' || c == u'\t' || c.category() != QChar::Other_Control)
            out.append(c);
        ++i;
    }
    return {out, {}};
}
} // namespace

Controller::Controller(QString agentDirectory, QObject *parent) : QObject(parent), m_agent(agentDirectory) {
    connect(&m_job, &QFutureWatcher<QVariantMap>::finished, this, [this] {
        const auto result = m_job.result();
        m_status = result.value("status").toString();
        m_busy = false;
        emit changed();
        const auto session = result.value("session").toString();
        if (!session.isEmpty())
            emit launched(session);
    });
    connect(&m_read, &QFutureWatcher<QVariantMap>::finished, this, [this] {
        m_polling = false;
        const auto result = m_read.result();
        if (result.value("generation").toULongLong() != m_generation)
            return;
        if (!result.value("ok").toBool()) {
            m_terminalStatus = "Output unavailable: " + result.value("error").toString();
            emit terminalChanged();
            return;
        }
        const auto [text, carry] = render(m_carry + result.value("text").toString());
        m_carry = carry.left(256);
        m_offset = result.value("next").toULongLong();
        m_terminalStatus = "Attached";
        if (!text.isEmpty()) {
            m_terminal += text;
            if (m_terminal.size() > terminalLimit)
                m_terminal = m_terminal.right(terminalLimit);
        }
        emit terminalChanged();
        if (result.value("full").toBool())
            QTimer::singleShot(0, this, &Controller::poll);
    });
    m_timer.setInterval(600);
    connect(&m_timer, &QTimer::timeout, this, &Controller::poll);
}

Controller::~Controller() {
    m_timer.stop();
    m_job.waitForFinished();
    m_read.waitForFinished();
}

QString Controller::defaultWorkspace() const { return QDir::homePath(); }

QVariantList Controller::harnesses() const {
    QVariantList list;
    for (const auto &kind : harnessKinds)
        list.append(kind);
    return list;
}

QString Controller::plain(const QString &raw) { return render(raw).first; }

void Controller::run(std::function<QVariantMap()> job) {
    m_busy = true;
    m_status = "Working…";
    emit changed();
    m_job.setFuture(QtConcurrent::run(std::move(job)));
}

void Controller::launch(const QString &name, const QString &harness, const QString &workspace,
                        const QString &command, const QString &model, const QString &prompt,
                        const QVariantMap &budget) {
    if (m_busy)
        return;
    const auto fail = [this](const QString &why) {
        m_status = why;
        emit changed();
    };
    if (!cleanText(name, 256))
        return fail("Enter a name of 1 to 256 characters.");
    if (!harnessKinds.contains(harness))
        return fail("Choose a supported harness.");
    const QFileInfo dir(workspace);
    if (!dir.isAbsolute() || !dir.isDir())
        return fail("The workspace must be an existing absolute directory.");
    const bool pty = harness == "generic_pty";
    QString program;
    QStringList args;
    if (pty) {
        const auto split = words(command);
        if (!split)
            return fail("The command has an unclosed quote.");
        args = *split;
        if (args.isEmpty() || command.size() > 4096)
            return fail("Enter the command to run.");
        program = args.takeFirst();
        if (!QFileInfo(program).isAbsolute())
            program = QStandardPaths::findExecutable(program);
        if (program.isEmpty())
            return fail("Command not found on PATH.");
    } else {
        if (!cleanText(model, 256))
            return fail("Enter the model this harness should use.");
        if (!cleanText(prompt, 64 * 1024))
            return fail("Enter the task for the agent.");
    }
    // Only the fields the person set; agentd fills the rest and validates all.
    QJsonObject limits;
    const auto number = [&](const char *key, qint64 low, qint64 high, qint64 &out) {
        const auto value = budget.value(key);
        if (!value.isValid() || value.toString().trimmed().isEmpty())
            return true;
        bool ok = false;
        out = value.toString().trimmed().toLongLong(&ok);
        return ok && out >= low && out <= high;
    };
    qint64 memory = 0, cpu = 0, minutes = 60;
    if (!number("memoryMiB", 64, 1024 * 1024, memory))
        return fail("Memory limit must be 64 MiB to 1 TiB.");
    if (!number("cpuPercent", 1, 40960, cpu))
        return fail("CPU limit must be 1 to 40960 percent of one CPU.");
    if (!number("minutes", 1, 1440, minutes))
        return fail("Time limit must be 1 to 1440 minutes.");
    static const QMap<QString, int> weights{{"background", 50}, {"normal", 100}, {"high", 400}};
    const auto priority = budget.value("priority", "normal").toString();
    if (!weights.contains(priority))
        return fail("Choose a priority.");
    limits["cpu_weight"] = weights.value(priority);
    limits["timeout_seconds"] = minutes * 60;
    if (memory) {
        limits["memory_max_bytes"] = memory * 1024 * 1024;
        limits["memory_high_bytes"] = memory * 1024 * 1024 / 4 * 3;
    }
    if (cpu)
        limits["cpu_quota_micros_per_second"] = cpu * 10000;
    const QJsonObject spec{{"name", name.trimmed()},
                           {"harness", harness},
                           {"workspace", dir.absoluteFilePath()},
                           {"model", QJsonObject{{"name", pty ? QStringLiteral("none") : model.trimmed()}}},
                           {"runtime", QJsonObject{{"budget", limits}}}};
    const auto agent = m_agent;
    run([agent, spec, pty, program, args, prompt]() -> QVariantMap {
        const auto created = observer::control(agent, {{"type", "create"}, {"spec", spec}});
        const auto id = created.value.toObject().value("id").toString();
        if (!created.ok || !observer::validId(id))
            return {{"status",
                     "Could not create the session: " + (created.ok ? "invalid reply" : created.error)}};
        QJsonObject start{{"id", id}, {"operation_id", uuid()}};
        if (pty) {
            start["type"] = "start";
            start["launch"] =
                QJsonObject{{"program", program}, {"args", QJsonArray::fromStringList(args)}, {"pty", true}};
        } else {
            start["type"] = "harness_start";
            start["input"] = prompt;
        }
        const auto started = observer::control(agent, start, 20000);
        if (!started.ok)
            return {{"status", "Session created but not started: " + started.error}, {"session", id}};
        return {{"status", "Started " + spec.value("name").toString()}, {"session", id}};
    });
}

void Controller::stop(const QString &session) {
    if (m_busy || !observer::validId(session))
        return;
    const auto agent = m_agent;
    run([agent, session]() -> QVariantMap {
        const auto r = observer::control(agent, {{"type", "stop"}, {"id", session}});
        return {{"status",
                 r.ok ? QStringLiteral("Stopped. Processes were cancelled.") : "Stop failed: " + r.error}};
    });
}

void Controller::cleanup(const QString &session) {
    if (m_busy || !observer::validId(session))
        return;
    const auto agent = m_agent;
    run([agent, session]() -> QVariantMap {
        const auto r = observer::control(agent, {{"type", "cleanup"}, {"id", session}});
        return {{"status", r.ok ? QStringLiteral("Cleaned up.") : "Cleanup failed: " + r.error}};
    });
}

void Controller::attach(const QString &session) {
    if (!observer::validId(session) || session == m_session)
        return;
    ++m_generation;
    m_session = session;
    m_terminal.clear();
    m_carry.clear();
    m_offset = 0;
    m_terminalStatus = "Connecting…";
    emit terminalChanged();
    m_timer.start();
    poll();
}

void Controller::detach() {
    ++m_generation;
    m_timer.stop();
    m_session.clear();
    m_terminal.clear();
    m_carry.clear();
    m_terminalStatus.clear();
    emit terminalChanged();
}

void Controller::poll() {
    if (m_polling || m_session.isEmpty())
        return;
    m_polling = true;
    const auto agent = m_agent;
    const auto session = m_session;
    const auto offset = m_offset;
    const auto generation = m_generation;
    m_read.setFuture(QtConcurrent::run([agent, session, offset, generation]() -> QVariantMap {
        const auto r = observer::control(
            agent, {{"type", "output"}, {"id", session}, {"offset", qint64(offset)}, {"limit", readLimit}},
            3000);
        const auto body = r.value.toObject();
        const auto next = body.value("next_offset").toInteger(-1);
        if (r.ok && (next < qint64(offset) || !body.value("text").isString()))
            return {{"generation", generation}, {"ok", false}, {"error", "invalid reply"}};
        return {{"generation", generation},
                {"ok", r.ok},
                {"error", r.error},
                {"text", body.value("text").toString()},
                {"next", next},
                {"full", next - qint64(offset) >= readLimit}};
    }));
}

void Controller::write(const QByteArray &bytes) {
    if (m_session.isEmpty())
        return;
    const auto agent = m_agent;
    const auto session = m_session;
    const auto input = QString::fromUtf8(bytes);
    // Fire and report; input is never resent automatically.
    auto *watcher = new QFutureWatcher<observer::Outcome>(this);
    connect(watcher, &QFutureWatcher<observer::Outcome>::finished, this, [this, watcher] {
        const auto r = watcher->result();
        watcher->deleteLater();
        if (!r.ok) {
            m_terminalStatus = "Input not delivered: " + r.error;
            emit terminalChanged();
        }
        poll();
    });
    watcher->setFuture(QtConcurrent::run([agent, session, input] {
        return observer::control(agent, {{"type", "input"}, {"id", session}, {"input", input}}, 3000);
    }));
}

void Controller::send(const QString &line) {
    if (line.size() > 4096)
        return;
    write((line + "\n").toUtf8());
}

void Controller::interrupt() { write(QByteArray(1, '\x03')); }
