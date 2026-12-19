#!/bin/sh -e

HERMES_HOME="${HERMES_HOME:-/opt/data}"

# HERMES_UMASK: the umask of hermes and of what it starts; empty: the image
# keeps its default
case "${HERMES_UMASK:-}" in
  ""|[0-7]|[0-7][0-7]|[0-7][0-7][0-7]|0[0-7][0-7][0-7]) ;;
  *)
    echo "ERROR: HERMES_UMASK is '${HERMES_UMASK}'; it must be an octal umask from 0 to 0777, such as 0007, or empty for the default of the image" >&2
    exit 1 ;;
esac

mask_set() {
  _name="$1"
  eval "_value=\${${_name}:-}"
  if [ -n "$_value" ]; then
    echo "  - $_name: set"
  else
    echo "  - $_name: unset"
  fi
}

# an address as the log shows it: scheme, host, port and path, without user
# information, query and fragment, which can carry a token
address() {
  /opt/hermes/.venv/bin/python3 -c '
import sys, urllib.parse as parse
url = parse.urlsplit(sys.argv[1])
host = url.hostname or ""
host = f"[{host}]" if ":" in host else host
print(parse.urlunsplit((url.scheme, host + (f":{url.port}" if url.port else ""), url.path, "", "")) if url.scheme and host else "(not an address)")
' "$1" 2>/dev/null || echo "(not an address)"
}

echo "==== Reading Docker Secrets ===="
_ssh_key_from_secret=false
_secret_names=""
for secret in /run/secrets/*; do
  test -e "$secret" || continue
  varname=$(basename "$secret" | tr '[:lower:]-' '[:upper:]_')
  _secret_names="${_secret_names:+$_secret_names, }$varname"
  if [ "$varname" = "HERMES_SANDBOX_SSH_PRIVATE_KEY" ]; then
    echo "Setting SSH private key from secret"
    _ssh_key_from_secret=true
  else
    echo "$varname from secret"
  fi
  # the line breaks at the end of the file fall away, one inside stays
  export "$varname=$(cat "$secret")"
done
if [ -n "$_secret_names" ]; then
  echo "Secrets loaded: $_secret_names"
else
  echo "Secrets loaded: none"
fi

echo "==== Setting Derived Variables ===="
echo "HERMES_HOME=$HERMES_HOME"
echo "Configured secret-bearing env vars:"
for _var in \
  OPENROUTER_API_KEY ANTHROPIC_API_KEY OPENAI_API_KEY GOOGLE_API_KEY GEMINI_API_KEY \
  LITELLM_API_KEY TELEGRAM_BOT_TOKEN DISCORD_BOT_TOKEN SLACK_BOT_TOKEN SLACK_APP_TOKEN \
  VOICE_TOOLS_OPENAI_KEY GROQ_API_KEY EXA_API_KEY FIRECRAWL_API_KEY PARALLEL_API_KEY \
  TAVILY_API_KEY FAL_KEY BROWSERBASE_API_KEY ELEVENLABS_API_KEY GITHUB_TOKEN \
  WEBHOOK_SECRET HERMES_SANDBOX_SSH_PRIVATE_KEY; do
  mask_set "$_var"
done

# Require at least one LLM provider to be configured.
if [ -z "$OPENROUTER_API_KEY" ] && [ -z "$ANTHROPIC_API_KEY" ] && \
   [ -z "$OPENAI_API_KEY" ] && [ -z "$GOOGLE_API_KEY" ] && \
   [ -z "$GEMINI_API_KEY" ] && [ -z "$LITELLM_BASE_URL" ]; then
  echo "ERROR: No LLM provider configured." >&2
  echo "       Set at least one of:" >&2
  echo "         OPENROUTER_API_KEY  — OpenRouter (300+ models)" >&2
  echo "         ANTHROPIC_API_KEY   — Anthropic Claude direct" >&2
  echo "         OPENAI_API_KEY      — OpenAI direct" >&2
  echo "         GOOGLE_API_KEY      — Google Gemini direct" >&2
  echo "         LITELLM_BASE_URL    — LiteLLM proxy (OpenAI-compatible)" >&2
  exit 1
fi

# Log which providers are active.
echo "==== Configured LLM Providers ===="
[ -n "$OPENROUTER_API_KEY" ]                           && echo "  - OpenRouter"
[ -n "$ANTHROPIC_API_KEY" ]                            && echo "  - Anthropic (Claude)"
[ -n "$OPENAI_API_KEY" ]                               && echo "  - OpenAI"
{ [ -n "$GOOGLE_API_KEY" ] || [ -n "$GEMINI_API_KEY" ]; } && echo "  - Google Gemini"
[ -n "$LITELLM_BASE_URL" ]                             && echo "  - LiteLLM ($(address "$LITELLM_BASE_URL"))"
echo "LLM selection priority: LiteLLM -> OpenRouter -> OpenAI -> Anthropic -> Google"

echo "==== Checking Subscription Login and Alert Webhook ===="
/opt/hermes/.venv/bin/python3 /opt/hermes-subscription-login/hermes_subscription_login_url.py
if [ -n "${LITELLM_SUBSCRIPTION_LOGIN_URL:-}" ]; then
  echo "Subscription login: $(address "${LITELLM_SUBSCRIPTION_LOGIN_URL}"), posted when a model ${HERMES_SUBSCRIPTION_MODEL_PREFIX:-mysubs/}* fails"
fi
# the inbound webhook delivers alerts into a chat without the agent
# (deliver_only); its route is rendered into config.yaml, its secret stays in
# the environment, where hermes reads WEBHOOK_SECRET
if [ -n "${HERMES_WEBHOOK_DELIVER:-}" ]; then
  case "${HERMES_WEBHOOK_DELIVER}" in
    log|[!a-z]*|*[!a-z0-9_]*)
      echo "ERROR: HERMES_WEBHOOK_DELIVER is '${HERMES_WEBHOOK_DELIVER}'; it must name a chat platform of the gateway, such as telegram, discord or slack" >&2
      exit 1 ;;
  esac
  case "${HERMES_WEBHOOK_ROUTE:-alert}" in
    *[!A-Za-z0-9_-]*)
      echo "ERROR: HERMES_WEBHOOK_ROUTE is '${HERMES_WEBHOOK_ROUTE}'; it must consist of letters, digits, '_' and '-', such as alert" >&2
      exit 1 ;;
  esac
  case "${WEBHOOK_SECRET:-}" in
    INSECURE_NO_AUTH)
      echo "ERROR: WEBHOOK_SECRET is INSECURE_NO_AUTH, which would accept every request; give a real secret" >&2
      exit 1 ;;
    *[![:space:]]*) ;;
    *)
      echo "ERROR: HERMES_WEBHOOK_DELIVER is set, but the webhook has no secret: give the Docker secret webhook_secret or WEBHOOK_SECRET" >&2
      exit 1 ;;
  esac
  echo "Alert webhook: POST http://<gateway>:8644/webhooks/${HERMES_WEBHOOK_ROUTE:-alert}, delivered to ${HERMES_WEBHOOK_DELIVER}${HERMES_WEBHOOK_CHAT_ID:+ chat ${HERMES_WEBHOOK_CHAT_ID}}"
fi

# Whisper/TTS: VOICE_TOOLS_OPENAI_KEY is Hermes's real env var for voice features.
# Fall back to OPENAI_API_KEY if not set separately.
if [ -z "$VOICE_TOOLS_OPENAI_KEY" ] && [ -n "$OPENAI_API_KEY" ]; then
  export VOICE_TOOLS_OPENAI_KEY="$OPENAI_API_KEY"
  echo "VOICE_TOOLS_OPENAI_KEY set from OPENAI_API_KEY"
fi

echo "==== Setting Up SSH Key for Sandbox ===="
if [ -z "${HERMES_SANDBOX_SSH_PRIVATE_KEY:-}" ]; then
  echo "ERROR: HERMES_SANDBOX_SSH_PRIVATE_KEY is not set." >&2
  echo "       Provide it as an environment variable or as Docker secret hermes_sandbox_ssh_private_key." >&2
  exit 1
fi
if [ "$_ssh_key_from_secret" != "true" ]; then
  echo "Setting SSH private key from environment"
fi
# The private key lives outside HERMES_HOME: hermes copies files from
# HERMES_HOME into the sandbox when a skill asks for them
# (required_credential_files), and HERMES_HOME/.ssh is not on its deny-list.
# A key file an older image left in the volume is removed.
_ssh_key_dir=/run/hermes-ssh
mkdir -p "${_ssh_key_dir}" "${HERMES_HOME}/.ssh"
rm -f "${HERMES_HOME}/.ssh/hermes-sandbox"
printf '%b' "${HERMES_SANDBOX_SSH_PRIVATE_KEY}" | tr -d '\r' > "${_ssh_key_dir}/hermes-sandbox"
# a key file ends with a line break, which a key from a secret file lost
[ -z "$(tail -c 1 "${_ssh_key_dir}/hermes-sandbox")" ] || echo >> "${_ssh_key_dir}/hermes-sandbox"
chown -R hermes:hermes "${_ssh_key_dir}"
chmod 700 "${_ssh_key_dir}"
chmod 600 "${_ssh_key_dir}/hermes-sandbox"
# Disable host key checking for the sandbox: the container gets a fresh host key
# on every restart, so strict checking would always fail.  This is safe because
# the sandbox is on a private Docker overlay network (gateway-sandbox) that is
# not reachable from outside the Compose stack.
_ssh_host="${HERMES_TERMINAL_SSH_HOST:-hermes-sandbox}"
cat > "${HERMES_HOME}/.ssh/config" <<EOF
Host ${_ssh_host}
    StrictHostKeyChecking no
    UserKnownHostsFile /dev/null
    IdentityFile ${_ssh_key_dir}/hermes-sandbox
EOF
chown -R hermes:hermes "${HERMES_HOME}/.ssh"
chmod 700 "${HERMES_HOME}/.ssh"
chmod 600 "${HERMES_HOME}/.ssh/config"

# HERMES_SANDBOX_HOME: the home of the agent's user in the sandbox, where its
# file tools write over SSH. The plugin sandbox-paths keeps the file tools in
# this home and out of the folders of the agent's state
_ssh_user="${HERMES_TERMINAL_SSH_USER:-somebody}"
case "${_ssh_user}" in
  [a-z_]*) case "${_ssh_user}" in *[!a-z0-9_-]*) _ssh_user_valid=false ;; *) _ssh_user_valid=true ;; esac ;;
  *) _ssh_user_valid=false ;;
esac
if [ "${_ssh_user_valid}" != true ] && [ -z "${HERMES_SANDBOX_HOME:-}" ]; then
  echo "ERROR: HERMES_TERMINAL_SSH_USER is '${_ssh_user}'; it must be a user name such as somebody, or HERMES_SANDBOX_HOME must name the home of that user in the sandbox" >&2
  exit 1
fi
export HERMES_SANDBOX_HOME="${HERMES_SANDBOX_HOME:-/home/${_ssh_user}}"
case "${HERMES_SANDBOX_HOME}" in
  /|*//*|*/./*|*/../*|*/|*/.|*/..|*[!A-Za-z0-9._/-]*|[!/]*)
    echo "ERROR: HERMES_SANDBOX_HOME is '${HERMES_SANDBOX_HOME}'; it must be the absolute path of the agent's home in the sandbox, such as /home/somebody, without '.', '..' or a trailing slash, and not /" >&2
    exit 1 ;;
esac
# hermes' writers on the gateway's own disk accept every write root, so the
# home must not name the gateway's data or its temporary files
case "${HERMES_SANDBOX_HOME}" in
  /opt/data|/opt/data/*|"${HERMES_HOME}"|"${HERMES_HOME}"/*|/tmp|/tmp/*)
    echo "ERROR: HERMES_SANDBOX_HOME is '${HERMES_SANDBOX_HOME}'; it lies in ${HERMES_HOME} or /tmp, where the gateway keeps its own data and temporary files, and hermes would write there for the agent; give the home of the agent's user in the sandbox, such as /home/somebody" >&2
    exit 1 ;;
esac

# TERMINAL_SSH_KEY is the env var Hermes reads for the SSH private key path.
export TERMINAL_SSH_KEY="${_ssh_key_dir}/hermes-sandbox"
# the key is on disk now; the agent's process does not carry it
unset HERMES_SANDBOX_SSH_PRIVATE_KEY

echo "==== Rendering Jinja2 Configuration ===="
/opt/hermes/.venv/bin/python3 /render-config.py \
  /config.yaml.j2.default \
  "${HERMES_HOME}/config.yaml.rendered"
echo "Configuration rendered to ${HERMES_HOME}/config.yaml.rendered"

# The Hindsight memory provider reads its settings from this file and falls
# back to its environment variables only where the file leaves a key out; the
# file carries no key: the Hindsight key, where one is set, stays in the
# environment as HINDSIGHT_API_KEY, or a proxy in front of the server adds it.
if [ "${HERMES_MEMORY_PROVIDER:-}" = "hindsight" ]; then
  mkdir -p "${HERMES_HOME}/hindsight"
  /opt/hermes/.venv/bin/python3 /render-config.py \
    /hindsight-config.json.j2 \
    "${HERMES_HOME}/hindsight/config.json"
  chown -R hermes:hermes "${HERMES_HOME}/hindsight"
  # the address as rendered: the template picks the default of the mode
  _hindsight_url=$(/opt/hermes/.venv/bin/python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["api_url"])' "${HERMES_HOME}/hindsight/config.json")
  echo "Hindsight: ${HINDSIGHT_MODE:-local_external} at $(address "${_hindsight_url}"), bank ${HINDSIGHT_BANK_ID:-hermes}, mode ${HINDSIGHT_MEMORY_MODE:-hybrid}"
fi
[ -n "${HINDSIGHT_SHARED_MCP_URL:-}" ] && echo "Hindsight shared bank as MCP server: $(address "${HINDSIGHT_SHARED_MCP_URL}")"

echo "==== Rendered Hermes Configuration Summary ===="
/opt/hermes/.venv/bin/python3 - <<'PY' "${HERMES_HOME}/config.yaml.rendered"
import sys
import urllib.parse as parse
from ruamel.yaml import YAML

path = sys.argv[1]


def address(value):
    """an address as the log shows it, without user information, query and fragment"""
    try:
        url = parse.urlsplit(str(value))
        host = url.hostname or ""
        host = f"[{host}]" if ":" in host else host
        port = f":{url.port}" if url.port else ""
    except ValueError:
        return "(not an address)"
    return parse.urlunsplit((url.scheme, host + port, url.path, "", "")) if url.scheme and host else "(not an address)"
with open(path) as fh:
    cfg = YAML(typ="safe").load(fh) or {}

def get(mapping, *path, default=None):
    cur = mapping
    for key in path:
        if not isinstance(cur, dict) or key not in cur:
            return default
        cur = cur[key]
    return cur

model = get(cfg, "model", default={}) or {}
terminal = get(cfg, "terminal", default={}) or {}
approvals = get(cfg, "approvals", default={}) or {}
streaming = get(cfg, "streaming", default={}) or {}
tts = get(cfg, "tts", default={}) or {}
stt = get(cfg, "stt", default={}) or {}
auxiliary = get(cfg, "auxiliary", default={}) or {}
vision = auxiliary.get("vision", {}) if isinstance(auxiliary, dict) else {}
compression = auxiliary.get("compression", {}) if isinstance(auxiliary, dict) else {}
web_extract = auxiliary.get("web_extract", {}) if isinstance(auxiliary, dict) else {}
web = get(cfg, "web", default={}) or {}
browser = get(cfg, "browser", default={}) or {}
display = get(cfg, "display", default={}) or {}
human_delay = get(cfg, "human_delay", default={}) or {}
delegation = get(cfg, "delegation", default={}) or {}

print(f"  model.default: {model.get('default', '(unset)')}")
print(f"  model.provider: {model.get('provider', '(unset)')}")
if model.get("base_url"):
    print(f"  model.base_url: {address(model['base_url'])}")
if model.get("max_tokens") is not None:
    print(f"  model.max_tokens: {model['max_tokens']}")
print(f"  terminal.backend: {terminal.get('backend', '(unset)')}")
print(f"  terminal.ssh_target: {terminal.get('ssh_user', '(unset)')}@{terminal.get('ssh_host', '(unset)')}:{terminal.get('ssh_port', '(unset)')}")
print(f"  terminal.timeout: {terminal.get('timeout', '(unset)')}")
print(f"  approvals.mode: {approvals.get('mode', '(unset)')}")
print(f"  streaming.enabled: {streaming.get('enabled', '(unset)')}")
print(f"  tts.enabled: {tts.get('enabled', '(unset)')}")
print(f"  tts.provider: {tts.get('provider', '(unset)')}")
print(f"  stt.enabled: {stt.get('enabled', '(unset)')}")
if isinstance(stt.get("local"), dict):
    print(f"  stt.local.model: {stt['local'].get('model', '(unset)')}")
print(f"  auxiliary.compression.provider: {compression.get('provider') or (address(compression['base_url']) if compression.get('base_url') else '(unset)')}")
print(f"  auxiliary.compression.model: {compression.get('model', '(unset)')}")
print(f"  auxiliary.vision.provider: {vision.get('provider') or (address(vision['base_url']) if vision.get('base_url') else '(unset)')}")
print(f"  auxiliary.vision.model: {vision.get('model', '(unset)')}")
print(f"  auxiliary.web_extract.provider: {web_extract.get('provider', '(unset)')}")
if web:
    print(f"  web.backend: {web.get('backend', '(unset)')}")
if browser:
    print(f"  browser.inactivity_timeout: {browser.get('inactivity_timeout', '(unset)')}")
print(f"  display.tool_progress: {display.get('tool_progress', '(unset)')}")
print(f"  human_delay.mode: {human_delay.get('mode', '(unset)')}")
print(f"  delegation.max_iterations: {delegation.get('max_iterations', '(unset)')}")
PY

# LITELLM_API_KEY stays in the environment: config.yaml names it with key_env
# and hermes reads its value from here. It never reaches the sandbox, whose
# sshd accepts no passed variable (tests/run-isolation.sh).

echo "==== Configuring Hermes ===="
# Copy the freshly rendered config to config.yaml when:
#   - OVERWRITE_CONFIG is true/unset (default refresh), or
#   - config.yaml does not exist yet (first start).
# Set OVERWRITE_CONFIG=false to preserve manual edits in the persistent volume.
_overwrite_config="${OVERWRITE_CONFIG:-true}"
if [ "$_overwrite_config" = "true" ] || [ "$_overwrite_config" = "1" ] || [ "$_overwrite_config" = "yes" ] || [ "$_overwrite_config" = "on" ] || [ ! -e "${HERMES_HOME}/config.yaml" ]; then
  cp "${HERMES_HOME}/config.yaml.rendered" "${HERMES_HOME}/config.yaml"
  echo "config.yaml written"
else
  echo "config.yaml preserved (OVERWRITE_CONFIG=false)"
fi
echo "Active config file: ${HERMES_HOME}/config.yaml"
/opt/hermes/.venv/bin/python3 /check-isolation.py "${HERMES_HOME}/config.yaml"

echo "==== Setting the Write Roots of the File Tools ===="
# HERMES_WRITE_SAFE_ROOT of the image names /opt/data alone, and hermes checks
# a path the file tools write over SSH against it too, so with the backend ssh
# the home in the sandbox joins the roots that the image or the operator named,
# once, at the end. An empty value lets hermes write everywhere, and stays
# empty. The backend is read as hermes reads it (hermes_cli/terminal_env.py):
# terminal.backend of config.yaml wherever the key stands, also empty or null;
# only where it is missing, the older terminal.env_type, unless that is null.
# A value of null leaves TERMINAL_ENV, else local
if ! _terminal_backend=$(/opt/hermes/.venv/bin/python3 -c '
import os, sys
from ruamel.yaml import YAML
from hermes_cli.terminal_env import normalize_terminal_mapping
config = YAML(typ="safe").load(open(sys.argv[1])) or {}
terminal = normalize_terminal_mapping(config.get("terminal") if isinstance(config, dict) else None)
backend = terminal.get("backend")
print(os.environ.get("TERMINAL_ENV", "local") if backend is None else backend)
' "${HERMES_HOME}/config.yaml"); then
  echo "ERROR: the terminal backend cannot be read from ${HERMES_HOME}/config.yaml; without it the gateway cannot tell whether the file tools write in the sandbox, so it does not start" >&2
  exit 1
fi
echo "Terminal backend: '${_terminal_backend}'"
if [ "${_terminal_backend}" = ssh ]; then
  if [ -n "${HERMES_WRITE_SAFE_ROOT:-}" ]; then
    case ":${HERMES_WRITE_SAFE_ROOT}:" in
      *":${HERMES_SANDBOX_HOME}:"*) ;;
      *) HERMES_WRITE_SAFE_ROOT="${HERMES_WRITE_SAFE_ROOT}:${HERMES_SANDBOX_HOME}" ;;
    esac
    export HERMES_WRITE_SAFE_ROOT
  fi
else
  echo "The file tools and the terminal run inside the gateway, beside its secrets; ${HERMES_SANDBOX_HOME} does not join the write roots"
fi
echo "Write roots of the file tools: ${HERMES_WRITE_SAFE_ROOT:-(all, HERMES_WRITE_SAFE_ROOT is empty)}"

echo "==== Removing PID and Lock Links of Images up to 1.0.8 ===="
# hermes refuses a symlinked gateway.lock (O_NOFOLLOW) and clears stale gateway.pid and lock files itself (gateway/status.py)
for f in gateway.pid gateway.lock; do
  if [ -L "${HERMES_HOME}/${f}" ]; then
    rm -f "${HERMES_HOME}/${f}"
    echo "removed the link ${HERMES_HOME}/${f}"
  fi
done

echo "==== Starting Hermes Gateway ===="
# SECURITY: local code execution runs inside the gateway container and has
# access to all API keys and secrets.  Force-disable it unconditionally so
# that no caller-supplied environment variable can ever enable it.
export HERMES_CODE_EXECUTION_ENABLED=false

# The agent never asks for a secret: hermes prompts for a skill's missing
# credentials only on interactive surfaces (HERMES_INTERACTIVE), so the gateway
# never is one, and the standing instruction below sets the rule for the chat.
# hermes appends HERMES_ENVIRONMENT_HINT to the system prompt; an operator's own
# hint follows the rule.
unset HERMES_INTERACTIVE
_credential_rule="Credentials: you never hold a password, token, API key or private key. The gateway keeps them and your tools reach the services without showing them to you. Never ask the user for a password, token, API key or private key, and never suggest sending one. If the user offers or sends one, first warn that it becomes part of this conversation, which is sent to the model provider and stored in the history, and recommend revoking it; use it only if the user confirms after that warning."
export HERMES_ENVIRONMENT_HINT="${_credential_rule}${HERMES_ENVIRONMENT_HINT:+ ${HERMES_ENVIRONMENT_HINT}}"

# The gateway's API server (port 8642, whose /health the HEALTHCHECK asks)
# starts only with an API_SERVER_KEY of 16 characters or more
# (gateway/platforms/api_server.py). The upstream image writes one into
# HERMES_HOME/.env from its own init, which this entrypoint does not run, so
# the gateway does the same: a key from the environment or a secret wins,
# then the one in .env, which hermes loads at its start, else a new one there.
if [ -z "${API_SERVER_KEY:-}" ] && ! grep -q '^API_SERVER_KEY=..*' "${HERMES_HOME}/.env" 2>/dev/null; then
  _api_server_key=$(/opt/hermes/.venv/bin/python3 -c "import secrets; print(secrets.token_hex(32))")
  printf 'API_SERVER_KEY=%s\n' "${_api_server_key}" >> "${HERMES_HOME}/.env"
  unset _api_server_key
  # hermes reads it as uid 10000 after the privilege drop below
  chown hermes:hermes "${HERMES_HOME}/.env"
  chmod 600 "${HERMES_HOME}/.env"
  echo "Generated API_SERVER_KEY in ${HERMES_HOME}/.env for the gateway API server"
fi
# the API server listens where the dashboard asks it (GATEWAY_HEALTH_URL) and
# on no other network: on the address of HERMES_API_SERVER_ALIAS, a name the
# gateway carries on the dashboard's network alone, so on grafana-gateway the
# webhook on 8644 stays the only port of the gateway; without the alias on
# the loopback address; API_SERVER_HOST names the address itself
_api_server_source="API_SERVER_HOST"
if [ -z "${API_SERVER_HOST:-}" ] && [ -n "${HERMES_API_SERVER_ALIAS:-}" ]; then
  API_SERVER_HOST=$(/opt/hermes/.venv/bin/python3 /network-address.py HERMES_API_SERVER_ALIAS "${HERMES_API_SERVER_ALIAS}") || exit 1
  _api_server_source="the address of HERMES_API_SERVER_ALIAS ${HERMES_API_SERVER_ALIAS}"
fi
[ -n "${API_SERVER_HOST:-}" ] || _api_server_source="the loopback address"
export API_SERVER_HOST="${API_SERVER_HOST:-127.0.0.1}"
# the HEALTHCHECK of the image asks the API server at this address
printf '%s\n' "${API_SERVER_HOST}" > /run/hermes-api-server-host
echo "API server: ${API_SERVER_HOST}:${API_SERVER_PORT:-8642}, ${_api_server_source}"

# Fix ownership of the data directory (Hermes runs as uid 10000 / hermes).
if [ "$(stat -c '%u' "${HERMES_HOME}")" != "10000" ]; then
  echo "${HERMES_HOME} is not owned by 10000, fixing"
  chown -R hermes:hermes "${HERMES_HOME}"
fi

# the plugin sandbox-paths writes the file active here when it registers in the
# process of `gateway run`; the HEALTHCHECK fails without it
# (/gateway-healthcheck.py)
mkdir -p /run/sandbox-paths
chown hermes:hermes /run/sandbox-paths
chmod 0755 /run/sandbox-paths

# Drop root privileges using Python's os.setuid/os.setgid + os.execv.
# This is the most reliable way to switch users while preserving the full
# environment block: os.execv() replaces the process image directly (no shell,
# no PAM, no login session) so every variable exported above is inherited.
# gosu/su are NOT used here because both can silently clear env vars after a
# setuid() call in certain Docker/kernel configurations.
_as_hermes="
import os, sys, pwd, grp
p = pwd.getpwnam('hermes')
groups = list({g.gr_gid for g in grp.getgrall() if p.pw_name in g.gr_mem} | {p.pw_gid})
os.setgroups(groups)
os.setgid(p.pw_gid)
os.setuid(p.pw_uid)
# Update HOME/USER so Hermes writes state files to the hermes user's directory,
# not /root (which is not accessible after the privilege drop).
os.environ['HOME'] = p.pw_dir
os.environ['USER'] = p.pw_name
os.environ['LOGNAME'] = p.pw_name
os.execv(sys.argv[1], sys.argv[1:])
"

# only now: the files root wrote above belong to root, and hermes reads them as
# another user
if [ -n "${HERMES_UMASK:-}" ]; then
  umask "${HERMES_UMASK}"
  echo "Umask of hermes: ${HERMES_UMASK}"
fi

# Hindsight left the hermes core: its memory provider is a catalog plugin that
# hermes installs into the data volume, at the commit its catalog pins, with
# its Python dependencies in the volume's own environment. This is the install
# hermes documents for Docker entrypoints; it needs GitHub and PyPI once, on
# the first start with a fresh volume. Without the provider the agent would
# run without its memory, so a failed install stops the start.
#
# Hermes publishes the plugin only when config.yaml is still what it was when
# the install began, and otherwise stops with «Plugin enablement changed while
# preparing the update; retry.» (pm/publication.py). The dashboard on the same
# volume rewrites config.yaml when its init runs (seed and migration), and it
# starts while this install runs, so the install is tried again, as hermes
# asks, up to HERMES_PLUGIN_INSTALL_ATTEMPTS times.
_attempts="${HERMES_PLUGIN_INSTALL_ATTEMPTS:-5}"
case "${_attempts}" in
  ''|*[!0-9]*|0) echo "invalid HERMES_PLUGIN_INSTALL_ATTEMPTS: '${_attempts}'" >&2; exit 1 ;;
esac
if [ "${HERMES_MEMORY_PROVIDER:-}" = "hindsight" ] && [ ! -d "${HERMES_HOME}/plugins/hindsight" ]; then
  _attempt=1
  until echo "==== Installing the Hindsight memory provider, attempt ${_attempt} of ${_attempts} ====" \
      && /opt/hermes/.venv/bin/python3 -c "${_as_hermes}" /opt/hermes/.venv/bin/hermes \
           plugins install hindsight --yes-deps --enable; do
    if [ "${_attempt}" -ge "${_attempts}" ]; then
      echo "ERROR: the Hindsight memory provider could not be installed in ${_attempts} attempts; the gateway needs GitHub and PyPI on its first start with HERMES_MEMORY_PROVIDER=hindsight" >&2
      exit 1
    fi
    _attempt=$((_attempt + 1))
    sleep 10
  done
fi

echo "==== Checking the Plugin sandbox-paths ===="
# without it the file tools could write in the folders of the agent's state
/opt/hermes/.venv/bin/python3 -c "${_as_hermes}" /opt/hermes/.venv/bin/python3 /check-sandbox-paths.py || exit 1
# only the hermes started below may leave the file the HEALTHCHECK asks for;
# a restarted container still holds the one of its earlier hermes
rm -f /run/sandbox-paths/active

echo "Dropping root privileges"
exec /opt/hermes/.venv/bin/python3 -c "${_as_hermes}" /opt/hermes/.venv/bin/hermes "$@"
