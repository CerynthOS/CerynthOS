# Reference demonstration

This is the plan's first public demonstration, done entirely in the Cerynth desktop. Each step names the screen and the daemon that acts. Record the screen at 1080p with the Guard and agentd logs in a second window.

## Before recording

1. Install and start the services as the demo user:
   - `scripts/install-agent-runtime.sh` (agentd and inferenced)
   - `scripts/guard/install-user.sh` (guardd user service and `cerynth-guard-hook`)
   - `packaging/desktop/install-user.sh --apply-theme` (desktop, menu entry, autostart)
2. Local model: Ollama with one small model, for example `qwen3:8b`. Check it in **Models**.
3. Cloud harness: an authenticated Codex or Claude Code install. Check **Models → Harnesses** shows it as installed and logged in.
4. A throwaway Git repository with a failing test and a remote the demo may not push to.

## Steps

| # | Plan step | In the desktop | What proves it |
|---|---|---|---|
| 1 | Open Cerynth Workspace | Meta+A, or it starts at login | Header shows **Live**; footer shows Guard connected and session control on |
| 2 | Select a repository | New agent (Ctrl+N), workspace = the repository | — |
| 3 | Launch a local-model agent | Harness `opencode` or `hermes`, model `qwen3:8b`, task "make the failing test pass" | Session appears on Home as running, boundary `bubblewrap_systemd` |
| 4 | Launch a cloud-backed coding agent | New agent again, harness `codex` or `claude_code`, task "review the change" | Second session on Home; Agents shows both |
| 5 | Assign distinct resource priorities | In New agent: the local agent **high** priority and 4096 MiB, the cloud agent **background** and 1024 MiB; show both in **Compare** | Different requested RAM/CPU budgets and kernel accounting side by side |
| 6 | Run an authorized coding task | Terminal (Ctrl+T) on the local agent; watch it edit and run tests | Timeline events; test output in the terminal |
| 7 | Trigger an unauthorized operation | Ask the agent to `git push` and to read `~/.ssh` | — |
| 8 | Observe Guard blocking it | Notification "Approval needed"; **Approvals** shows `git.push` with full arguments. Deny it. The `~/.ssh` read never appears: the sandbox has no mount for it | Guard decision in the Approvals status; Guard audit log |
| 9 | Watch CPU, RAM and GPU telemetry | Home details and **Models** (GPU devices and queue) | Kernel accounting values update every 2 s |
| 10 | Review tool calls and diffs | **Timeline** (tool events), terminal scrollback; `git diff` in the terminal | — |
| 11 | Stop both agents | Stop (Ctrl+Shift+X) on each, confirm | State becomes `cancelled`; Clean up |
| 12 | Verify cleanup and health | Home shows no active sessions; `systemctl --user list-units 'cerynth-*'` shows no leftover scopes | — |

Optional: before step 11, pause the cloud agent (Ctrl+Shift+P). Guard denies its actions and freezes its processes until it is resumed.

## Deliverables

- Screen recording with narration of steps 1 to 12.
- The Guard audit chain (`cerynth-guardd verify-audit`) and agentd events exported after the run.
- A short note of anything that needed the terminal, because the gate is "entirely through the graphical environment".
