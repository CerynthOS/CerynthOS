import QtQuick

// Synthetic agents, approvals, models and terminal output with the same
// interfaces as the real Monitor, Approvals and Controller. Used by --demo,
// screenshots and tests. Nothing here talks to a service.
QtObject {
    id: demo
    readonly property real now: Date.now()
    property var sessions: [
        {
            id: "5b1f2c0a-1111-4111-8111-000000000001",
            spec: {
                name: "Repository review",
                harness: "opencode"
            },
            state: "running",
            boundary: "bubblewrap_systemd",
            load: 0.62,
            created_at_ms: now - 42 * 60000,
            updated_at_ms: now - 20000,
            budget: {
                memory_max_bytes: 4294967296,
                cpu_quota_micros_per_second: 2000000,
                tasks_max: 256,
                gpu_memory_bytes: 0
            }
        },
        {
            id: "5b1f2c0a-2222-4222-8222-000000000002",
            spec: {
                name: "Docs writer",
                harness: "claude_code"
            },
            state: "waiting_for_approval",
            boundary: "bubblewrap_systemd",
            load: 0.35,
            created_at_ms: now - 18 * 60000,
            updated_at_ms: now - 5000,
            budget: {
                memory_max_bytes: 2147483648,
                cpu_quota_micros_per_second: 1000000,
                tasks_max: 128,
                gpu_memory_bytes: 0
            }
        },
        {
            id: "5b1f2c0a-3333-4333-8333-000000000003",
            spec: {
                name: "Test fixer",
                harness: "hermes"
            },
            state: "waiting_for_inference",
            boundary: "bubblewrap_systemd",
            load: 0.48,
            created_at_ms: now - 9 * 60000,
            updated_at_ms: now - 1000,
            budget: {
                memory_max_bytes: 6442450944,
                cpu_quota_micros_per_second: null,
                tasks_max: 256,
                gpu_memory_bytes: 5368709120
            }
        },
        {
            id: "5b1f2c0a-4444-4444-8444-000000000004",
            spec: {
                name: "Dependency audit",
                harness: "codex"
            },
            state: "running",
            boundary: "bubblewrap_systemd",
            load: 0.28,
            created_at_ms: now - 64 * 60000,
            updated_at_ms: now - 60000,
            budget: {
                memory_max_bytes: 1073741824,
                cpu_quota_micros_per_second: 500000,
                tasks_max: 64,
                gpu_memory_bytes: 0
            }
        },
        {
            id: "5b1f2c0a-5555-4555-8555-000000000005",
            spec: {
                name: "Nightly build",
                harness: "generic_pty"
            },
            state: "failed",
            boundary: "bubblewrap_systemd",
            load: 0,
            created_at_ms: now - 180 * 60000,
            updated_at_ms: now - 95 * 60000,
            budget: {
                memory_max_bytes: 2147483648,
                cpu_quota_micros_per_second: 1000000,
                tasks_max: 128,
                gpu_memory_bytes: 0
            }
        }
    ]
    readonly property QtObject backend: QtObject {
        property string selectedSession: ""
        property string peerSession: ""
        property bool refreshing: false
        function refresh() {
        }
        readonly property var data: ({
                stale: false,
                updatedAt: new Date().toISOString(),
                sessions: demo.sessions,
                events: demo.events,
                agents: demo.sessions.map((s, i) => ({
                            id: s.id,
                            name: s.spec.name,
                            state: s.state,
                            depth: i === 2 ? 1 : 0,
                            parentId: i === 2 ? demo.sessions[0].id : ""
                        })),
                resources: {
                    hierarchy_enabled: true,
                    pressure_blocks_new_work: false
                },
                accounting: demo.accountingFor(selectedSession),
                models: [
                    {
                        name: "qwen3:8b",
                        size: 5225000000
                    },
                    {
                        name: "qwen3-coder:30b",
                        size: 18600000000
                    },
                    {
                        name: "llama3.2:3b",
                        size: 2019000000
                    },
                    {
                        name: "nomic-embed-text",
                        size: 274000000
                    }
                ],
                adapters: [
                    {
                        name: "generic-pty",
                        installed: true,
                        version: "",
                        authentication: ""
                    },
                    {
                        name: "opencode",
                        installed: true,
                        version: "0.9.4",
                        authentication: "logged in"
                    },
                    {
                        name: "hermes",
                        installed: true,
                        version: "0.4.1",
                        authentication: "local"
                    },
                    {
                        name: "codex",
                        installed: true,
                        version: "1.2.0",
                        authentication: "logged in"
                    },
                    {
                        name: "claude",
                        installed: true,
                        version: "2.1.3",
                        authentication: "logged in"
                    }
                ],
                inference: {
                    active_requests: 2,
                    admitted_and_waiting_requests: 1,
                    model_residency_holds: 1
                },
                devices: [
                    {
                        name: "Intel Arc A770",
                        used_bytes: 7180648448,
                        total_bytes: 17179869184,
                        utilization_percent: 41
                    }
                ],
                jobs: [
                    {
                        state: "admitted",
                        request: {
                            memory_bytes: 5368709120,
                            priority: 10,
                            session_id: demo.sessions[2].id
                        }
                    }
                ]
            })
    }
    function accountingFor(id) {
        const s = sessions.find(x => x.id === id);
        if (!s || s.state === "failed" || s.state === "cancelled")
            return null;
        return {
            memory_current_bytes: Math.round(s.budget.memory_max_bytes * (0.2 + s.load * 0.6)),
            memory_peak_bytes: Math.round(s.budget.memory_max_bytes * (0.3 + s.load * 0.6)),
            memory_max_bytes: s.budget.memory_max_bytes,
            cpu_stat: {
                usage_usec: Math.round((now - s.created_at_ms) * 1000 * s.load * 0.4)
            },
            tasks_current: Math.round(8 + s.load * 40)
        };
    }
    property var events: [
        {
            session_id: sessions[1].id,
            sequence: 41,
            category: "security",
            name: "guard_approval_requested",
            timestamp_ms: now - 5000,
            attributes: {
                source: "guard"
            }
        },
        {
            session_id: sessions[0].id,
            sequence: 212,
            category: "tool",
            name: "harness_tool_completed",
            timestamp_ms: now - 20000,
            attributes: {
                source: "opencode"
            }
        },
        {
            session_id: sessions[2].id,
            sequence: 88,
            category: "inference",
            name: "inference_admitted",
            timestamp_ms: now - 31000,
            attributes: {
                source: "inferenced"
            }
        },
        {
            session_id: sessions[0].id,
            sequence: 211,
            category: "tool",
            name: "harness_tool_started",
            timestamp_ms: now - 44000,
            attributes: {
                source: "opencode"
            }
        },
        {
            session_id: sessions[3].id,
            sequence: 19,
            category: "lifecycle",
            name: "process_started",
            timestamp_ms: now - 64 * 60000,
            attributes: {
                source: "agentd"
            }
        },
        {
            session_id: sessions[4].id,
            sequence: 7,
            category: "lifecycle",
            name: "process_failed",
            timestamp_ms: now - 95 * 60000,
            attributes: {
                source: "agentd"
            }
        }
    ]
    readonly property QtObject guard: QtObject {
        property bool busy: false
        property string status: "Review each request before deciding"
        property var paused: ({})
        property var items: [
            {
                key: "demo-1",
                id: "a7c1d1e2-0000-4000-8000-000000000001",
                session: demo.sessions[1].id,
                kind: "git.push",
                target: "origin/main",
                action: "git.push  origin/main",
                args: "{\n    \"remote\": \"origin\",\n    \"refspec\": \"refs/heads/docs-refresh:refs/heads/main\",\n    \"commits\": 3\n}",
                task: "refresh-docs",
                scopable: true,
                risk: "medium",
                expires: Date.now() / 1000 + 240,
                clear: true
            },
            {
                key: "demo-2",
                id: "a7c1d1e2-0000-4000-8000-000000000002",
                session: demo.sessions[0].id,
                kind: "net.egress",
                target: "registry.npmjs.org:443",
                action: "net.egress  registry.npmjs.org:443",
                args: "",
                task: "",
                scopable: true,
                risk: "low",
                expires: Date.now() / 1000 + 180,
                clear: true
            }
        ]
        property var grants: [
            {
                id: "g-1",
                session: demo.sessions[0].id,
                kind: "fs.read",
                target: "docs/*",
                scope: "session",
                uses: 14,
                expires: Date.now() / 1000 + 1800
            },
            {
                id: "g-2",
                session: demo.sessions[3].id,
                kind: "net.egress",
                target: "*.pypi.org:443",
                scope: "task",
                uses: 3,
                expires: Date.now() / 1000 + 900
            }
        ]
        function refresh() {
        }
        function decide(key, answer, scope) {
            const item = items.find(i => i.key === key);
            items = items.filter(i => i.key !== key);
            if (!item)
                return;
            if (answer === "approve" && scope !== "once")
                grants = grants.concat([
                    {
                        id: "g-" + key,
                        session: item.session,
                        kind: item.kind,
                        target: item.target,
                        scope: scope,
                        uses: 1,
                        expires: Date.now() / 1000 + 3600
                    }
                ]);
            status = answer === "approve" ? (scope === "once" ? "Approved once" : "Approved for this " + scope) : "Denied";
            demo.setState(item.session, "running");
        }
        function submit(key, answer) {
            decide(key, answer, "once");
        }
        function submitScoped(key, answer, scope) {
            decide(key, answer, scope);
        }
        function revokeGrant(id) {
            grants = grants.filter(g => g.id !== id);
            status = "Grant revoked";
        }
        function pause(id) {
            const p = Object.assign({}, paused);
            p[id] = "Paused";
            paused = p;
            demo.setState(id, "paused");
            status = "Paused";
        }
        function resume(id) {
            const p = Object.assign({}, paused);
            delete p[id];
            paused = p;
            demo.setState(id, "running");
            status = "Resumed";
        }
    }
    readonly property QtObject controller: QtObject {
        property bool busy: false
        property string status: ""
        property string terminalSession: ""
        property string terminalStatus: ""
        property string terminal: ""
        readonly property string defaultWorkspace: "/home/you/code/cerynth"
        readonly property var harnesses: ["generic_pty", "opencode", "hermes", "codex", "claude_code"]
        signal launched(string session)
        function launch(name, harness, workspace, command, model, prompt, budget) {
            const id = "5b1f2c0a-9999-4999-8999-" + String(Date.now()).slice(-12).padStart(12, "0");
            demo.sessions = demo.sessions.concat([
                {
                    id: id,
                    spec: {
                        name: name,
                        harness: harness
                    },
                    state: "running",
                    boundary: "bubblewrap_systemd",
                    load: 0.4,
                    created_at_ms: Date.now(),
                    updated_at_ms: Date.now(),
                    budget: {
                        memory_max_bytes: (parseInt(budget?.memoryMiB) || 2048) * 1048576,
                        cpu_quota_micros_per_second: null,
                        tasks_max: 128,
                        gpu_memory_bytes: 0
                    }
                }
            ]);
            status = "Started " + name;
            launched(id);
        }
        function stop(id) {
            demo.setState(id, "cancelled");
            status = "Stopped";
        }
        function cleanup(id) {
            demo.sessions = demo.sessions.filter(s => s.id !== id);
            status = "Cleaned up";
        }
        function attach(id) {
            terminalSession = id;
            terminalStatus = "Attached";
            const s = demo.sessions.find(x => x.id === id);
            terminal = demo.transcript(s ? s.spec.name : "");
        }
        function detach() {
            terminalSession = "";
            terminal = "";
        }
        function send(line) {
            terminal += line + "\n" + (line.startsWith("git") ? "On branch docs-refresh\nnothing to commit, working tree clean\n" : "ok\n") + "$ ";
        }
        function interrupt() {
            terminal += "^C\n$ ";
        }
    }
    function setState(id, state) {
        sessions = sessions.map(s => s.id === id ? Object.assign({}, s, {
                state: state
            }) : s);
    }
    function transcript(name) {
        return "cerynth · " + name + " · sandbox bubblewrap\n" + "$ cargo test -q\n" + "running 68 tests\n" + "....................................................................\n" + "test result: ok. 68 passed; 0 failed; 0 ignored\n\n" + "$ git diff --stat\n" + " crates/cerynth-security/src/confine.rs | 12 ++++++++----\n" + " docs/security/STATUS.md                |  2 ++\n" + " 2 files changed, 10 insertions(+), 4 deletions(-)\n" + "$ ";
    }
}
