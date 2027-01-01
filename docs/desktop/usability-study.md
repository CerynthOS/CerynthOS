# Usability study protocol

The plan's Person 4 track includes usability evaluation. This protocol is ready to run and needs 5 to 8 participants who write code with agents. No results exist yet.

## Setup

- CerynthOS development image, or an Arch/KDE host with `packaging/desktop/install-user.sh`.
- agentd, inferenced and guardd running; one local model; the reference repository from `reference-demo.md`.
- Screen and audio recording with consent. No personal data is collected beyond a participant number.

## Tasks (think aloud; no help unless stuck for 3 minutes)

1. Start an agent that fixes the failing test in the repository.
2. Watch what it is doing and tell us which command it ran last.
3. It asks to push to the remote. Decide, and explain why.
4. Allow it to read files under `docs/` for the rest of this session only, then take that permission back.
5. Pause the agent, then resume it.
6. Compare the memory use of two running agents.
7. Stop all agents and confirm nothing is left running.

## Measures

- Task success (complete, with help, failed) and time on task.
- Errors: wrong scope chosen, approving something the participant meant to deny, missing the pending request.
- Approval burden: prompts per task, and how many the participant called unnecessary.
- System Usability Scale after the session; three open questions (most confusing moment, missing control, trust in the approval screen).

## Analysis

Report per-task success rates and median times, SUS mean and range, and the list of issues ranked by severity (blocks task, causes error, slows down, cosmetic). File each issue against the desktop with the participant number and timestamp.
