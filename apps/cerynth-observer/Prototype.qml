import QtQuick

Main {
    id: demo
    title: "Cerynth Observer · Prototype"
    prototypeMode: true
    backend: QtObject {
        id: fixture
        property string selectedSession: ""
        property string peerSession: ""
        onSelectedSessionChanged: {
            if (!selectedSession || selectedSession === peerSession)
                peerSession = "";
        }
        readonly property bool refreshing: false
        property bool paused: false
        readonly property var data: ({
                stale: false,
                sessions: [
                    {
                        id: "11111111-1111-4111-8111-111111111111",
                        spec: {
                            name: "Workspace review",
                            harness: "generic_pty"
                        },
                        created_at_ms: 1767225600000,
                        updated_at_ms: 1767225630000,
                        budget: {
                            memory_max_bytes: 268435456,
                            cpu_quota_micros_per_second: 500000,
                            tasks_max: 32,
                            gpu_memory_bytes: 536870912
                        },
                        state: paused ? "paused" : "running",
                        boundary: "process_group"
                    },
                    {
                        id: "22222222-2222-4222-8222-222222222222",
                        spec: {
                            name: "Documentation check",
                            harness: "generic_pty"
                        },
                        created_at_ms: 1767225605000,
                        updated_at_ms: 1767225615000,
                        budget: {
                            memory_max_bytes: 134217728,
                            cpu_quota_micros_per_second: 250000,
                            tasks_max: 8,
                            gpu_memory_bytes: 0
                        },
                        state: "completed",
                        boundary: "process_group"
                    }
                ],
                agents: [
                    {
                        id: "11111111-1111-4111-8111-111111111111",
                        name: "Workspace review",
                        depth: 0,
                        state: paused ? "paused" : "running"
                    },
                    {
                        id: "22222222-2222-4222-8222-222222222222",
                        parentId: "11111111-1111-4111-8111-111111111111",
                        name: "Documentation check",
                        depth: 1,
                        state: "completed"
                    }
                ],
                events: [fixture.sampleEvent(fixture.firstId, "session.started", 0), fixture.sampleEvent(fixture.secondId, "session.completed", 1)],
                updatedAt: "Demo • synthetic measurements",
                resources: {
                    hierarchy_enabled: true,
                    pressure_blocks_new_work: false
                },
                accounting: fixture.sampleMetrics(fixture.selectedSession),
                peerAccounting: fixture.selectedSession && fixture.peerSession !== fixture.selectedSession ? fixture.sampleMetrics(fixture.peerSession) : null,
                inference: {
                    active_requests: 0,
                    admitted_and_waiting_requests: 0,
                    model_residency_holds: 0
                },
                gpuPressureBlocked: false,
                devices: [
                    {
                        name: "Demo GPU",
                        used_bytes: 1073741824,
                        total_bytes: 4294967296,
                        utilization_percent: 25
                    }
                ],
                jobs: [
                    {
                        state: "queued",
                        request: {
                            session_id: fixture.firstId,
                            memory_bytes: 536870912,
                            priority: 0
                        }
                    }
                ]
            })
        readonly property string firstId: "11111111-1111-4111-8111-111111111111"
        readonly property string secondId: "22222222-2222-4222-8222-222222222222"
        function sampleMetrics(sid: string): var {
            if (!sid)
                return null;
            const first = sid === firstId;
            return {
                schema_version: 1,
                memory_current_bytes: first ? 100663296 : 33554432,
                memory_peak_bytes: first ? 134217728 : 67108864,
                memory_max_bytes: first ? 268435456 : 134217728,
                cpu_stat: {
                    usage_usec: first ? 2640000 : 840000
                },
                tasks_current: first ? 4 : 0
            };
        }
        function sampleEvent(sid: string, name: string, ordinal: int): var {
            return {
                schema_version: 1,
                session_id: sid,
                sequence: 1,
                category: "session",
                name: name,
                attributes: {
                    source: "runtime"
                },
                timestamp_ms: 1767225600000 + ordinal * 15000,
                event_id: ordinal ? "33333333-3333-4333-8333-333333333333" : "44444444-4444-4444-8444-444444444444",
                trace_id: "55555555-5555-4555-8555-555555555555"
            };
        }
        function refresh() {
            paused = !paused;
        }
    }
}
