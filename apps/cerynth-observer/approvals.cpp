#include "approvals.h"
#include "projection.h"
#include "transport.h"
#include <QCryptographicHash>
#include <QDateTime>
#include <QtConcurrent>

namespace {
const QString schema = "cerynth.guard/v1alpha1";
QString hash(const QJsonObject &obj) {
    return QString::fromLatin1(QCryptographicHash::hash(QJsonDocument(obj).toJson(QJsonDocument::Compact),
                                                        QCryptographicHash::Sha256)
                                   .toHex());
}

QVariantList pending(const QElapsedTimer &timer, const QString &agent, const QString &guard) {
    QSet<QString> sessions, seen;
    observer::sessionsForOwner(observer::request(timer, agent, "agentd.sock", {{"type", "list"}}), sessions);
    const auto reply =
        observer::request(timer, guard, "guard.sock", {{"op", "pending_approvals"}}).toObject();
    const auto rows = reply.value("approvals");
    if (reply.value("type") != "pending" || !rows.isArray() || rows.toArray().size() > 256)
        throw std::runtime_error("Invalid pending response");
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
        // Unsupported or opaque actions can be denied. Never authorize a truncated preview.
        static const QSet<QString> kinds{"fs.read",   "fs.write",      "net.egress",
                                         "tool.exec", "inference.use", "gpu.use"};
        static const QRegularExpression safeTarget(R"(\A[A-Za-z0-9_.:/-]{1,160}\z)");
        const bool visible =
            safeTarget.match(target).hasMatch() && observer::label(target) == target && kinds.contains(kind);
        const bool clear = visible && action.size() == 3 &&
                           (args.isNull() || (args.isObject() && args.toObject().isEmpty()));
        items.append(QVariantMap{{"key", hash(row)},
                                 {"id", id},
                                 {"session", session},
                                 {"risk", risk},
                                 {"expires", expires},
                                 {"digest", digest},
                                 {"clear", clear},
                                 {"action", visible ? kind + "  ·  " + target : "Details withheld"}});
    }
    return items;
}

QVariantMap execute(QString agent, QString guard, QVariantMap selected, QString answer) {
    QElapsedTimer timer;
    timer.start();
    try {
        const auto rows = pending(timer, agent, guard);
        if (selected.isEmpty())
            return {{"items", rows},
                    {"status", rows.isEmpty() ? "No pending requests for visible sessions"
                                              : "Review each request before deciding"}};
        if (!rows.contains(selected) ||
            selected.value("expires").toLongLong() <= QDateTime::currentSecsSinceEpoch() ||
            (answer == "approve" && !selected.value("clear").toBool()))
            return {{"status", "Request expired or changed. Refresh to review."}};
        const QJsonObject response{{"schema", schema},
                                   {"approval_id", selected.value("id").toString()},
                                   {"digest", selected.value("digest").toString()},
                                   {"scope", "once"},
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
            return {{"status",
                     answer == "approve" ? "Guard confirmed one-time approval" : "Guard confirmed denial"}};
    } catch (const std::exception &) {
        // A lost reply may follow a successful write. Never retry automatically.
    }
    return {{"status", selected.isEmpty() ? "Guard unavailable or invalid request"
                                          : "Decision unconfirmed. Check Guard before proceeding."}};
}
} // namespace

Approvals::Approvals(QString agent, QString guard) : m_agent(agent), m_guard(guard) {
    connect(&m_task, &QFutureWatcher<QVariantMap>::finished, this, [this] {
        const auto result = m_task.result();
        m_items = result.value("items").toList();
        m_items.removeIf(
            [this](const QVariant &v) { return m_submitted.contains(v.toMap().value("id").toString()); });
        m_status = result.value("status").toString();
        if (m_submitted.size() >= 4096 && result.contains("items")) {
            m_items.clear();
            m_status = "Decision limit reached. Check Guard before restarting Observer.";
        } else if (m_items.isEmpty() && !result.value("items").toList().isEmpty()) {
            m_status = "Already submitted. Check Guard for the outcome.";
        }
        m_busy = false;
        emit changed();
    });
}
void Approvals::start(QVariantMap item, QString answer) {
    m_busy = true;
    m_items.clear();
    m_status = "Checking with Guard…";
    m_task.setFuture(QtConcurrent::run(execute, m_agent, m_guard, item, answer));
    emit changed();
}
void Approvals::refresh() {
    if (!m_busy && !m_guard.isEmpty())
        start();
}
void Approvals::submit(const QString &key, const QString &answer) {
    if (m_busy || (answer != "approve" && answer != "deny"))
        return;
    for (const auto &value : std::as_const(m_items)) {
        const auto item = value.toMap();
        if (item.value("key").toString() != key)
            continue;
        const auto id = item.value("id").toString();
        if (m_submitted.contains(id) || m_submitted.size() >= 4096)
            return;
        m_submitted.insert(id);
        start(item, answer);
        return;
    }
}
