#include "approvals.h"
#include "projection.h"
#include "transport.h"
#include <QCryptographicHash>
#include <QDateTime>
#include <QtConcurrent>

namespace {
const QString schema = "cerynth.guard/v1alpha1";
constexpr qsizetype argsLimit = 2000;

QString hash(const QJsonObject &obj) {
    return QString::fromLatin1(QCryptographicHash::hash(QJsonDocument(obj).toJson(QJsonDocument::Compact),
                                                        QCryptographicHash::Sha256)
                                   .toHex());
}

// Text a person can read exactly as Guard will act on it: no control or
// bidirectional formatting characters that could disguise what is shown.
bool readable(const QString &text, qsizetype limit) {
    static const QRegularExpression hidden(R"([\p{Cc}\p{Cf}])");
    return !text.isEmpty() && text.size() <= limit && !hidden.match(text).hasMatch();
}

QVariantList pending(const QElapsedTimer &timer, const QString &agent, const QString &guard,
                     const QSet<QString> &sessions) {
    QSet<QString> seen;
    const auto reply =
        observer::request(timer, guard, "guard.sock", {{"op", "pending_approvals"}}).toObject();
    const auto rows = reply.value("approvals");
    if (reply.value("type") != "pending" || !rows.isArray() || rows.toArray().size() > 256)
        throw std::runtime_error("Invalid pending response");
    Q_UNUSED(agent);
    QVariantList items;
    for (const auto &value : rows.toArray()) {
        const auto row = value.toObject();
        const auto session = row.value("session_id").toString();
        const auto info = row.value("approval").toObject();
        const auto action = row.value("action").toObject();
        const auto id = info.value("approval_id").toString();
        // An approval ID must identify one request across the whole response.
        if (!observer::validId(id) || seen.contains(id))
            throw std::runtime_error("Invalid approval identifier");
        seen.insert(id);
        if (!sessions.contains(session))
            continue;
        const auto risk = info.value("risk").toString();
        const auto expires = info.value("expires_at").toInteger(-1);
        const auto digest = info.value("digest").toString();
        const auto kind = action.value("kind").toString();
        const auto target = action.value("target").toString();
        const auto args = action.value("args");
        if (expires <= 0 || expires > 8640000000000LL ||
            (risk != "low" && risk != "medium" && risk != "high") || kind.isEmpty() || target.isEmpty() ||
            digest != "sha256:" + hash({{"action", action}, {"session_id", session}}))
            throw std::runtime_error("Invalid approval");
        static const QSet<QString> kinds{"fs.read",  "fs.write",       "net.egress",
                                         "git.push", "tool.exec",      "inference.use",
                                         "gpu.use",  "credential.use", "session.spawn"};
        // Arguments are shown in full or not at all. Never authorize a truncated preview.
        QString preview;
        bool argsShown =
            args.isNull() || args.isUndefined() || (args.isObject() && args.toObject().isEmpty());
        if (!argsShown && (args.isObject() || args.isArray())) {
            const auto compact = args.isObject()
                                     ? QJsonDocument(args.toObject()).toJson(QJsonDocument::Compact)
                                     : QJsonDocument(args.toArray()).toJson(QJsonDocument::Compact);
            const auto indented =
                QString::fromUtf8(args.isObject()
                                      ? QJsonDocument(args.toObject()).toJson(QJsonDocument::Indented)
                                      : QJsonDocument(args.toArray()).toJson(QJsonDocument::Indented))
                    .trimmed();
            static const QRegularExpression format(R"(\p{Cf})");
            if (compact.size() <= argsLimit && !format.match(indented).hasMatch()) {
                preview = indented;
                argsShown = true;
            }
        }
        const bool visible = readable(target, 512) && kinds.contains(kind);
        const bool clear = visible && argsShown && action.size() <= 3;
        const auto task = row.value("task_id").toString();
        QStringList grantable;
        for (const auto &g : row.value("grantable").toArray())
            if (readable(g.toString(), 512))
                grantable.append(g.toString());
        items.append(QVariantMap{{"key", hash(row)},
                                 {"id", id},
                                 {"session", session},
                                 {"risk", risk},
                                 {"expires", expires},
                                 {"digest", digest},
                                 {"clear", clear},
                                 {"kind", visible ? kind : QString()},
                                 {"target", visible ? target : QString()},
                                 {"args", clear ? preview : QString()},
                                 {"task", readable(task, 128) ? task : QString()},
                                 // Spawn approvals are single-use by Guard's rules.
                                 {"scopable", clear && kind != "session.spawn"},
                                 {"grantable", grantable},
                                 {"action", visible ? kind + "  ·  " + target : "Details withheld"}});
    }
    return items;
}

// Optional views: Guard may be older or refuse; the approval list still works.
QVariantList grantList(const QElapsedTimer &timer, const QString &guard, const QSet<QString> &sessions) {
    QVariantList list;
    try {
        const auto reply = observer::request(timer, guard, "guard.sock", {{"op", "grants"}}).toObject();
        if (reply.value("type") != "grants")
            return list;
        for (const auto &v : reply.value("grants").toArray()) {
            const auto g = v.toObject();
            const auto id = g.value("grant_id").toString();
            const auto session = g.value("session_id").toString();
            const auto target = g.value("target").toString();
            if (!observer::validId(id) || !sessions.contains(session) || !readable(target, 512) ||
                list.size() >= 256)
                continue;
            list.append(QVariantMap{{"id", id},
                                    {"session", session},
                                    {"kind", g.value("kind").toString().left(32)},
                                    {"target", target},
                                    {"scope", g.value("scope").toString().left(16)},
                                    {"expires", g.value("expires_at").toInteger(0)},
                                    {"uses", g.value("uses").toInteger(0)}});
        }
    } catch (const std::exception &) {
    }
    return list;
}

QVariantMap pausedMap(const QElapsedTimer &timer, const QString &guard, const QSet<QString> &sessions) {
    QVariantMap map;
    try {
        const auto reply = observer::request(timer, guard, "guard.sock", {{"op", "sessions"}}).toObject();
        if (reply.value("type") != "sessions")
            return map;
        for (const auto &v : reply.value("sessions").toArray()) {
            const auto s = v.toObject();
            const auto id = s.value("session_id").toString();
            const auto pause = s.value("paused");
            if (!sessions.contains(id) || !pause.isObject())
                continue;
            map.insert(id,
                       pause.toObject().value("inherited").toBool() ? "Paused with its parent" : "Paused");
        }
    } catch (const std::exception &) {
    }
    return map;
}

QVariantMap execute(QString agent, QString guard, QVariantMap selected, QString answer, QString scope) {
    QElapsedTimer timer;
    timer.start();
    try {
        QSet<QString> sessions;
        observer::sessionsForOwner(observer::request(timer, agent, "agentd.sock", {{"type", "list"}}),
                                   sessions);
        const auto rows = pending(timer, agent, guard, sessions);
        if (selected.isEmpty())
            return {{"items", rows},
                    {"grants", grantList(timer, guard, sessions)},
                    {"paused", pausedMap(timer, guard, sessions)},
                    {"status", rows.isEmpty() ? "No pending requests for visible sessions"
                                              : "Review each request before deciding"}};
        if (!rows.contains(selected) ||
            selected.value("expires").toLongLong() <= QDateTime::currentSecsSinceEpoch() ||
            (answer == "approve" && !selected.value("clear").toBool()) ||
            (scope != "once" && (answer != "approve" || !selected.value("scopable").toBool())) ||
            (scope == "task" && selected.value("task").toString().isEmpty()))
            return {{"status", "Request expired or changed. Refresh to review."}};
        QJsonObject response{{"schema", schema},
                             {"approval_id", selected.value("id").toString()},
                             {"digest", selected.value("digest").toString()},
                             {"scope", scope},
                             {"response", answer}};
        const auto reply =
            observer::request(timer, guard, "guard.sock", {{"op", "approve"}, {"response", response}})
                .toObject();
        const auto decision = reply.value("decision").toObject();
        const auto approval = decision.value("approval").toObject();
        if (reply.value("type") == "decision" && decision.value("schema") == schema &&
            decision.value("session_id") == selected.value("session").toString() &&
            approval.value("approval_id") == response.value("approval_id") &&
            approval.value("digest") == response.value("digest") &&
            approval.value("risk") == selected.value("risk").toString() &&
            approval.value("expires_at").toInteger(-1) == selected.value("expires").toLongLong() &&
            decision.value("decision") == QString(answer == "approve" ? "allow" : "deny"))
            return {{"status", answer != "approve" ? QStringLiteral("Guard confirmed denial")
                               : scope == "once"   ? QStringLiteral("Guard confirmed one-time approval")
                                                   : "Guard confirmed approval for this " + scope}};
    } catch (const std::exception &) {
        // A lost reply may follow a successful write. Never retry automatically.
    }
    return {{"status", selected.isEmpty() ? "Guard unavailable or invalid request"
                                          : "Decision unconfirmed. Check Guard before proceeding."}};
}

QVariantMap control(QString agent, QString guard, QString kind, QString target) {
    QElapsedTimer timer;
    timer.start();
    try {
        QSet<QString> sessions;
        observer::sessionsForOwner(observer::request(timer, agent, "agentd.sock", {{"type", "list"}}),
                                   sessions);
        QJsonObject op;
        if (kind == "revoke") {
            op = {{"op", "revoke_grant"}, {"grant_id", target}};
        } else {
            if (!sessions.contains(target))
                return {{"status", "That session is no longer visible."}};
            op = kind == "pause" ? QJsonObject{{"op", "pause_session"},
                                               {"session_id", target},
                                               {"reason", "Paused from the Cerynth desktop"}}
                                 : QJsonObject{{"op", "resume_session"}, {"session_id", target}};
        }
        const auto reply = observer::request(timer, guard, "guard.sock", op).toObject();
        const auto type = reply.value("type").toString();
        if (kind == "revoke" && type == "ok")
            return {{"status", "Guard revoked the grant"}};
        if (kind != "revoke" && type == "paused")
            return {{"status", kind == "pause" ? "Guard paused the session and its children"
                                               : "Guard resumed the session"}};
        if (type == "error")
            return {{"status", "Guard refused: " + reply.value("message").toString().left(160)}};
    } catch (const std::exception &) {
    }
    return {{"status", "Guard did not confirm. Check Guard before acting again."}};
}
} // namespace

Approvals::Approvals(QString agent, QString guard) : m_agent(agent), m_guard(guard) {
    connect(&m_task, &QFutureWatcher<QVariantMap>::finished, this, [this] {
        const auto result = m_task.result();
        const bool listing = result.contains("items");
        if (listing) {
            m_items = result.value("items").toList();
            m_grants = result.value("grants").toList();
            m_paused = result.value("paused").toMap();
        }
        m_items.removeIf(
            [this](const QVariant &v) { return m_submitted.contains(v.toMap().value("id").toString()); });
        m_status = result.value("status").toString();
        if (m_submitted.size() >= 4096 && listing) {
            m_items.clear();
            m_status = "Decision limit reached. Check Guard before restarting Observer.";
        } else if (m_items.isEmpty() && !result.value("items").toList().isEmpty()) {
            m_status = "Already submitted. Check Guard for the outcome.";
        }
        m_busy = false;
        emit changed();
        for (const auto &v : std::as_const(m_items)) {
            const auto item = v.toMap();
            const auto id = item.value("id").toString();
            if (!m_announced.contains(id) && m_announced.size() < 65536) {
                m_announced.insert(id);
                emit arrived(item.value("action").toString(), item.value("risk").toString());
            }
        }
    });
}
void Approvals::start(QVariantMap item, QString answer, QString scope) {
    m_busy = true;
    if (!item.isEmpty())
        m_items.clear(); // a submitted request is never shown as actionable again
    m_status = "Checking with Guard…";
    m_task.setFuture(QtConcurrent::run(execute, m_agent, m_guard, item, answer, scope));
    emit changed();
}
void Approvals::command(const QString &kind, const QString &target) {
    if (m_busy || m_guard.isEmpty() || !observer::validId(target))
        return;
    m_busy = true;
    m_status = "Checking with Guard…";
    const auto agent = m_agent, guard = m_guard;
    m_task.setFuture(QtConcurrent::run([agent, guard, kind, target] {
        auto result = control(agent, guard, kind, target);
        // Show the new state right away.
        auto listing = execute(agent, guard, {}, {}, {});
        listing["status"] = result.value("status");
        return listing;
    }));
    emit changed();
}
void Approvals::refresh() {
    if (!m_busy && !m_guard.isEmpty())
        start();
}
void Approvals::submit(const QString &key, const QString &answer) { submitScoped(key, answer, "once"); }
void Approvals::submitScoped(const QString &key, const QString &answer, const QString &scope) {
    if (m_busy || (answer != "approve" && answer != "deny") ||
        (scope != "once" && scope != "task" && scope != "session"))
        return;
    for (const auto &value : std::as_const(m_items)) {
        const auto item = value.toMap();
        if (item.value("key").toString() != key)
            continue;
        const auto id = item.value("id").toString();
        if (m_submitted.contains(id) || m_submitted.size() >= 4096)
            return;
        m_submitted.insert(id);
        start(item, answer, scope);
        return;
    }
}
void Approvals::revokeGrant(const QString &grant) { command("revoke", grant); }
void Approvals::pause(const QString &session) { command("pause", session); }
void Approvals::resume(const QString &session) { command("resume", session); }
