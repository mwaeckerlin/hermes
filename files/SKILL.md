---
name: ssh-sandbox
description: Use this skill to operate safely inside the Hermes SSH sandbox.
---

# SSH sandbox

The active installation path in the sandbox is:

- `~/.hermes/skills/ssh-sandbox/SKILL.md`

Only this path counts as installed. Hermes syncs skills from the gateway to
this directory automatically via the SSH backend before each session.

## Environment facts

- You run in an Ubuntu SSH sandbox. The Hermes gateway connects here via SSH.
- Package inventory sources:
  - `/etc/installed-ubuntu-packages` (image package list)
  - `/var/lib/dpkg/status` (dpkg database)
- If `DOCKER_HOST` is set, Docker is available through a connected Docker service.

## First steps (always)

Run:

```bash
uname -a
cat /etc/os-release
whoami
pwd
echo "DOCKER_HOST=${DOCKER_HOST}"
test -f /etc/installed-ubuntu-packages && echo "package list present"
test -f /var/lib/dpkg/status && echo "dpkg status present"
```

Interpretation:

- If `DOCKER_HOST` is empty, do not assume Docker is configured.
- If `/etc/installed-ubuntu-packages` or `/var/lib/dpkg/status` is missing,
  the package baseline is unverified; treat package assumptions as uncertain.
- `DOCKER_HOST` set does not guarantee usability; only treat Docker as usable
  after `docker info` succeeds.

## Security rules

Mandatory:

- Do not expect gateway API keys or LLM provider tokens in the sandbox.
- Do not perform direct secret extraction attempts.
- Do not infer permission or safety from command visibility alone.

## Common false assumptions

- Gateway tokens or LLM API keys are not available inside the sandbox. False
  assumptions about their presence are a security risk.
- A visible CLI command does not establish that it is usable or safe.
- Gateway tokens are deliberately absent from the sandbox; their absence
  does not establish a configuration error.

## Packaged skill sources

This deployment copies skills at sandbox startup into `~/.hermes/skills/`:

- `/opt/hermes/skills/ssh-sandbox/SKILL.md`
- `/opt/hermes/skills/opencode-delegation/SKILL.md`

Verify installed copies:

```bash
find ~/.hermes/skills -maxdepth 3 -type f -name 'SKILL.md' 2>/dev/null
```

## Troubleshooting

### Docker not available

```bash
echo "$DOCKER_HOST"
docker info
```

- Empty `DOCKER_HOST`: Docker not configured for this session.
- `DOCKER_HOST` set but failing: verify the Docker service/container/network.

### Skill missing

```bash
find ~/.hermes/skills -maxdepth 3 -type d 2>/dev/null
find ~/.hermes/skills -maxdepth 3 -type f -name 'SKILL.md' 2>/dev/null
```
