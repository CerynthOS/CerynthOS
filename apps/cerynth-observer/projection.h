#pragma once
#include <QJsonArray>
#include <QJsonObject>
#include <QRegularExpression>
#include <QSet>
#include <QUuid>
#include <QVariant>
#include <stdexcept>
#include <unistd.h>
#include <utility>

namespace observer {
inline bool validId(const QString &id) {
    const QUuid uuid(id);
    return !uuid.isNull() && uuid.toString(QUuid::WithoutBraces) == id;
}

inline QString label(const QJsonValue &value) {
    static const QRegularExpression sensitive(
        R"([\p{Cc}\p{Cf}]|(?:/home/|/Users/|://|(?:[a-z]:\\)|(?:[\w.+-]+@[\w.-]+)|(?:\d{1,3}\.){3}\d{1,3}|xox[baprs]-|private[_-]?key|(?:secret|token|passw(?:or)?d|api[_-]?key|authorization)(?:\s*[:=]|\s+)|bearer\s|\bsk-|gh[pousr]_|github_pat_|AKIA))",
        QRegularExpression::CaseInsensitiveOption);
    const auto text = value.toString().trimmed();
    if (text.isEmpty() || text.toUtf8().size() > 256 || sensitive.match(text).hasMatch())
        return QStringLiteral("[redacted]");
    return text;
}

inline QVariantMap numbers(const QJsonObject &object, std::initializer_list<const char *> keys);
// Only retain display fields. Workspace, environment and raw execution records stay out of QML.
inline QJsonArray sessionsForOwner(const QJsonValue &reply, QSet<QString> &ids,
                                   QHash<QString, QString> *parents = nullptr) {
    if (!reply.isArray() || reply.toArray().size() > 4096)
        throw std::runtime_error("Invalid session inventory");
    // Never resolve conflicting owner records by whichever row appeared first.
    QSet<QString> foreign;
    for (const auto &value : reply.toArray()) {
        const auto row = value.toObject();
        if (row.value("owner_uid").toInteger(-1) != ::getuid())
            foreign.insert(row.value("id").toString());
    }
    QJsonArray result;
    for (const auto &value : reply.toArray()) {
        const auto row = value.toObject();
        const auto id = row.value("id").toString();
        const auto spec = row.value("spec").toObject();
        if (!validId(id) || ids.contains(id) || foreign.contains(id) || !spec.value("name").isString() ||
            !row.value("state").isString())
            continue;
        ids.insert(id);
        const auto parent = spec.value("runtime").toObject().value("parent_id");
        if (parents && !parent.isUndefined() && !parent.isNull())
            parents->insert(id, parent.toString());
        const auto budget = spec.value("runtime").toObject().value("budget").toObject();
        const auto requested = numbers(
            budget, {"memory_max_bytes", "gpu_memory_bytes", "tasks_max", "cpu_quota_micros_per_second"});
        const QJsonObject fields{{"name", label(spec.value("name"))},
                                 {"harness", label(spec.value("harness"))}};
        result.append(QJsonObject{{"id", id},
                                  {"spec", fields},
                                  {"budget", QJsonObject::fromVariantMap(requested)},
                                  {"state", label(row.value("state"))},
                                  {"created_at_ms", row.value("created_at_ms").toInteger(-1)},
                                  {"updated_at_ms", row.value("updated_at_ms").toInteger(-1)},
                                  {"boundary", label(row.value("boundary"))}});
    }
    return result;
}
constexpr qint64 maxSafe = 9007199254740991LL;
inline bool count(const QJsonValue &v) {
    const auto n = v.toInteger(-1);
    return n >= 0 && n <= maxSafe;
}

inline QVariantMap numbers(const QJsonObject &object, std::initializer_list<const char *> keys) {
    QVariantMap result;
    for (auto key : keys)
        if (count(object.value(key)))
            result[key] = object.value(key).toInteger();
    return result;
}

inline QVariantMap accounting(const QJsonObject &object, const QString &session) {
    // Today's agentd returns unversioned, request-scoped accounting.
    if ((object.contains("schema_version") && object.value("schema_version").toInt() != 1) ||
        (object.contains("session_id") && object.value("session_id").toString() != session))
        return {};
    auto data =
        numbers(object, {"memory_current_bytes", "memory_peak_bytes", "memory_max_bytes", "tasks_current"});
    const auto cpu = numbers(object.value("cpu_stat").toObject(), {"usage_usec"});
    if (!cpu.isEmpty())
        data["cpu_stat"] = cpu;
    if (!data.isEmpty())
        data["schema_version"] = 1;
    return data;
}

// Cursor advances only through valid service events. Discard unknown attributes at the boundary.
inline bool mergeEvents(QVariantList &rows, const QString &id, const QJsonObject &batch, quint64 &cursor) {
    static const QRegularExpression code(R"(\A[a-z][a-z0-9_.-]{0,63}\z)");
    static const QSet<QString> categories{"session", "resource", "inference", "security", "tool"};
    const auto input = batch.value("events");
    const auto end = batch.value("last_sequence");
    if (!input.isArray() || input.toArray().size() > 1024 || (!end.isNull() && !count(end)))
        return false;
    bool complete = true;
    QMap<quint64, QVariantMap> pending;
    QSet<QString> ids;
    for (const auto &row : std::as_const(rows)) {
        const auto retained = row.toMap();
        if (retained.value("session_id").toString() != id)
            continue;
        if (retained.value("category").toString() == "diagnostic")
            complete = false;
        ids.insert(retained.value("event_id").toString());
    }
    for (const auto &value : input.toArray()) {
        const auto e = value.toObject();
        const auto event = e.value("event_id").toString();
        const auto name = e.value("name").toString();
        const auto seq = e.value("sequence").toInteger(-1);
        const auto attrs = e.value("attributes");
        const auto source = attrs.toObject().value("source").toString("unknown");
        if (e.value("schema_version").toInt() != 1 || e.value("session_id").toString() != id ||
            !validId(event) || !validId(e.value("trace_id").toString()) || !count(e.value("timestamp_ms")) ||
            seq < 1 || seq > end.toInteger() || !categories.contains(e.value("category").toString()) ||
            !code.match(name).hasMatch() || label(name) != name ||
            (!attrs.isUndefined() && !attrs.isObject()) ||
            (attrs.toObject().contains("source") && !attrs.toObject().value("source").isString()) ||
            (source != "runtime" && source != "harness_report" && source != "unknown")) {
            complete = false;
            continue;
        }
        if (quint64(seq) <= cursor || pending.contains(seq) || ids.contains(event)) {
            complete = false;
            continue;
        }
        ids.insert(event);
        QVariantMap item{{"attributes", QVariantMap{{"source", source}}}};
        for (auto key : {"event_id", "trace_id", "schema_version", "sequence", "timestamp_ms", "category",
                         "session_id", "name"})
            item[key] = e.value(key).toVariant();
        pending.insert(seq, item);
    }
    for (auto it = pending.cbegin(); it != pending.cend(); ++it) {
        if (it.key() != cursor + 1) {
            complete = false;
            rows.append(QVariantMap{{"name", "event_retention_gap"},
                                    {"category", "diagnostic"},
                                    {"session_id", id},
                                    {"attributes", QVariantMap{{"source", "consumer"}}}});
        }
        rows.append(it.value());
        cursor = it.key();
        while (rows.size() > 512) {
            rows.removeFirst();
            complete = false;
        }
    }
    return complete && cursor == quint64(end.toInteger());
}
// Render each owned session once, even in a malformed graph. Never include a missing parent's ID.
inline QVariantList agentTree(const QJsonArray &rows, const QSet<QString> &ids,
                              const QHash<QString, QString> &parents) {
    QHash<QString, QStringList> children;
    QHash<QString, QJsonObject> byId;
    QStringList roots;
    for (const auto &v : rows) {
        const auto row = v.toObject();
        const auto id = row.value("id").toString();
        byId.insert(id, row);
        if (ids.contains(parents.value(id)))
            children[parents.value(id)].append(id);
        else
            roots.append(id);
    }
    QVariantList result;
    QSet<QString> visited;
    auto visit = [&](const QString &root, bool cycle) {
        QList<QPair<QString, int>> stack{{root, 0}};
        while (!stack.isEmpty()) {
            const auto [id, depth] = stack.takeLast();
            if (visited.contains(id))
                continue;
            visited.insert(id);
            const auto row = byId.value(id);
            const auto parent = parents.value(id);
            QVariantMap item{{"id", id},
                             {"name", row.value("spec").toObject().value("name").toString()},
                             {"state", row.value("state").toString()},
                             {"depth", depth},
                             {"cycle", cycle},
                             {"missing", parents.contains(id) && !ids.contains(parent)}};
            if (ids.contains(parent))
                item["parentId"] = parent;
            result.append(item);
            const auto links = children.value(id);
            for (auto it = links.crbegin(); it != links.crend(); ++it)
                stack.append(qMakePair(*it, depth + 1));
        }
    };
    for (const auto &id : roots)
        visit(id, false);
    // Unreached components contain a cycle. Walk upstream first to find a cycle member.
    for (const auto &v : rows) {
        auto id = v.toObject().value("id").toString();
        if (visited.contains(id))
            continue;
        QSet<QString> path;
        while (!path.contains(id)) {
            path.insert(id);
            id = parents.value(id);
        }
        visit(id, true);
    }
    return result;
}
} // namespace observer
