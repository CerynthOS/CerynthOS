#include "monitor.h"
#include "projection.h"
#include "transport.h"
#include <QDateTime>
#include <QDir>
#include <QElapsedTimer>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QLocalSocket>
#include <QtConcurrent>
#include <stdexcept>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

namespace {
QVariantMap collect(const QString &agent, const QString &inference, const QString &selected,
                    const QString &peer, const QMap<QString, quint64> &oldCursors,
                    const QVariantList &oldEvents, int offset, bool catalog) {
    QElapsedTimer cycle;
    cycle.start();
    auto query = [&](const QString &dir, const QString &name, const QJsonObject &op) {
        return observer::request(cycle, dir, name, op);
    };
    QVariantMap output{{"updatedAt", QDateTime::currentDateTimeUtc().toString(Qt::ISODate)},
                       {"stale", false},
                       {"readOnly", true}};
    auto cursors = oldCursors;
    QVariantList events = oldEvents;
    try {
        const auto inventory = query(agent, "agentd.sock", {{"type", "list"}});
        QSet<QString> live;
        QHash<QString, QString> parents;
        const auto sessions = observer::sessionsForOwner(inventory, live, &parents);
        output["agents"] = observer::agentTree(sessions, live, parents);
        output["sessions"] = sessions.toVariantList();
        output["incompleteSessions"] = sessions.size() != inventory.toArray().size();
        output["inventoryIds"] = QStringList(live.values());
        events.removeIf(
            [&](const QVariant &v) { return !live.contains(v.toMap().value("session_id").toString()); });
        bool partial = false;
        int observed = 0;
        for (auto it = cursors.begin(); it != cursors.end();) {
            if (!live.contains(it.key()))
                it = cursors.erase(it);
            else
                ++it;
        }
        for (qsizetype index = 0; index < sessions.size(); ++index) {
            const auto value = sessions.at((index + offset) % sessions.size());
            const auto session = value.toObject();
            const auto id = session.value("id").toString();
            // Bound the work per refresh. Selected session wins; remaining
            // cursors are retained and never represented as a complete audit.
            if (id != selected && observed >= 8)
                continue;
            try {
                const auto response = query(agent, "agentd.sock",
                                            {{"type", "events"},
                                             {"id", id},
                                             {"after", static_cast<qint64>(cursors.value(id, 0))}})
                                          .toObject();
                if (!observer::mergeEvents(events, id, response, cursors[id]))
                    partial = true;
            } catch (const observer::ReadRejected &) {
                // A single denied history must not hide other sessions or leave revoked events visible.
                partial = true;
                events.removeIf(
                    [&](const QVariant &v) { return v.toMap().value("session_id").toString() == id; });
                cursors.remove(id);
            }
            ++observed;
        }
        output["eventsPartial"] = partial || sessions.size() > observed || events.size() >= 512;
        output["pollOffset"] = sessions.isEmpty() ? 0 : (offset + 8) % sessions.size();
        while (events.size() > 512)
            events.removeFirst();
        output["events"] = events;
        QVariantMap encoded;
        for (auto it = cursors.cbegin(); it != cursors.cend(); ++it)
            encoded[it.key()] = it.value();
        output["cursors"] = encoded;
        try {
            const auto resources = query(agent, "agentd.sock", {{"type", "resource_view"}}).toObject();
            QVariantMap details;
            for (auto key : {"hierarchy_enabled", "pressure_blocks_new_work"})
                if (resources.value(key).isBool())
                    details[key] = resources.value(key).toBool();
            output["resources"] = details;
        } catch (const std::exception &) {
            output["resourcesUnavailable"] = true;
        }
        try {
            const auto gpu = query(agent, "agentd.sock", {{"type", "gpu_jobs"}}).toObject();
            if (!gpu.value("devices").isObject() || !gpu.value("jobs").isObject())
                throw std::runtime_error("Invalid GPU report");
            QVariantList devices, jobs;
            for (const auto &value : gpu.value("devices").toObject()) {
                if (devices.size() >= 64) {
                    output["gpuPartial"] = true;
                    break;
                }
                const auto raw = value.toObject();
                if (!raw.value("name").isString())
                    continue;
                auto device = observer::numbers(raw, {"used_bytes", "total_bytes", "utilization_percent"});
                if (device.value("utilization_percent").toLongLong() > 100)
                    device.remove("utilization_percent");
                device["name"] = observer::label(raw.value("name"));
                devices.append(device);
            }
            for (const auto &value : gpu.value("jobs").toObject()) {
                if (jobs.size() >= 512) {
                    output["gpuPartial"] = true;
                    break;
                }
                const auto job = value.toObject();
                const auto request = job.value("request").toObject();
                const auto id = request.value("session_id").toString();
                if (!live.contains(id) || !job.value("state").isString())
                    continue;
                auto fields = observer::numbers(request, {"memory_bytes"});
                fields["session_id"] = id;
                const auto priority = request.value("priority").toInteger(observer::maxSafe);
                if (priority >= INT32_MIN && priority <= INT32_MAX)
                    fields["priority"] = priority;
                jobs.append(QVariantMap{{"state", observer::label(job.value("state"))}, {"request", fields}});
            }
            output["devices"] = devices;
            output["jobs"] = jobs;
            if (gpu.value("pressure_blocked").isBool())
                output["gpuPressureBlocked"] = gpu.value("pressure_blocked").toBool();
        } catch (const std::exception &) {
            output["gpuUnavailable"] = true;
        }
        if (catalog && cycle.elapsed() < 1500) {
            // Models and harnesses change rarely; read them on a slower cadence
            // with a short budget so a slow model backend never stalls the view.
            output["catalog"] = true;
            const auto optional = [&](const char *type) -> QJsonValue {
                const auto envelope = observer::exchange(cycle, agent, "agentd.sock", {{"type", type}}, 2800);
                const auto result = envelope.value("result").toObject();
                if (envelope.value("version").toInt() != 1 || !result.contains("Ok"))
                    throw std::runtime_error(
                        result.value("Err").toString("unavailable").left(120).toStdString());
                return result.value("Ok");
            };
            try {
                QVariantList models;
                for (const auto &value : optional("models").toArray()) {
                    const auto model = value.toObject();
                    if (models.size() >= 64)
                        break;
                    models.append(QVariantMap{{"name", observer::label(model.value("name"))},
                                              {"size", observer::numbers(model, {"size"}).value("size")}});
                }
                output["models"] = models;
            } catch (const std::exception &error) {
                output["modelsError"] = QString::fromUtf8(error.what());
            }
            try {
                QVariantList adapters;
                for (const auto &value : optional("adapters").toArray()) {
                    const auto adapter = value.toObject();
                    if (adapters.size() >= 16)
                        break;
                    const auto name = adapter.value("name").toString(adapter.value("kind").toString());
                    adapters.append(QVariantMap{
                        {"name", observer::label(name)},
                        {"installed",
                         adapter.contains("installed") ? adapter.value("installed").toBool() : true},
                        {"version", observer::label(adapter.value("version"))},
                        {"authentication", observer::label(adapter.value("authentication"))}});
                }
                output["adapters"] = adapters;
            } catch (const std::exception &) {
                output["adaptersUnavailable"] = true;
            }
        }
        if (live.contains(peer) && peer != selected && live.contains(selected)) {
            try {
                const auto sample = observer::accounting(
                    query(agent, "agentd.sock", {{"type", "resource_accounting"}, {"id", peer}}).toObject(),
                    peer);
                if (!sample.isEmpty())
                    output["peerAccounting"] = sample;
                else
                    output["peerUnavailable"] = true;
            } catch (const std::exception &) {
                output["peerUnavailable"] = true;
            }
        }
        if (live.contains(selected)) {
            try {
                const auto sample = observer::accounting(
                    query(agent, "agentd.sock", {{"type", "resource_accounting"}, {"id", selected}})
                        .toObject(),
                    selected);
                if (sample.isEmpty())
                    output["accountingUnavailable"] = true;
                else
                    output["accounting"] = sample;
            } catch (const std::exception &) {
                output["accountingUnavailable"] = true;
            }
        }
    } catch (const std::exception &error) {
        output["stale"] = true;
        output["agentError"] = QString::fromUtf8(error.what());
    }
    if (!inference.isEmpty()) {
        try {
            const auto health = query(inference, "control.sock", {{"type", "health"}}).toObject();
            auto status = observer::numbers(
                health, {"active_requests", "admitted_and_waiting_requests", "model_residency_holds"});
            status["admission_pressure"] =
                observer::numbers(health.value("admission_pressure").toObject(), {"version"});
            if (status.size() == 1 && status.value("admission_pressure").toMap().isEmpty())
                throw std::runtime_error("Invalid inference health");
            output["inference"] = status;
            const auto samples =
                query(inference, "control.sock", {{"type", "metrics"}}).toObject().value("samples").toArray();
            const auto allowed = output.value("inventoryIds").toStringList();
            QVariantList metrics;
            for (const auto &value : samples) {
                if (metrics.size() >= 256)
                    break;
                const auto sample = value.toObject();
                if (!allowed.contains(sample.value("session_id").toString()))
                    continue;
                const auto fields = sample.value("metrics").toObject();
                QVariantMap numbers = observer::numbers(fields, {"generated_tokens"});
                for (auto key : {"queue_ms", "request_ms", "ttft_ms", "tokens_per_second"}) {
                    const auto n = fields.value(key).toDouble(-1);
                    if (n >= 0 && n <= observer::maxSafe)
                        numbers[key] = n;
                }
                if (!numbers.isEmpty())
                    metrics.append(numbers);
            }
            output["metrics"] = QVariantMap{{"samples", metrics}};
        } catch (const std::exception &) {
            output["inferenceUnavailable"] = true;
        }
    }
    if (cycle.elapsed() >= 3500) {
        output["stale"] = true;
        output["agentError"] = "Refresh deadline exceeded";
    }
    return output;
}
} // namespace

Monitor::Monitor(QString agent, QString inference, QObject *parent)
    : QObject(parent), m_agentDirectory(std::move(agent)), m_inferenceDirectory(std::move(inference)) {
    connect(&m_watcher, &QFutureWatcher<QVariantMap>::finished, this, [this] {
        m_busy = false;
        if (m_requested != m_revision) {
            refresh();
            return;
        }
        auto next = m_watcher.result();
        if (next.value("stale").toBool()) {
            // Drop cached data after revocation, disconnect or invalid service responses.
            m_data = {{"stale", true},
                      {"agentError", next.value("agentError")},
                      {"readOnly", true},
                      {"sessions", QVariantList{}},
                      {"events", QVariantList{}}};
            m_cursors.clear();
        } else {
            if (!next.value("inventoryIds").toStringList().contains(m_selected))
                m_selected.clear();
            if (m_selected.isEmpty() || !next.value("inventoryIds").toStringList().contains(m_peer))
                m_peer.clear();
            next.remove("inventoryIds");
            if (!next.take("catalog").toBool())
                for (auto key : {"models", "modelsError", "adapters", "adaptersUnavailable"})
                    if (m_data.contains(key))
                        next[key] = m_data.value(key);
            m_data = next;
            m_cursors.clear();
            const auto encoded = next.value("cursors").toMap();
            for (auto it = encoded.cbegin(); it != encoded.cend(); ++it)
                m_cursors[it.key()] = it.value().toULongLong();
        }
        emit changed();
    });
    m_data = {{"stale", true}, {"sessions", QVariantList{}}, {"events", QVariantList{}}, {"readOnly", true}};
    connect(&m_timer, &QTimer::timeout, this, &Monitor::refresh);
    m_timer.start(2000);
    QTimer::singleShot(0, this, &Monitor::refresh);
}
Monitor::~Monitor() {
    m_timer.stop();
    m_watcher.waitForFinished();
}
void Monitor::setSelectedSession(const QString &session) {
    if ((!session.isEmpty() && !observer::validId(session)) || m_selected == session)
        return;
    ++m_revision;
    m_selected = session;
    if (m_peer == session || session.isEmpty())
        m_peer.clear();
    m_data.remove("peerAccounting");
    m_data.remove("peerUnavailable");
    m_data.remove("accounting");
    m_data.remove("accountingUnavailable");
    emit changed();
    refresh();
}
void Monitor::setPeerSession(const QString &session) {
    if (m_peer == session || (!session.isEmpty() &&
                              (!observer::validId(session) || session == m_selected || m_selected.isEmpty())))
        return;
    ++m_revision;
    m_peer = session;
    m_data.remove("peerUnavailable");
    m_data.remove("peerAccounting");
    emit changed();
    refresh();
}
void Monitor::refresh() {
    if (m_busy)
        return;
    m_busy = true;
    m_requested = m_revision;
    const bool catalog = !m_catalog.isValid() || m_catalog.elapsed() > 30000 ||
                         !(m_data.contains("models") || m_data.contains("modelsError"));
    if (catalog)
        m_catalog.start();
    m_watcher.setFuture(QtConcurrent::run(collect, m_agentDirectory, m_inferenceDirectory, m_selected, m_peer,
                                          m_cursors, m_data.value("events").toList(),
                                          m_data.value("pollOffset", 0).toInt(), catalog));
    emit changed();
}
