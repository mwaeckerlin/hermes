# Open Tasks

One line per task, newest on top: date, status, who asked. An entry is removed when the task is implemented, entered in [FEATURES.md](FEATURES.md), tested green and entered in [TESTS.md](TESTS.md).

## Maintainer

- 2026-11-30 · docs, unit and compose green 2026-11-30; the groups python, e2e, base-path, isolation, opencode, mcp and alert wait for their run, mcp for `mwaeckerlin/mcp-gitea` on Docker Hub · Marc (`/commit` of 2026-11-30) through the session mwaeckerlin: hermes 1.0.12 committed after mcp-gitea, with the findings of development/coder's review of 1.0.12 resolved
- 2026-11-03 · implemented, test run open · development/coder (review of 1.0.12): the real Grafana and Alertmanager as senders, ntfy of the test stack unprivileged, an MCP address with a user or a password refused, one login link per turn without `turn_id`, the memory provider beside the plugin `subscription-login`, the alias checked against the network of its interface
- 2026-11-03 · test written, waits for Marc's decision on its runtime (Sysbox on the host or `privileged`); the README and `network-address.py` state the Compose measurement alone · development/coder (review of 1.0.12): the alias `HERMES_API_SERVER_ALIAS` measured in a single-node swarm, `endpoint_mode` vip and dnsrr (`tests/run-swarm.sh`), then `test:swarm` into `npm test`
- 2026-11-02 · open · Marc through development/coder ("GitHub, GitLab, Gitea: Vorschlag → ja", point 3 for hermes): the skill of mcp-gitea in the sandbox, once its image is published, and the MCP server of GitLab, which the mcp-gitlab work builds, with its skill; F21 covers the addresses alone
- 2026-11-02 · open, in the next test run · session mwaeckerlin: the design test of the subscription login banner (F18)
- 2026-10-15 · waits for Marc's decision · the current hermes resolves the Hindsight plugin's Python dependencies without the 14-day waiting period: accept (README, Remaining Risks), pin them, or leave Hindsight out
