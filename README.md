# Hermes Docker images

Run [Hermes](https://github.com/NousResearch/hermes-agent) through chat platforms while its commands and files run in a separate SSH sandbox. The gateway holds the model and channel credentials; the sandbox provides development tools and its own Docker daemon.

The dashboard adds a local TODO board, user approval through Pairing and a link to renew model subscriptions. Optional Hindsight memory preserves knowledge across conversations. OpenCode handles development in the sandbox or on a central server whose work can be followed in a browser.

[FEATURES.md](FEATURES.md) describes the capabilities, [TESTS.md](TESTS.md) maps their checks, and [ARCHITECTURE.md](ARCHITECTURE.md) explains the services and their interfaces.


![Gateway and sandbox](doc/overview.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml overview
cloud Docker {
  component "mwaeckerlin/hermes:gateway" {
    (secrets) . [Hermes Gateway]
  }
  component "mwaeckerlin/hermes:sandbox" {
    [Ubuntu SSH Sandbox]
  }
}
:User: --> [Hermes Gateway] : API / chat
[Hermes Gateway] -> [Ubuntu SSH Sandbox] : ssh
:Agent: --> [Ubuntu SSH Sandbox] : execute\ncommands
@enduml
```

</details>

## Usage

The administrator supplies the dashboard address and login. The sample stack publishes the dashboard at `http://localhost:9119/`. Chat platforms provide the conversation with the agent; the dashboard provides the TODO board and Pairing controls.

### Tasks

The TODO tab keeps tasks in the deployment's data volume. Under Add task, enter a title and optional notes, then select Add. The board groups tasks by Open, In Progress, Done, Accepted and Cancelled.

The agent claims an open task and marks its work Done through the plugin API. For a Done task, Accept records acceptance and Reject returns it to Open. Cancel is available for Open, In Progress and Done tasks; Delete is available for Accepted and Cancelled tasks.

The Progress note field and Add note append a note to a task. Accept, Reject and Cancel also attach the field's text to their action; an empty field uses the action's default comment. Notes remain visible with their timestamps. Refresh reloads the board.

### Pairing

A new chat user receives a pairing code to pass to the bot owner. The owner opens the Pairing tab, checks the platform and user in Pending Requests, and selects Approve. The tab approves the request directly; it needs no code entry. Revoke removes an approved user's access. The page refreshes every 15s; Refresh reloads it immediately.

### Model subscriptions

When the administrator configures the subscription login address, every dashboard page shows the Model subscriptions banner. Its link opens the LiteLLM login page in a new tab. A failed subscription model also posts the link into the conversation once per turn.

The plugin selects subscription models by their configured name prefix. Every failure of a matching model can produce the link, including a failure caused by something other than an expired login. The message retains the model and HTTP status when one is available. Signing in again only addresses failures caused by the subscription login.

### Credentials

The gateway holds model and channel credentials. Commands and file operations run in the SSH sandbox. A message sent in the chat becomes part of the conversation sent to the model provider and stored in history. A credential already sent there needs revocation.


## Administration

### Local development setup

The host needs Docker Engine with Compose, npm and the SSH key tools. Run the sample from the checked-out repository in a Bash shell. It uses a local `.env` file; production credentials can be mounted as Docker secrets.

#### SSH keys and login

```bash
ssh-keygen -t ed25519 -f hermes-key -N "" -C "hermes-sandbox"
cat > .env <<EOF
HERMES_SANDBOX_SSH_PUBLIC_KEY=$(cat hermes-key.pub)
HERMES_SANDBOX_SSH_PRIVATE_KEY=$(sed -z 's/\n/\\n/g' hermes-key)
OPENROUTER_API_KEY=sk-or-...[YOUR-OPENROUTER-KEY]
EOF
rm hermes-key hermes-key.pub
```

You can also use a direct provider key:

```bash
# Anthropic
ANTHROPIC_API_KEY=sk-ant-...

# OpenAI
OPENAI_API_KEY=sk-...

# Google Gemini
GOOGLE_API_KEY=AIza...
```

Without an explicit model override, the template selects the main model in this order: LiteLLM, OpenRouter, OpenAI, Anthropic, Google. `HERMES_DEFAULT_MODEL` replaces that model name. Vision and compression use their own provider order, documented below.

The dashboard requires a login. Hermes refuses to serve it on the network without one. The login is either the sign-in at an OpenID Connect identity provider such as Authentik, described under [Dashboard sign-in](#dashboard-sign-in), or the password login of one user. For the password login, add a user name and a password to `.env`:

```bash
HERMES_DASHBOARD_BASIC_AUTH_USERNAME=admin
HERMES_DASHBOARD_BASIC_AUTH_PASSWORD=[YOUR-DASHBOARD-PASSWORD]
```

For production with the password login, configure `HERMES_DASHBOARD_BASIC_AUTH_PASSWORD_HASH` and keep `HERMES_DASHBOARD_BASIC_AUTH_SECRET` fixed across restarts to preserve dashboard sessions; the sign-in at an identity provider needs neither. This command reads the password interactively and prints its hash:

```bash
docker compose run --rm --no-deps --user hermes --entrypoint /opt/hermes/.venv/bin/python3 hermes-dashboard -c 'from getpass import getpass; from plugins.dashboard_auth.basic import hash_password; print(hash_password(getpass("Dashboard password: ")))'
```

Mount the hash and session secret as [Docker secrets](#docker-secrets) in a Swarm deployment.

#### Start

`npm start` runs the stack in the foreground and shows the logs as they arrive:

```bash
npm start
```

`npm run start:daemon` runs it in the background:

```bash
npm run start:daemon
```

The sample dashboard opens at `http://localhost:9119/`.

The dashboard first asks `http://hermes-gateway:8642/health/detailed` for the gateway's state, using `API_SERVER_KEY` as a Bearer credential when configured. It falls back to the public `/health` endpoint without that credential. `HERMES_API_SERVER_ALIAS` binds the gateway API to its address on `dashboard-gateway`. The sample publishes no gateway port.

This setup is for local or trusted-network use only. Do not expose the dashboard port to the Internet without a TLS reverse proxy and authentication.

### Security model

The gateway runs the Hermes agent runtime and holds the credentials it uses. Terminal and file tools operate through SSH in `hermes-sandbox`. Local code execution in the gateway is disabled.

The startup check rejects `terminal.env_passthrough`, `terminal.credential_files` and an MCP server with `command`, because those settings can give the sandbox gateway variables, files or local processes. Remote MCP servers use a `url` and hold their own forge tokens. The sandbox's SSH configuration accepts no forwarded secret variable.

The SSH private key is written to `/run/hermes-ssh`, outside `$HERMES_HOME`, and removed from the gateway's environment after writing. Hermes' credential-file deny-list covers `.env` and `auth.json`; files requested by a skill can otherwise be copied from `$HERMES_HOME`. The gateway's private key is therefore kept outside that directory.

The gateway clears `HERMES_INTERACTIVE` and adds an instruction against asking for credentials to `HERMES_ENVIRONMENT_HINT`. That instruction also tells the agent to warn before a credential enters the conversation. A model can disregard an instruction; the instruction does not technically prevent a question.

The production stack applies `no-new-privileges` to the gateway, dashboard and sandbox, and limits the sandbox to 256 processes. The gateway's startup prepares its files as root, then switches to the `hermes` user before running Hermes. The dashboard retains upstream's s6 initialization, which starts as root and launches the dashboard as `hermes`.

#### File tools

The agent's file tools `write_file` and `patch` write over SSH in the agent's home in the sandbox, `HERMES_SANDBOX_HOME`. Its default is `/home/` followed by `HERMES_TERMINAL_SSH_USER`, so `/home/somebody`. The hermes image sets `HERMES_WRITE_SAFE_ROOT=/opt/data`, and hermes checks every path of a file tool against it, also a path the tool writes in the sandbox; with `/opt/data` alone, every write of a file tool fails. With the terminal backend `ssh`, which the image renders into `config.yaml`, the gateway therefore appends `HERMES_SANDBOX_HOME` to `HERMES_WRITE_SAFE_ROOT`, and its start log names the result in the line `Write roots of the file tools:`. The roots that the image or the operator set stay as they are, in their order. A list that already names the home stays unchanged. An empty value lets hermes write everywhere and stays empty. A `HERMES_SANDBOX_HOME` of `/`, a relative path, one with `.`, `..` or a trailing slash, and one in `/opt/data` or `/tmp` stops the start.

Another terminal backend, set with `HERMES_TERMINAL_YAML` or in a `config.yaml` kept with `OVERWRITE_CONFIG=false`, runs the file tools and the terminal inside the gateway, beside its secrets. With such a backend the home does not join the write roots, the start log says so, and the plugin `sandbox-paths` passes the calls of the file tools unchanged to hermes' own guards.

The credential guards of hermes protect only the homes of the gateway, never the home in the sandbox. The gateway's plugin `sandbox-paths` checks every call of `write_file` and `patch` on the backend `ssh`, including each file a patch names. It resolves each path with the same hermes function the tool uses before the write: `~` is the home the sandbox reports, and a relative path starts in the session's folder there. It refuses a path with `..`, a path it cannot resolve, a path outside `HERMES_SANDBOX_HOME`, and a path in a folder where the agent keeps its state: `.ssh`, `.hermes`, `.config`, `.local`, `.cache` and `.docker`. That list is `files/agent-state-folders`, which the sandbox also reads to give these folders mode 0700. The refusal becomes the result of the tool call. An allowed `write_file`, and an allowed `patch` with `path`, get the resolved path as their argument, so the tool writes exactly the path the plugin checked. The terminal tool still reaches these folders with the rights of the agent's user. `text_to_speech` writes its audio file on the gateway's own disk, where a path under the sandbox home now passes hermes' check, so the plugin refuses an `output_path` under that home, also through a link; the same holds for a file tool whose task runs on another backend. Every other path stays as hermes handles it.

The gateway does not start when the plugin is missing, does not load, or is not named in `plugins.enabled`. An operator who sets `HERMES_PLUGINS_YAML`, or keeps `config.yaml` with `OVERWRITE_CONFIG=false`, names `sandbox-paths` there. On the first start after an upgrade from 1.0.20, the dashboard migrates the `config.yaml` on the shared volume, and its migration can write `plugins.enabled` without `sandbox-paths`. When that write falls between the gateway's check and the moment hermes loads its plugins, hermes runs without the plugin. The plugin therefore writes the process id of the gateway, started as `hermes gateway run` or as `hermes gateway` without a subcommand, to `/run/sandbox-paths/active` when it registers in that process; a command such as `hermes status`, which loads the plugins too, leaves the file alone. The entrypoint removes the file before hermes starts. The health check of the gateway fails when the file is missing or names no running `hermes gateway run`, and also when `config.yaml` no longer enables the plugin, because the next reload of the plugins would drop it. Docker Swarm then replaces the task, and the new start writes `config.yaml` again, unless `OVERWRITE_CONFIG=false` keeps it. With the health check of the image, 120 seconds of start period and then 60 failed checks 30 seconds apart, the replacement comes about 32 minutes after the start. Docker Compose shows the gateway as `unhealthy` and restarts nothing.

Limitation: hermes runs `terminal`, `read_file`, `write_file`, `patch` and `search_files` on an SSH machine stored in the gateway when the argument `device` names that machine. Every user of the gateway reaches these machines, and hermes switches to the machine only after the plugin checked the path against the home in the sandbox, so the plugin refuses every such call. A call with `device` `agent` or without `device` gets the checks above. A call with `device` `user` runs on the user's own computer, which he connects in his Hermes app, so its paths are paths of that computer and it passes unchanged. The plugin knows only this argument; another way of hermes to send a tool to a stored machine is not refused.

The plugin calls functions of hermes that hermes does not publish as an interface, such as `patch_shape` and `_resolve_path_for_task`. When a hermes update renames or removes one of them, the plugin does not load, and the start stops with `ERROR: the plugin sandbox-paths did not load:` followed by the error.

Limitation: the plugin checks the path that the call names, and no link in the sandbox. hermes writes over SSH with `mkdir -p`, `mktemp` and `mv`, which follow a link in a folder of the path and in its last part. A link `~/work -> ~/.ssh` or `~/notes.txt -> ~/.ssh/rc` makes an allowed write land in a folder of the agent's state, and mode 0700 does not stop the agent itself. Group 500 can create such links in the root of the workspace, which it may write. The terminal tool reaches these folders anyway.

Limitation: every writer of hermes on the gateway's own disk that checks `HERMES_WRITE_SAFE_ROOT` accepts a path under `HERMES_SANDBOX_HOME` there, `text_to_speech` among them. The plugin refuses that path for `text_to_speech` and for the file tools of a task on another backend, and knows no other writer. The gateway image has no folder at that path, because `/home` is empty, and the start refuses a home in `/opt/data` or `/tmp`, where hermes keeps its own data and temporary files.

#### Networks and access

Separate Docker networks connect the gateway and sandbox, dashboard and gateway, sandbox and Docker daemon, sandbox and GitHub MCP server, and sandbox and OpenCode gateway. The alert sender joins `grafana-gateway`. The full service layout appears in [Architecture](#architecture).

The sample publishes dashboard port 9119 on the host's loopback address `127.0.0.1` unless `BIND_ADDRESS` selects another. A port published on another address of the host is also reachable from every bridge network through the host, the sandbox's included; the loopback address keeps the sandbox out. Access from the LAN needs `BIND_ADDRESS`. Docker Swarm ignores the host address of a port mapping, so a Swarm stack publishes the port on every address of its nodes and stays reachable. The dashboard requires its own login and serves plain HTTP. A public deployment needs a TLS reverse proxy and authentication. [Docker's port documentation](https://docs.docker.com/engine/network/port-publishing/) describes this distinction.

The gateway API uses port 8642 on `dashboard-gateway`; the webhook uses port 8644 and its own secret. An explicit `API_SERVER_HOST` can change where the API listens. Giving it `0.0.0.0` exposes the API on all gateway networks.

For Docker Swarm, encrypted overlay networks protect traffic in transit. The sample shows `driver_opts.encrypted: "true"` for the relevant networks. The SSH client uses `StrictHostKeyChecking=no` for the sandbox's changing container host keys and relies on the Docker network's trust boundary. This does not protect against a compromised Docker host.

#### Remaining risks

The gateway and its plugins can access their process credentials. A defect in Hermes or one of its dependencies can expose those credentials. An authenticated dashboard user can read and change keys and configuration. Runtime configuration changes reach the startup isolation check only on the next gateway start.

The Hindsight plugin installs its own Python dependencies under its declared version bounds. The inherited Hermes `pyproject.toml` declares a 3-day release-age limit for its dependency lock and exempts `certifi`; this declaration does not establish a waiting period for separately resolved plugin dependencies. The plugin itself comes from the commit pinned by the upstream plugin catalogue.

The webhook HTTP server runs inside the gateway that holds the credentials. Its network, shared secret, size limit and rate limit reduce who can call it; they do not put it in a separate process or container. Its shared secret travels in a request header, so a captured request can be repeated.

A central OpenCode 1 server without a password accepts tasks from any caller that reaches it. The network must contain only callers intended to control that server, or a proxy must add its server password. OpenCode 2 always requires a password, so its proxy is required. [Development with OpenCode](#development-with-opencode) explains the setup.


### Docker secrets

The gateway converts each file in `/run/secrets/` into an environment variable. It uppercases the filename and replaces dashes with underscores. For example, `hermes_sandbox_ssh_private_key` becomes `HERMES_SANDBOX_SSH_PRIVATE_KEY`.

The dashboard applies the same conversion through its s6 initialization. Its password or password hash and session secret can therefore come from Docker secrets without appearing in the container's configured environment. The username remains `HERMES_DASHBOARD_BASIC_AUTH_USERNAME`. The client id and client secret of the sign-in at an identity provider come the same way, as the secrets `hermes_dashboard_oidc_client_id` and `hermes_dashboard_oidc_client_secret`.

The gateway strips trailing line breaks from a secret file and preserves line breaks inside it. The dashboard follows the same rule. The configuration reference lists the variables used by each service.


### Core variables

| Variable | Required | Description |
|---|---|---|
| `HERMES_SANDBOX_SSH_PUBLIC_KEY` | **yes** | Ed25519 public key for sandbox SSH access |
| `HERMES_SANDBOX_SSH_PRIVATE_KEY` | **yes** | Private key (`\n`-encoded), gateway → sandbox |
| `BIND_ADDRESS` | no | Host address the dashboard port 9119 is published on; unset or empty: `127.0.0.1`, the local machine alone. Access from the LAN needs a host address here, or `0.0.0.0` for every IPv4 address; the dashboard speaks plain HTTP and can read and change keys, so every address other than the loopback belongs behind a TLS reverse proxy, and the sandbox reaches a port published there. Docker Swarm ignores a host address in a port mapping, so a Swarm stack stays reachable on every address |

### Dashboard base path

`HERMES_BASE_PATH` places the dashboard below a path such as `https://swarm-01/hermes/`. Pages, assets, plugins, API calls, websockets and redirects use that prefix. Other services on the same host, such as Authentik below `https://swarm-01/auth/`, keep their addresses. Without the setting, the dashboard serves at the root. The reverse proxy forwards the original path unchanged.

| Variable | Default | Description |
|---|---|---|
| `HERMES_BASE_PATH` | *(empty)* | Path below which the dashboard serves, such as `/hermes`; empty or `/` serves at the root. Set on the dashboard service |

A swarm service below `/hermes` behind Traefik:

```yaml
services:
  hermes-dashboard:
    image: mwaeckerlin/hermes:dashboard
    command: ["dashboard", "--host", "0.0.0.0"]
    environment:
      HERMES_HOME: /opt/data
      HERMES_BASE_PATH: /hermes
      HERMES_DASHBOARD_BASIC_AUTH_USERNAME: admin
    secrets:
      - hermes_dashboard_basic_auth_password_hash
      - hermes_dashboard_basic_auth_secret
    volumes:
      - hermes-data:/opt/data
    deploy:
      labels:
        traefik.enable: "true"
        traefik.http.routers.hermes.rule: PathPrefix(`/hermes`)
        traefik.http.services.hermes.loadbalancer.server.port: "9119"
```

The reverse proxy forwards the original path without `stripprefix` middleware or its own redirect. The image redirects `/hermes` to `/hermes/` and discards incoming `X-Forwarded-Prefix` headers; `HERMES_BASE_PATH` determines the prefix. Requests outside that prefix still reach the dashboard at its root through its own port 9119, supporting the dashboard's self-test and clients inside the container.

An invalid `HERMES_BASE_PATH` stops dashboard startup with an error naming that variable. A valid value starts with `/` and contains path segments made of letters, digits and `. _ ~ -`. Values such as `hermes`, `/a b` and `/x/../y` are rejected.

### Dashboard sign-in

The dashboard signs its users in at an OpenID Connect identity provider such as Authentik. Opening the dashboard sends the browser straight to the identity provider; after the sign-in there, the browser returns into the dashboard signed in as that user, and the dashboard shows no form of its own. Dashboard and identity provider use the authorization code flow with PKCE. Issuer and client id switch the sign-in on and the password login off, even when the password login's user name and password stay set.

| Variable | Default | Description |
|---|---|---|
| `HERMES_DASHBOARD_OIDC_ISSUER` | *(empty)* | Issuer of the identity provider, such as `https://auth.example.org/application/o/hermes/` for the Authentik application `hermes`; the dashboard reads the discovery document below it |
| `HERMES_DASHBOARD_OIDC_CLIENT_ID` | *(empty)* | Client id of the dashboard at the identity provider; or the Docker secret `hermes_dashboard_oidc_client_id` |
| `HERMES_DASHBOARD_OIDC_CLIENT_SECRET` | *(empty)* | Client secret of a confidential client; empty: a public client. Pass it as the Docker secret `hermes_dashboard_oidc_client_secret`: `docker inspect` shows the variable with its value, and the shipped `docker-compose.yml` passes no such variable |
| `HERMES_DASHBOARD_OIDC_SCOPES` | `openid profile email` | Scopes the dashboard requests |
| `HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER` | *(empty)* | `true` admits an http issuer and the http addresses on its scheme, host and port; empty or `false`: the identity provider must use https, `localhost`, `127.0.0.1` and `::1` excepted; any other value stops the start with an error naming the setting, with an http or an https issuer |

The identity provider registers `<dashboard address>/auth/callback` as the redirect address, such as `http://swarm-01/hermes/auth/callback` for a dashboard below `/hermes`. Unless upstream's `HERMES_DASHBOARD_PUBLIC_URL` is set, the dashboard builds this address from the `Host` header of the request and its base path, so the reverse proxy forwards the original host. The dashboard reaches the issuer itself, at the address the browser uses, to read the discovery document, exchange the code and fetch the signing keys.

The dashboard admits every user the identity provider signs in for this client, and Hermes has one owner: everybody who signs in acts as that owner, with the same chats, memory, agent and terminal. The user's name only names the session. Who may sign in is therefore set at the identity provider; in Authentik, bind the application to the group of the intended people. The dashboard takes the user from the claim `sub`, the display name from `name`, and the email address from `email`.

The session needs no secret of the dashboard: its cookie holds the ID token of the identity provider, which the dashboard checks against the identity provider's signing keys on every request. A signed-in browser therefore stays signed in when the dashboard restarts, until the ID token expires; in Authentik, the access token validity of the provider sets that lifetime. `HERMES_DASHBOARD_BASIC_AUTH_SECRET` belongs to the password login only.

A swarm service below `/hermes`, signing in at Authentik below `/auth` on the same host over plain http:

```yaml
services:
  hermes-dashboard:
    image: mwaeckerlin/hermes:dashboard
    command: ["dashboard", "--host", "0.0.0.0"]
    environment:
      HERMES_HOME: /opt/data
      HERMES_BASE_PATH: /hermes
      HERMES_DASHBOARD_OIDC_ISSUER: http://swarm-01/auth/application/o/hermes/
      HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER: "true"
    secrets:
      - hermes_dashboard_oidc_client_id
      - hermes_dashboard_oidc_client_secret
```

In Authentik, the matching OAuth2/OpenID provider has the client type confidential, the strict redirect URI `http://swarm-01/hermes/auth/callback`, the scopes `openid`, `profile` and `email`, and a signing key such as `authentik Self-signed Certificate`, because the dashboard accepts ID tokens signed with RSA or ECDSA keys only; its application has the slug `hermes`.

The dashboard refuses an http issuer without `HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER=true`, and without another sign-in it then does not start: the password login does not take the place of the refused sign-in. The start output names the refused address, or the setting with its value.

Security trade-off: over http, the client secret, the authorization code, the tokens between dashboard and identity provider and the session cookies travel in clear text, and anybody who reads the network traffic can take over the session. The dashboard sets the session cookies without the `Secure` flag when the request arrives over http, so the sign-in works there. The setting therefore stays off by default, and it admits http only on the scheme, host and port of the configured issuer, so a discovery document that names another http host for any of its addresses is refused. This includes the revocation address, to which the dashboard sends the refresh token and the client secret when the user signs out. Upstream accepts http on `localhost`, `127.0.0.1` and `::1` with any issuer. Use it only on a network where nobody untrusted reads the traffic, and prefer https.

### Forge MCP servers

The agent reaches GitHub, Gitea and GitLab through MCP servers that hold the tokens; the sandbox gets their addresses and no token. The sandbox entrypoint exports every address that is set to `/etc/environment`, so the non-root SSH user can read it, and leaves out every address that is unset or empty. The sandbox reaches a server over a network it shares with it, such as `sandbox-mcp-github`.

| Variable | Required | Description |
|---|---|---|
| `MCP_GITHUB_URL` | no (compose default) | MCP GitHub endpoint used by sandboxed sessions. Default in this setup: `http://mcp-github:4000`. Empty: no GitHub for the agent. |
| `MCP_GITEA_URL` | no | MCP server of Gitea, such as `http://mcp-gitea:4000`, which holds the Gitea token. Empty by default: no Gitea for the agent. |
| `MCP_GITLAB_URL` | no | MCP server of GitLab, such as `http://mcp-gitlab:4000`, which holds the GitLab token. Empty by default: no GitLab for the agent. |

### Development with OpenCode

The shipped `opencode-delegation` skill instructs the agent to hand software development to [OpenCode](https://opencode.ai). It selects one of two locations:

- In the sandbox, OpenCode works on the agent's checkout with its tools and Docker. It comes with [mwaeckerlin/sandbox-base](https://github.com/mwaeckerlin/sandbox-base). The service `hermes-opencode-gateway`, using `mwaeckerlin/opencode:gateway`, adds credentials for LiteLLM models and Hindsight banks. The agent runs `opencode run "<task>"` in the checkout. The skill selects this mode by default when `OPENCODE_GATEWAY_URL` is set.
- On the central [OpenCode server](https://github.com/mwaeckerlin/opencode), work takes place in the server's workspace and can be followed in its web interface. `opencode-delegate "<task>"` sends the task through the HTTP API, waits for the answer and prints it with the session ID. `--session <id>` continues that session. The helper asks the server for its version first: a server of OpenCode 2 gets the API below `/api`, an older server of OpenCode 1, which answers that question with 404 or with its web page, the API of OpenCode 1. Any other answer, such as a 502 of a proxy whose server is away, ends the helper with exit code 5 and a message that names the status. With OpenCode 2 the task goes with an id of its own, and the helper prints the answer to that message, also when somebody else prompts the same session in the browser just before or after it, and without waiting for the end of that later task. The answer also takes in what the task gets back from a background job while it runs, such as the result of a subagent. A prompt that the browser sends into the running task ends that task's answer for the helper, which then prints the newest text before that prompt. A notification that another client queues after the task counts toward the task's answer, and work that a background job hands back after the task has ended is not waited for. The skill selects this mode when the user wants to follow or take over the work in a browser, or when no sandbox gateway is configured. The helper addresses the measured OpenCode 1.18 behavior in which `opencode run --attach` produced no answer text without a terminal.

| Variable | Required | Description |
|---|---|---|
| `OPENCODE_GATEWAY_URL` | no | Gateway of the OpenCode in the sandbox, `http://hermes-opencode-gateway:8080` in the compose file; set on the sandbox service, whose entrypoint exports it to `/etc/environment`; empty: no OpenCode in the sandbox |
| `OPENCODE_MODELS` | no | Comma separated model names of LiteLLM for the OpenCode in the sandbox, the first is the default; set on the sandbox service |
| `OPENCODE_SMALL_MODEL` | no | Model name of LiteLLM for small tasks of the OpenCode in the sandbox, such as session titles; set on the sandbox service; empty: OpenCode chooses |
| `HINDSIGHT_SHARED_BANK` | no | Memory bank shared by all agents, MCP server `hindsight-shared` of the OpenCode in the sandbox; set on the sandbox service; empty: none |
| `HINDSIGHT_OWN_BANK` | no | Memory bank of this agent, MCP server `hindsight-own` of the OpenCode in the sandbox; set on the sandbox service; empty: none |
| `HERMES_OPENCODE_URL` | no | URL of the central OpenCode server (port 4096), e.g. `http://opencode-sandbox:4096`; set on the sandbox service, whose entrypoint exports it to `/etc/environment`; empty: no delegation |
| `HERMES_OPENCODE_TIMEOUT` | no | Seconds the whole `opencode-delegate` command waits for OpenCode's answer before it gives up with a message (default `7200`), a whole number from 1 to 999999999; set on the sandbox service like the URL |

The service `hermes-opencode-gateway` takes `LITELLM_URL` and `HINDSIGHT_URL`, which default to `http://litellm:4000` and `http://hindsight:8888`. Its key files are `LITELLM_API_KEY_FILE` and `HINDSIGHT_API_KEY_FILE`. The sample connects it only to `sandbox-opencode-gateway`; the deployment must also connect the upstream services or provide reachable upstream addresses and the required secret mounts.

The sandbox reaches the central server directly, so it shares a network with it, and nothing else of the stack needs to. OpenCode's password (`OPENCODE_SERVER_PASSWORD_FILE` on the server of mwaeckerlin/opencode, `OPENCODE_PASSWORD` on a plain OpenCode 2 server) never belongs in the sandbox, because the agent could read it there. OpenCode 1 runs without a password unless one is set; then whoever reaches port 4096 controls OpenCode, so the network between the sandboxes and OpenCode is joined by nothing else. OpenCode 2 always asks for a password and generates a new one at every start when none is set. For OpenCode 2, and wherever the network between the sandboxes and OpenCode is not closed, give the server a fixed password, put a proxy in front of OpenCode that adds it as HTTP basic auth (user `opencode`), and point `HERMES_OPENCODE_URL` at the proxy. Without the proxy, `opencode-delegate` ends with exit code 5 and names the missing proxy.

### LLM providers

Configure at least one model provider. Obtain a key from [OpenRouter](https://openrouter.ai/keys), [Anthropic](https://console.anthropic.com/) or [OpenAI](https://platform.openai.com/api-keys), or configure another provider listed below. Without a provider, the gateway exits with an error on startup.

| Variable | Description |
|---|---|
| `OPENROUTER_API_KEY` | OpenRouter API key; the template selects `~moonshotai/kimi-latest` when this provider wins the main-model selection. |
| `ANTHROPIC_API_KEY` | Direct Anthropic (Claude) |
| `OPENAI_API_KEY` | Direct OpenAI; the template selects `gpt-4.6` when this provider wins the main-model selection. Also supplies Whisper/TTS when `VOICE_TOOLS_OPENAI_KEY` is unset |
| `GOOGLE_API_KEY` / `GEMINI_API_KEY` | Google Gemini |
| `LITELLM_BASE_URL` | LiteLLM proxy URL (OpenAI-compatible, e.g. `http://litellm:4000`) |
| `LITELLM_API_KEY` | API key for the LiteLLM proxy (optional) |
| `LITELLM_DEFAULT_MODEL` | Default model served by LiteLLM (default: `~moonshotai/kimi-latest`) |
| `HERMES_DEFAULT_MODEL` | Override auto-selected default (e.g. `anthropic/claude-opus-4.6`) |

`LITELLM_API_KEY` is optional; give a scoped LiteLLM key, ideally as the Docker secret `litellm_api_key`. The gateway sends it with every request, and it never reaches the agent (see [Secrets and the Agent](#security-model)). Without it, hermes sends the fixed placeholder `Authorization: Bearer no-key-required`, for a LiteLLM that needs no key or a proxy in front of it that sets the header.

OpenRouter requests go directly to `https://openrouter.ai/api/v1`. Use its model slug without an `openrouter/` routing prefix. For example, `openrouter/openai/gpt-5` is rejected with `HTTP 400: openrouter/openai/gpt-5 is not a valid model ID`. When OpenRouter wins the provider selection, the template uses `~moonshotai/kimi-latest`. Set `HERMES_DEFAULT_MODEL` to another slug, such as `anthropic/claude-3-opus`; [OpenRouter's model catalogue](https://openrouter.ai/models) lists the available names.

When OpenAI wins the provider selection, the template uses `gpt-4.6`. The API key supplies authentication; the model ID selects the model. Set `HERMES_DEFAULT_MODEL` to another OpenAI model ID to change it.

### Subscription login

LiteLLM can serve models of a subscription, such as a ChatGPT plan, whose login runs out from time to time; the plugin litellm-mysubs serves the page where the operator signs in again, `/mysubs` by default. With `LITELLM_SUBSCRIPTION_LOGIN_URL` the stack points the operator to that page in two places:

- **Dashboard:** a banner below the navigation of every page, "Model subscriptions" with the link "Sign in", which opens the page in a new tab. Without the variable the banner does not appear.
- **Chat:** when a request of the agent to a subscription model fails, the gateway posts the link into that conversation, once per turn however often hermes retries the request: "The model mysubs/openai-codex/gpt-5.5 failed with HTTP 401. Its subscription may need a new login: https://litellm.example.org/mysubs".

| Variable | Service | Default | Description |
|---|---|---|---|
| `LITELLM_SUBSCRIPTION_LOGIN_URL` | dashboard and gateway | — | http or https address of the login page, such as `https://litellm.example.org/mysubs`; unset or empty: no banner and no message |
| `HERMES_SUBSCRIPTION_MODEL_PREFIX` | gateway | `mysubs/` | the start of the name of every subscription model |

Both dashboard and gateway reject an invalid `LITELLM_SUBSCRIPTION_LOGIN_URL` at startup. Their error names the setting and a fixed reason; it omits the rejected value and parser exception text, which can contain credentials. The value must be an HTTP or HTTPS URL with a host, without spaces, control characters or embedded credentials. Examples of rejected values are `litellm.example.org/mysubs`, `ftp://litellm.example.org/mysubs` and `https://admin:secret@litellm.example.org/`. Every dashboard user can see the configured link.

#### Subscription models

Hermes calls `api_request_error` from `agent/turn_api_error.py` after a failed model request. The hook receives the model, HTTP status, session, turn, provider, error class and exception text. LiteLLM plugin error text can vary, so `subscription-login` matches the model name against `HERMES_SUBSCRIPTION_MODEL_PREFIX`. It posts the link for a matching model regardless of status; other models produce no link.

Setting the login URL enables `subscription-login` under `plugins.enabled` in `config.yaml`. The plugin posts into that turn's conversation. On the classic `hermes chat` CLI, the message appears at the end of the next turn.

### Alert webhook

The gateway takes alerts from Grafana and delivers each one into a chat as it is, without the agent and without a model call: the webhook platform of hermes with a route in `deliver_only` mode. The webhook listens on port 8644 of the gateway, which the stack publishes on no address of the host; the alert sender joins the network `grafana-gateway` and nothing else of the stack.

| Variable | Default | Description |
|---|---|---|
| `HERMES_WEBHOOK_DELIVER` | — | the chat platform the alerts go to, one the gateway is connected to: `telegram`, `discord`, `slack`, `signal`, `matrix`, `mattermost`, `whatsapp`, `email`, `ntfy`; unset: no webhook |
| `HERMES_WEBHOOK_CHAT_ID` | — | the chat on that platform, such as a Telegram chat id; unset: the home channel of the platform, such as `TELEGRAM_HOME_CHANNEL` |
| `HERMES_WEBHOOK_ROUTE` | `alert` | the last segment of the address, letters, digits, `_` and `-` |
| `HERMES_WEBHOOK_PROMPT` | `{title}`, a blank line, `{message}`, and a blank line and `Subscription login: <LITELLM_SUBSCRIPTION_LOGIN_URL>` when that is set | the message; `{field.subfield}` is a field of the alert's JSON, `{__raw__}` the whole JSON; a field the alert lacks stays as written |
| `WEBHOOK_SECRET` | — | the shared secret, required with `HERMES_WEBHOOK_DELIVER`; better the Docker secret `webhook_secret` |
| `HERMES_API_SERVER_ALIAS` | `hermes-gateway-api` in `docker-compose.yml`, empty in the image | a name the gateway carries on the network `dashboard-gateway` alone (`aliases`); the API server of the gateway (port 8642), which the dashboard asks at `GATEWAY_HEALTH_URL` for the state of the gateway, listens on the gateway's address on that network and on no other; a name that is malformed, does not resolve or leads out of the network of the gateway's interface stops the start of the gateway with a message that names the setting; empty: the loopback address |
| `API_SERVER_HOST` | — | the address the API server listens on, instead of the one of `HERMES_API_SERVER_ALIAS`; an address such as `0.0.0.0` puts port 8642 on every network of the gateway, `grafana-gateway` included |

The address of the alias is the one the kernel sends from to reach that name, checked against the network of the interface it leaves on. This is measured with Compose, where a container's name on a network resolves to the container itself (`tests/run-alert.sh`); in a swarm the name resolves to the virtual address of the service on its overlay network, which is not measured yet.

The start of the gateway stops with a message that names the setting when `HERMES_WEBHOOK_DELIVER` is `log` or no platform name, when the route holds another character, and when the secret is missing, blank or `INSECURE_NO_AUTH`. The secret never stands in `config.yaml`: hermes reads `WEBHOOK_SECRET` from the environment as the secret of the route.

#### Address and payload

- **Address:** `POST http://hermes-gateway:8644/webhooks/alert` (the last segment is `HERMES_WEBHOOK_ROUTE`), from a container on the network `grafana-gateway`, which compose names `<project>_grafana-gateway`, such as `hermes_grafana-gateway`; a stack of the alert sender declares it as an external network of that name.
- **Authentication:** the header `X-Gitlab-Token` with the secret itself. A request without it or with another secret answers 404, the answer of an unknown route, and delivers nothing.
- **Payload:** the default JSON of Grafana's webhook contact point; the default message takes its `title` and `message`.
- **Answers:** 200 with `{"status": "delivered", …}` once the chat accepts the message, 404 without the secret and for another route, 413 above 1MB, 429 above 30 requests per minute, and 502 when delivery fails, including when the chat server is unreachable.

In Grafana, the contact point of the integration "Webhook" takes the address above, the method POST, and under "Extra Headers" the header `X-Gitlab-Token` with the secret. Leave "HMAC Signature" empty.

#### Signatures

Hermes rejects the body-only HMAC in `X-Webhook-Signature` because a captured request can be sent again. Its V2 signs `<timestamp>.<body>` in the `X-Webhook-Signature-V2` header, while Grafana's HMAC with a timestamp header signs `timestamp + ":" + body`, so the two never match. Grafana therefore sends the secret itself in `X-Gitlab-Token`. See the [Grafana webhook documentation](https://grafana.com/docs/grafana/latest/alerting/configure-notifications/manage-contact-points/integrations/webhook-notifier/).

The secret travels unchanged over the webhook's plain HTTP connection, and a captured request can be repeated. Keep the `grafana-gateway` network limited to the intended sender and gateway.

#### Alertmanager

Alertmanager's `webhook_config` provides HTTP authentication and custom headers through `http_config.http_headers`; it has no body-signing option. Hermes also accepts the shared secret itself in `X-Gitlab-Token`. Configure that header with `http_headers.<name>.files` to read the secret from a file. The [Alertmanager configuration reference](https://prometheus.io/docs/alerting/latest/configuration/) documents these settings.

This sends the secret unchanged over the webhook's plain HTTP connection. Keep the `grafana-gateway` network limited to the intended sender and gateway. Alertmanager's default payload supplies neither `title` nor `message`, so set `HERMES_WEBHOOK_PROMPT` to its payload fields, for example `{status}: {commonLabels.alertname} {commonAnnotations.summary}`.

#### Webhook in the gateway

The webhook runs in the gateway process, alongside its keys and tokens. A flaw in that HTTP server can expose those credentials. The sample limits access through a dedicated network and a shared secret, and publishes no webhook host port. Its delivery-only route sends alerts straight to the chat without a model call. Hermes limits the request body to 1MB and a route to 30 requests per minute. A separate relay could keep the gateway off the sender's network; this stack includes no relay.

### Hindsight memory

[Hindsight](https://github.com/vectorize-io/hindsight) provides self-hosted agent memory. On the first start with `HERMES_MEMORY_PROVIDER=hindsight` and an empty data volume, the gateway installs the provider with `hermes plugins install hindsight --yes-deps --enable`. It uses the commit pinned in the Hermes plugin catalogue and resolves the plugin's Python dependencies. That start needs GitHub and PyPI; an installation failure prevents the gateway from starting without its configured memory.

Hermes publishes the installed plugin only if `config.yaml` stayed unchanged during installation. Dashboard initialization can rewrite that shared file, so the gateway retries installation up to `HERMES_PLUGIN_INSTALL_ATTEMPTS` times, five by default. An interrupted installation starts again after a gateway restart.

Later starts reuse the installed plugin, including after an image update. Run `hermes plugins update hindsight` in the gateway to update it to the commit pinned by the new image's catalogue. In the default `hybrid` memory mode, the agent automatically recalls and retains memories and has the tools `hindsight_retain`, `hindsight_recall` and `hindsight_reflect`. The installed catalogue plugin can provide additional memory tools. A second bank can be shared with other agents through an MCP server. The mode setting also supports automatic memory only or tools only.

| Variable | Default | Description |
|---|---|---|
| `HERMES_MEMORY_PROVIDER` | — | `hindsight` activates the provider |
| `HERMES_PLUGIN_INSTALL_ATTEMPTS` | `5` | attempts of the first install of the Hindsight plugin; a number of 1 or more |
| `HINDSIGHT_API_URL` | `https://api.hindsight.vectorize.io` in cloud mode; `http://localhost:8888` otherwise | Hindsight server or its proxy; an explicit URL takes precedence |
| `HINDSIGHT_MODE` | `local_external` | `local_external` for a self-hosted server; `cloud` for Hindsight Cloud |
| `HINDSIGHT_BANK_ID` | `hermes` | The agent's own memory bank |
| `HINDSIGHT_MEMORY_MODE` | `hybrid` | `hybrid` (automatic recall and retain plus tools), `context` (automatic only) or `tools` (tools only) |
| `HINDSIGHT_BUDGET` | `mid` | Recall thoroughness: `low`, `mid`, `high` |
| `HINDSIGHT_RETAIN_TAGS` | — | Tags on every retained memory, comma-separated |
| `HINDSIGHT_RETAIN_SOURCE` | — | `metadata.source` on every retained memory |
| `HINDSIGHT_TIMEOUT` | `120` | Seconds per request |
| `HINDSIGHT_SHARED_MCP_URL` | — | MCP endpoint of the shared bank, `http://<server>:8888/mcp/<bank>/`; rendered into `mcp_servers` as `hindsight-shared`, beside the servers of `HERMES_MCP_SERVERS_YAML` |

When `HERMES_MEMORY_PROVIDER=hindsight`, the gateway entrypoint writes the mode, server address, bank, memory mode, `auto_retain`, recall budget, retain tags and retain source to `$HERMES_HOME/hindsight/config.json` on every start. It sets `auto_retain=false` for tools-only mode and `true` for hybrid and context modes. `HINDSIGHT_TIMEOUT` remains an environment setting, and the shared MCP URL belongs to `config.yaml`. The Hindsight configuration file never holds a key. The Hindsight key (the server's `HINDSIGHT_API_TENANT_API_KEY`) is optional: give it to the gateway as `HINDSIGHT_API_KEY`, ideally as the Docker secret `hindsight_api_key`, or put a proxy in front of the server that adds `Authorization: Bearer <key>`. Either way it never reaches the agent.

### Messaging channels

Setting a channel's token enables that channel. An additional `enabled: true` setting is unnecessary.

| Variable | Description |
|---|---|
| `TELEGRAM_BOT_TOKEN` | Telegram bot token (from @BotFather) |
| `TELEGRAM_ALLOWED_USERS` | Comma-separated Telegram user IDs (default: open) |
| `TELEGRAM_HOME_CHANNEL` | Default chat for cron job notifications |
| `TELEGRAM_WEBHOOK_URL` | Switch to webhook mode (cloud deployments) |
| `DISCORD_BOT_TOKEN` | Discord bot token |
| `SLACK_BOT_TOKEN` | Slack bot OAuth token (`xoxb-…`) |
| `SLACK_APP_TOKEN` | Slack app-level token for Socket Mode (`xapp-…`) |
| `SLACK_ALLOWED_USERS` | Comma-separated Slack user IDs |
| `WHATSAPP_ENABLED` | `true` to enable. Run `hermes whatsapp` to pair. |
| `WHATSAPP_ALLOWED_USERS` | Comma-separated phone numbers |
| `GATEWAY_ALLOW_ALL_USERS` | `true` (Hermes default) = anyone in your chat groups can use the bot; set to `false` and configure per-platform `*_ALLOWED_USERS` for production. |

For Telegram bots created with @BotFather: if the bot should also work in group chats, run `/setprivacy` in BotFather and set the bot to `Disable`. Otherwise Telegram privacy mode will prevent the bot from seeing normal group messages.

For a user who needs pairing, the bot sends a random code to pass to its owner. The owner can manage access in the dashboard's Pairing tab, at `http://localhost:9119/pairing` in the sample. Pending requests show the platform, user, age and Approve button; approved users have a Revoke button. The code remains in the chat, and the tab approves the request directly without a CLI command.

### Command approvals

This deployment executes agent commands inside the isolated SSH sandbox. The sandbox has no gateway secrets, no LLM tokens, and no direct host filesystem access, so command approval prompts are disabled by default:

```yaml
approvals:
  mode: off
```

Use `HERMES_APPROVALS_MODE=manual` or `HERMES_APPROVALS_MODE=smart` if you run a different deployment where terminal commands can affect trusted systems.

### Tool API keys

| Variable | Description |
|---|---|
| `VOICE_TOOLS_OPENAI_KEY` | Whisper STT + OpenAI TTS. Defaults to `OPENAI_API_KEY` if unset. |
| `GROQ_API_KEY` | Groq free-tier Whisper STT |
| `EXA_API_KEY` | Exa web search |
| `FIRECRAWL_API_KEY` | Firecrawl web scrape / crawl |
| `PARALLEL_API_KEY` | Parallel web extract |
| `TAVILY_API_KEY` | Tavily web search / extract |
| `FAL_KEY` | fal.ai image generation |
| `TOOL_GATEWAY_DOMAIN` | Custom/Nous Tool Gateway base domain (optional) |
| `TOOL_GATEWAY_SCHEME` | Tool Gateway scheme, `https` by default upstream |
| `TOOL_GATEWAY_USER_TOKEN` | Tool Gateway auth token for custom/self-hosted deployments |
| `FIRECRAWL_GATEWAY_URL` | Firecrawl gateway endpoint override |
| `NOUS_BASE_URL`, `NOUS_INFERENCE_BASE_URL`, `HERMES_PORTAL_BASE_URL` | Nous Portal/inference endpoint overrides |
| `BROWSERBASE_API_KEY` | Browserbase cloud browser automation |
| `BROWSERBASE_PROJECT_ID` | Browserbase project ID |
| `ELEVENLABS_API_KEY` | ElevenLabs premium TTS |
| `GITHUB_TOKEN` | GitHub token (Skills Hub + higher rate limits) |

### Image generation

Direct fal.ai usage:

```env
FAL_KEY=...
HERMES_IMAGE_GEN_MODEL=fal-ai/gpt-image-2
HERMES_IMAGE_GEN_USE_GATEWAY=false
```

Nous Tool Gateway / custom gateway usage:

```env
HERMES_IMAGE_GEN_USE_GATEWAY=true
HERMES_IMAGE_GEN_MODEL=fal-ai/gpt-image-2
TOOL_GATEWAY_DOMAIN=nousresearch.com
TOOL_GATEWAY_SCHEME=https
TOOL_GATEWAY_USER_TOKEN=...
```

For complete control, override the rendered section directly:

```env
HERMES_IMAGE_GEN_YAML={"use_gateway":true,"model":"fal-ai/gpt-image-2"}
```

### Speech output

Hermes can reply to voice messages with synthesized speech. The template uses Microsoft TTS when no provider override or ElevenLabs key is set. Setting `ELEVENLABS_API_KEY` selects ElevenLabs; `HERMES_TTS_PROVIDER` takes priority.

Automatic language matching (`model_overrides.enabled: true`, the default) instructs the TTS provider to select a voice for the detected language of the text.

| Variable | Description |
|---|---|
| `HERMES_TTS_ENABLED` | `false` to disable voice replies to voice messages (default: `true`) |
| `HERMES_TTS_PROVIDER` | Explicit TTS provider; takes priority over key-based selection. Without an override, the template selects `elevenlabs` with its key or `microsoft` without it |
| `HERMES_TTS_MODEL_OVERRIDES_ENABLED` | `false` to disable automatic language-matched voice selection (default: `true`) |
| `HERMES_TTS_YAML` | Override the entire `tts:` section with a JSON/YAML string |

`HERMES_TTS_YAML` replaces the entire TTS section, including those individual settings.

While the agent's home in the sandbox is one of the write roots, which the backend `ssh` makes it, the plugin `sandbox-paths` refuses an `output_path` of `text_to_speech` under that home, because the tool writes on the gateway's own disk ([File tools](#file-tools)). Every other `output_path` stays as hermes handles it.

### Vision

Hermes configures the model for images under `auxiliary.vision`. The template selects the provider in this order: OpenRouter, Anthropic, Google, OpenAI, LiteLLM. Explicit vision settings replace the fields supported by the selected branch:

| Active key | Default vision provider & model |
|---|---|
| `OPENROUTER_API_KEY` | `openrouter` / `anthropic/claude-sonnet-4` |
| `ANTHROPIC_API_KEY` | `anthropic` / `claude-sonnet-4-5` |
| `GOOGLE_API_KEY` / `GEMINI_API_KEY` | `gemini` / `gemini-2.0-flash` |
| `OPENAI_API_KEY` | `openai` / `gpt-4o` |
| `LITELLM_BASE_URL` | LiteLLM proxy / `LITELLM_DEFAULT_MODEL` (or `gpt-4o`) |

| Variable | Description |
|---|---|
| `HERMES_VISION_PROVIDER` | Override `auxiliary.vision.provider` in the OpenRouter, Anthropic, Google, OpenAI and no-key branches. The LiteLLM branch ignores this setting and uses its base URL; `HERMES_AUXILIARY_YAML` replaces the entire section |
| `HERMES_VISION_MODEL` | Override the auto-selected vision model (`auxiliary.vision.model`) |
| `HERMES_AUXILIARY_YAML` | Override the entire `auxiliary:` section (compression + vision + web_extract) |

### Context compression

Hermes compresses long conversations with `auxiliary.compression`. Its template selects the provider in this order: OpenRouter, Anthropic, Google, OpenAI, LiteLLM. This order differs from the main model's. `HERMES_COMPRESSION_MODEL` replaces the compression model while keeping that provider:

| Active key | Provider | Default model |
|---|---|---|
| `OPENROUTER_API_KEY` | `main` (the main model's provider) | — (the main model) |
| `ANTHROPIC_API_KEY` | `anthropic` | `claude-haiku-4-5` |
| `GOOGLE_API_KEY` / `GEMINI_API_KEY` | `gemini` | `gemini-2.0-flash` |
| `OPENAI_API_KEY` | `https://api.openai.com/v1` | `o4-mini` |
| `LITELLM_BASE_URL` | LiteLLM proxy | `LITELLM_DEFAULT_MODEL` (or `gpt-4o-mini`) |
| none of them | `auto` | — |

| Variable | Description |
|---|---|
| `HERMES_COMPRESSION_MODEL` | Model of the context compression (`auxiliary.compression.model`); unset: the default of the table |

### Web search

The template selects the web backend in this order: Firecrawl, Parallel, Tavily, Exa. `HERMES_WEB_BACKEND` or `HERMES_WEB_YAML` takes priority over that selection.

| Variable | Description |
|---|---|
| `HERMES_WEB_BACKEND` | Force a specific backend: `firecrawl` \| `parallel` \| `tavily` \| `exa` |
| `HERMES_WEB_YAML` | Override the entire `web:` section with a JSON/YAML string |
| `FIRECRAWL_API_KEY` | Firecrawl API key (search + scrape + crawl) |
| `PARALLEL_API_KEY` | Parallel API key (search + extract) |
| `TAVILY_API_KEY` | Tavily API key (search + extract + crawl) |
| `EXA_API_KEY` | Exa API key (search + extract) |

### Browser automation

| Variable | Description |
|---|---|
| `HERMES_BROWSER_INACTIVITY_TIMEOUT` | Seconds before an idle browser session is auto-closed (default: `120`) |
| `HERMES_BROWSER_COMMAND_TIMEOUT` | Timeout in seconds for browser commands (default: Hermes built-in) |
| `HERMES_BROWSER_CDP_URL` | Attach to an existing Chrome via CDP URL instead of launching a headless browser |
| `HERMES_BROWSER_YAML` | Override the entire `browser:` section with a JSON/YAML string |

### PII redaction

When `HERMES_PRIVACY_REDACT_PII=true`, the gateway hashes phone numbers, user IDs and chat IDs in the system prompt before sending context to the LLM.

| Variable | Description |
|---|---|
| `HERMES_PRIVACY_REDACT_PII` | `true` to enable PII redaction (default: `false`) |
| `HERMES_PRIVACY_YAML` | Override the entire `privacy:` section with a JSON/YAML string |

### Response delay

These settings add a delay before replies in messaging platforms.

| Variable | Description |
|---|---|
| `HERMES_HUMAN_DELAY_MODE` | `off` (default) \| `natural` \| `custom` |
| `HERMES_HUMAN_DELAY_MIN_MS` | Minimum delay in ms (custom mode, default: `800`) |
| `HERMES_HUMAN_DELAY_MAX_MS` | Maximum delay in ms (custom mode, default: `2500`) |
| `HERMES_HUMAN_DELAY_YAML` | Override the entire `human_delay:` section |

### Prompt caching

These settings control the prompt cache duration for Claude models through the Anthropic API or OpenRouter.

| Variable | Description |
|---|---|
| `HERMES_PROMPT_CACHING_TTL` | Cache TTL: `5m` (default) or `1h` for long sessions with pauses |
| `HERMES_PROMPT_CACHING_YAML` | Override the entire `prompt_caching:` section |

### OpenRouter routing

These settings control OpenRouter's provider routing when `OPENROUTER_API_KEY` is set.

| Variable | Description |
|---|---|
| `HERMES_PROVIDER_ROUTING_SORT` | Sort strategy: `price` (default) \| `throughput` \| `latency` |
| `HERMES_PROVIDER_ROUTING_YAML` | Full `provider_routing:` override (supports `sort`, `only`, `ignore`, `order`, etc.) |

### Other settings

| Variable | config.yaml key | Description |
|---|---|---|
| `HERMES_UNAUTHORIZED_DM_BEHAVIOR` | `unauthorized_dm_behavior` | `pair` (default — send pairing code) \| `ignore` |
| `HERMES_TIMEZONE` | `timezone` | IANA timezone string (e.g. `Europe/Berlin`). Default: server-local time |
| `HERMES_FILE_READ_MAX_CHARS` | `file_read_max_chars` | Maximum characters per `read_file` call. Hermes default: 100 000 |

### Section overrides

The gateway renders `files/config.yaml.j2` into `config.yaml.rendered` and normally copies it to `config.yaml` in `/opt/data` on startup. Most top-level sections have a matching `HERMES_<SECTION>_YAML` override; a JSON object is also valid YAML. The table lists the supported sections:

| Variable | config.yaml section |
|---|---|
| `HERMES_MODEL_YAML` | `model:` |
| `HERMES_TERMINAL_YAML` | `terminal:` |
| `HERMES_COMPRESSION_YAML` | `compression:` |
| `HERMES_MEMORY_YAML` | `memory:` |
| `HERMES_SESSION_RESET_YAML` | `session_reset:` |
| `HERMES_STREAMING_YAML` | `streaming:` |
| `HERMES_SKILLS_YAML` | `skills:` |
| `HERMES_AGENT_YAML` | `agent:` |
| `HERMES_PLATFORM_TOOLSETS_YAML` | `platform_toolsets:` |
| `HERMES_APPROVALS_YAML` | `approvals:` |
| `HERMES_IMAGE_GEN_YAML` | `image_gen:` |
| `HERMES_STT_YAML` | `stt:` |
| `HERMES_TTS_YAML` | `tts:` |
| `HERMES_AUXILIARY_YAML` | `auxiliary:` (compression + vision + web_extract) |
| `HERMES_TOOL_OUTPUT_YAML` | `tool_output:` |
| `HERMES_WEB_YAML` | `web:` |
| `HERMES_BROWSER_YAML` | `browser:` |
| `HERMES_PRIVACY_YAML` | `privacy:` |
| `HERMES_VOICE_YAML` | `voice:` |
| `HERMES_HUMAN_DELAY_YAML` | `human_delay:` |
| `HERMES_PROMPT_CACHING_YAML` | `prompt_caching:` |
| `HERMES_PROVIDER_ROUTING_YAML` | `provider_routing:` |
| `HERMES_DELEGATION_YAML` | `delegation:` |
| `HERMES_MCP_SERVERS_YAML` | `mcp_servers:` |
| `HERMES_PLATFORMS_YAML` | `platforms:` (the alert webhook, see [Alert Webhook](#alert-webhook)) |
| `HERMES_PLUGINS_YAML` | `plugins:` (the plugin `subscription-login`, see [Subscription Login](#subscription-login)) |
| `HERMES_DISPLAY_YAML` | `display:` |
| `HERMES_FALLBACK_MODEL_YAML` | `fallback_model:` |

To add an MCP server:

The MCP server runs in a container of its own and is reached by its `url`:

```bash
HERMES_MCP_SERVERS_YAML='{"time":{"url":"http://mcp-time:8000/mcp"}}'
```

A server with `command` would run inside the gateway, with the gateway's secrets in its environment; the gateway refuses to start with one (see [Security Model](#security-model)).

To restrict a platform's toolsets:

```bash
HERMES_PLATFORM_TOOLSETS_YAML='{"telegram":["web","terminal","file","skills","todo"]}'
```

### Individual overrides

The table describes the values this template renders. A whole-section override replaces its individual settings. The sample forwards variables declared in its service's `environment`; additional template variables need an entry there or a Docker secret with the corresponding lowercase name.

| Variable | config.yaml path | Default |
|---|---|---|
| `HERMES_DEFAULT_MODEL` | `model.default` | auto-selected |
| `HERMES_MODEL_PROVIDER` | `model.provider` | `custom` with LiteLLM; otherwise `auto` |
| `HERMES_MODEL_BASE_URL` | `model.base_url` | — |
| `HERMES_MAX_TURNS` | `agent.max_turns` | `60` |
| `HERMES_GATEWAY_TIMEOUT` | `agent.gateway_timeout` | omitted; upstream default |
| `HERMES_GATEWAY_TIMEOUT_WARNING` | `agent.gateway_timeout_warning` | — |
| `HERMES_GATEWAY_DRAIN_TIMEOUT` | `agent.restart_drain_timeout` | — |
| `HERMES_REASONING_EFFORT` | `agent.reasoning_effort` | omitted; upstream default |
| `HERMES_AGENT_VERBOSE` | `agent.verbose` | `false` |
| `HERMES_COMPRESSION_ENABLED` | `compression.enabled` | `true` |
| `HERMES_COMPRESSION_THRESHOLD` | `compression.threshold` | `0.50` |
| `HERMES_COMPRESSION_MODEL` | `auxiliary.compression.model` | per provider (see [Context compression](#context-compression)) |
| `HERMES_MEMORY_ENABLED` | `memory.memory_enabled` | `true` |
| `HERMES_USER_PROFILE_ENABLED` | `memory.user_profile_enabled` | `true` |
| `HERMES_SESSION_RESET_MODE` | `session_reset.mode` | `both` |
| `HERMES_SESSION_RESET_IDLE_MINUTES` | `session_reset.idle_minutes` | `1440` |
| `HERMES_GROUP_SESSIONS_PER_USER` | `group_sessions_per_user` | `true` |
| `HERMES_STREAMING_ENABLED` | `streaming.enabled` | `false` |
| `HERMES_SKILLS_NUDGE_INTERVAL` | `skills.creation_nudge_interval` | `15` |
| `HERMES_STT_ENABLED` | `stt.enabled` | `true` |
| `HERMES_TTS_ENABLED` | `tts.enabled` | `true` |
| `HERMES_TTS_PROVIDER` | `tts.provider` | `microsoft` (or `elevenlabs` if key set) |
| `HERMES_TTS_MODEL_OVERRIDES_ENABLED` | `tts.model_overrides.enabled` | `true` |
| `HERMES_VISION_PROVIDER` | `auxiliary.vision.provider` | selected by the vision provider order; ignored in the LiteLLM branch |
| `HERMES_VISION_MODEL` | `auxiliary.vision.model` | auto-selected per provider (see Vision section) |
| `HERMES_WEB_EXTRACT_PROVIDER` | `auxiliary.web_extract.provider` | `auto` |
| `HERMES_WEB_EXTRACT_MODEL` | `auxiliary.web_extract.model` | — |
| `HERMES_FILE_READ_MAX_CHARS` | `file_read_max_chars` | — (Hermes default: 100 000) |
| `HERMES_TOOL_OUTPUT_MAX_BYTES` | `tool_output.max_bytes` | — (Hermes default: 50 000) |
| `HERMES_TOOL_OUTPUT_MAX_LINES` | `tool_output.max_lines` | — (Hermes default: 2000) |
| `HERMES_TOOL_OUTPUT_MAX_LINE_LENGTH` | `tool_output.max_line_length` | — (Hermes default: 2000) |
| `HERMES_WEB_BACKEND` | `web.backend` | auto-detected from API keys |
| `HERMES_BROWSER_INACTIVITY_TIMEOUT` | `browser.inactivity_timeout` | `120` |
| `HERMES_BROWSER_COMMAND_TIMEOUT` | `browser.command_timeout` | — |
| `HERMES_BROWSER_CDP_URL` | `browser.cdp_url` | — |
| `HERMES_PRIVACY_REDACT_PII` | `privacy.redact_pii` | `false` |
| `HERMES_VOICE_AUTO_TTS` | `voice.auto_tts` | `false` |
| `HERMES_VOICE_MAX_RECORDING_SECONDS` | `voice.max_recording_seconds` | `120` |
| `HERMES_HUMAN_DELAY_MODE` | `human_delay.mode` | — (`off`) |
| `HERMES_HUMAN_DELAY_MIN_MS` | `human_delay.min_ms` | `800` |
| `HERMES_HUMAN_DELAY_MAX_MS` | `human_delay.max_ms` | `2500` |
| `HERMES_PROMPT_CACHING_TTL` | `prompt_caching.cache_ttl` | — (`5m`) |
| `HERMES_PROVIDER_ROUTING_SORT` | `provider_routing.sort` | — (`price`) |
| `HERMES_UNAUTHORIZED_DM_BEHAVIOR` | `unauthorized_dm_behavior` | — (`pair`) |
| `HERMES_TIMEZONE` | `timezone` | — (server-local) |
| `HERMES_DISPLAY_TOOL_PROGRESS` | `display.tool_progress` | `all` |
| `HERMES_DISPLAY_COMPACT` | `display.compact` | `false` |
| `HERMES_DISPLAY_SKIN` | `display.skin` | `default` |
| `HERMES_MODEL_MAX_TOKENS` | `model.max_tokens` | omitted |
| `HERMES_TERMINAL_SSH_HOST` | `terminal.ssh_host` | hermes-sandbox |
| `HERMES_TERMINAL_SSH_USER` | `terminal.ssh_user` | somebody |
| `HERMES_TERMINAL_SSH_PORT` | `terminal.ssh_port` | 22 |
| `HERMES_TERMINAL_TIMEOUT` | `terminal.timeout` | 180s |
| `HERMES_TERMINAL_LIFETIME` | `terminal.lifetime_seconds` | 300s |
| `HERMES_APPROVALS_TIMEOUT` | `approvals.timeout` | omitted |
| `HERMES_COMPRESSION_TARGET_RATIO` | `compression.target_ratio` | 0.20 |
| `HERMES_COMPRESSION_PROTECT_LAST_N` | `compression.protect_last_n` | 20 |
| `HERMES_MEMORY_CHAR_LIMIT` | `memory.memory_char_limit` | 2200 |
| `HERMES_USER_CHAR_LIMIT` | `memory.user_char_limit` | 1375 |
| `HERMES_MEMORY_NUDGE_INTERVAL` | `memory.nudge_interval` | 10 |
| `HERMES_MEMORY_FLUSH_MIN_TURNS` | `memory.flush_min_turns` | 6 |
| `HERMES_SESSION_RESET_AT_HOUR` | `session_reset.at_hour` | 4 |
| `HERMES_STREAMING_EDIT_INTERVAL` | `streaming.edit_interval` | 0.3s; rendered when HERMES_STREAMING_ENABLED=true |
| `HERMES_STREAMING_BUFFER_THRESHOLD` | `streaming.buffer_threshold` | 40; rendered when HERMES_STREAMING_ENABLED=true |
| `HERMES_DELEGATION_MAX_ITERATIONS` | `delegation.max_iterations` | 50 |
| `HERMES_DELEGATION_MAX_CONCURRENT` | `delegation.max_concurrent_children` | omitted |
| `HERMES_DELEGATION_MAX_SPAWN_DEPTH` | `delegation.max_spawn_depth` | omitted |
| `HERMES_STT_LOCAL_MODEL` | `stt.local.model` | base |
| `HERMES_STT_LOCAL_LANGUAGE` | `stt.local.language` | omitted |
| `HERMES_DISPLAY_INTERIM_MESSAGES` | `display.interim_assistant_messages` | true |
| `HERMES_DISPLAY_BG_NOTIFICATIONS` | `display.background_process_notifications` | all |
| `HERMES_DISPLAY_SHOW_REASONING` | `display.show_reasoning` | false |
| `HERMES_DISPLAY_STREAMING` | `display.streaming` | true |
| `HERMES_CODE_EXECUTION_TIMEOUT` | `code_execution.timeout` | 300s; local code execution stays disabled |
| `HERMES_CODE_EXECUTION_MAX_TOOL_CALLS` | `code_execution.max_tool_calls` | 50; local code execution stays disabled |
| `HERMES_FALLBACK_MODEL` | `fallback_model.model` | anthropic/claude-sonnet-4; rendered when OPENROUTER_API_KEY is set |

### Configuration persistence

The gateway stores `config.yaml` in the `hermes-data` volume at `/opt/data`. Every start renders the template and environment into `config.yaml.rendered` and normally copies it to `config.yaml`. Change an [individual setting](#individual-overrides) or a [whole section](#section-overrides), then restart the gateway to apply it. This also applies the image's template defaults, including disabled command approvals.

`OVERWRITE_CONFIG=false` preserves an existing `config.yaml`. The gateway still produces `config.yaml.rendered` beside it, and uses that candidate as the active configuration only when `config.yaml` is absent. The isolation check reads the active configuration:

```bash
OVERWRITE_CONFIG=false npm start
```

### Operations

`docker compose ps` shows service and health status. The dashboard first probes `/health/detailed` with `API_SERVER_KEY` when configured, then falls back to public `/health` without the key. The gateway image's health check reads the configured API address and asks `/health`. A healthy listener does not establish that a model, memory or chat operation succeeds.

```bash
docker compose ps
docker compose logs hermes-gateway hermes-dashboard hermes-sandbox
npm run stop
```

`npm run stop` stops the sample stack and keeps its named volumes. `npm run start:daemon` rebuilds and starts it in the background. Preserve `hermes-data`, `hermes-workspace` and `hermes-docker` when replacing containers. Hindsight holds its memory in the separately deployed Hindsight service.

### Backup and restore

The stack keeps gateway and dashboard state in `hermes-data`, sandbox files in `hermes-workspace` and inner Docker data in `hermes-docker`. Stop the stack before backing up these volumes so its processes cannot change the files during the copy. Preserve file ownership when restoring them, then start the stack with the restored volumes attached. Hindsight memory belongs to the separately deployed Hindsight service and needs its own backup.

### File permissions

The workspace of the agent is the volume at `/home/somebody` in `hermes-sandbox`. The shipped `docker-compose.yml` keeps it in the volume `hermes-workspace` and sets no umask:

```yaml
services:
  hermes-sandbox:
    volumes:
      - hermes-workspace:/home/somebody
```

In the homes layout, the workspace is the folder `home/<user>/ai/agents/<agent>/` of the user's home, which Nextcloud, Jellyfin and Immich serve through group 500, and the sandbox and the gateway get `HERMES_UMASK`:

```yaml
services:
  hermes-gateway:
    environment:
      HERMES_UMASK: "0007"
  hermes-sandbox:
    environment:
      HERMES_UMASK: "0007"
    volumes:
      - /srv/ceph/home/<user>/ai/agents/<agent>:/home/somebody
```

On every start, the entrypoint of the sandbox gives the root of the workspace group 500 and mode 2770. The setgid bit gives every new file and folder group 500. On a folder with an ACL, the group bits of the mode are the ACL mask, so mode 2770 keeps the ACL entries of the root in force; the entrypoint does not change the default ACL. It changes nothing below the root: every file keeps its owner, group and mode, whoever wrote it. The agent's user `somebody` is a member of group 500, `shared-access`, so it reads and writes the files other services leave there. sshd reads the key of the gateway from `/etc/ssh/authorized_keys/somebody`, owned by root with mode 0644 and written by the entrypoint on every start, with `StrictModes yes`: a key file below a home its group may write would be refused. An older `~/.ssh/authorized_keys` stays in the workspace and is no longer read.

The agent keeps its own state in `.ssh`, `.hermes`, `.config`, `.local`, `.cache` and `.docker` of the workspace: its SSH keys, the skills and credential files hermes copies in, the configuration of tools such as gh and Docker, and the sessions of OpenCode. On every start, the entrypoint gives each of these folders the owner `somebody` and mode 0700, so group 500 opens none of them, even where the default ACL of the home grants it access. Where a link or a file stands in place of one of these folders, the sandbox does not start and names it. The user `somebody` creates a missing folder and sets the mode; root only gives a folder of another owner to `somebody`, and changes the entry itself, never the target of a link put there in the meantime. Files the agent writes into its workspace belong to its user and are visible in his file tools, including credentials the agent stores there itself, for example `~/.npmrc`. Credentials from the deploy lie in 0700 folders or outside the home.

Mode 2770 on the root lets group 500 create, rename and delete every entry in it, because Nextcloud must be able to delete the agent's files. A program of group 500 can therefore also put files in place that the agent's sessions run or read: `.profile` and `.bashrc`, which bash reads in every SSH session of the agent, `.gitconfig`, whose `core.fsmonitor` names a program git starts, or a folder `.ssh` with an `rc` file, which sshd runs at each login, after renaming the agent's own folder away. The agent runs them with its own rights, which include the operations of the MCP servers on GitHub, Gitea and GitLab. In the homes layout, group 500 reaches a home only through the tools of the user it belongs to, such as his Nextcloud, so only that user's own tools can change the files his agent starts with. A workspace that a program of another user reaches through group 500 belongs outside that home.

`HERMES_UMASK` sets the umask on `hermes-sandbox` and `hermes-gateway`. Set it on both. Unset or empty, both keep the default of their images. In the sandbox, `pam_umask` gives the agent's SSH sessions umask 0002, because `/etc/login.defs` of the image sets `USERGROUPS_ENAB yes` and no `UMASK`, and the user `somebody` has a group of its own name: the agent creates files with mode 664 and folders with 2775, readable for everybody and writable for group 500. Hermes in the gateway runs with umask 0022. With `0007`, every new file and folder is readable and writable for group 500 and closed to others. The file tool of the agent sets the mode of every new file to read and write minus the umask, so it follows the setting as the shell does. Mode 2770 on the root keeps others out of the workspace either way, but a file the agent copies or moves out of it keeps its mode. A value that is no octal umask from 0 to 0777 stops the start with an error that names the setting.

| Service | What gets the umask |
|---|---|
| `hermes-sandbox` | Every SSH session of the agent and every program it starts: its shell commands, its file tool, the files hermes copies into the sandbox, git, OpenCode and the Docker client. The entrypoint passes the value to `pam_umask`, which sets the umask of each SSH session. |
| `hermes-gateway` | Hermes, the Hindsight plugin install and every program hermes starts. The files root writes before hermes starts keep the default, because hermes reads them as another user. |

A file the agent changes keeps its mode. A file hermes copies into the sandbox, such as a skill, keeps at most the mode of its source.

The default stays the one of the images because the mode travels with a file. `COPY` in a Dockerfile keeps the mode a file has in the build context and gives the file to root, so a program that runs as another user in the built image cannot read a file the agent wrote under `0007`. With `HERMES_UMASK=0007`, a Dockerfile the agent builds sets the modes itself, such as `COPY --chmod=644`.

### Task storage

The TODO plugin stores its JSON at `$HERMES_HOME/todo-plugin/todos.json`. In the sample, gateway and dashboard share `hermes-data` at `/opt/data`; the SSH sandbox does not mount that volume. `HERMES_TODO_FILE` selects another file location:

```yaml
environment:
  HERMES_TODO_FILE: /opt/data/todo-plugin/todos.json
```


### Docker-in-Docker

The `hermes-dind` service provides an isolated Docker daemon for the sandbox. `DOCKER_HOST=tcp://hermes-dind:2375` is already configured in the sandbox container. To disable DinD, comment out the `hermes-dind` service and remove the `DOCKER_HOST` environment variable and the `depends_on` entry from the sandbox service.

DinD is needed where Hermes builds, runs and tests containerized applications for developers and DevOps engineers. For general use (writing, research, scripting), it is not needed.

The AI has full control of the DinD daemon. It can destroy all images/containers or exhaust disk space on the `hermes-docker` volume. DinD is isolated from the host Docker daemon and runs rootless, but within its own daemon the AI has unrestricted access. Enable only if you accept that risk.

#### Swarm

Docker Swarm does not support `privileged: true` in stack deploy files. Docker-in-Docker is therefore not supported in Swarm mode.

### Production deployment

Mount credentials as Docker secrets. For a Swarm deployment, enable the sample's encrypted overlay networks through `driver_opts.encrypted: "true"`.

Publish dashboard port 9119 through an authenticated TLS reverse proxy and restrict direct access with the host firewall. A deployment used only through chat platforms can keep that port unpublished.

Set `GATEWAY_ALLOW_ALL_USERS=false` and configure the per-platform user lists, such as `TELEGRAM_ALLOWED_USERS` and the corresponding `DISCORD_*` settings. Hermes defaults to open access.

## Development

```bash
npm run build      # docker compose build of all images
npm test           # resumes the suite through its journal (tests/regression.mjs)
npm run build:doc  # regenerate doc/ diagrams from README.md and ARCHITECTURE.md
```

The test registry is [TESTS.md](TESTS.md). `npm test` uses `tests/regression.mjs` to select the groups due under its journal and their prerequisites, including the required image builds. The pipeline runs the same groups in five ranges, `npm run test:range:contracts`, `test:range:e2e`, `test:range:base-path`, `test:range:oidc` and `test:range:opencode`, which test the images of `npm run build` without building them. The suite contains these checks:

- Documentation, Compose wiring, the pipeline's test ranges and runner locking: `tests/docs-contract.sh`, `tests/compose-contract.sh`, `tests/pipeline-contract.sh` and `test:lock`.
- The Python packages of the browser tests: `pip-audit` in a throwaway container, through `tests/audit.sh` (`npm run test:audit`).
- Frontend tests for the TODO, pairing and subscriptions plugins.
- Python tests in the image derived from the gateway, through `test/docker-compose.yml`: configuration rendering, TODO storage and API, pairing API, keyless LiteLLM requests, base path parsing, routing and startup hook, the sign-in patch, and the subscription URL, startup validation, dashboard API and gateway plugin.
- Real Hindsight memory through `tests/run-e2e.sh`, with credentials added by a proxy or held in the gateway.
- Dashboard navigation and login at the root and below `/hermes`, through Traefik without StripPrefix, on a network without internet access. `tests/run-base-path.sh` runs Chromium and Firefox, checks the page's request paths and verifies the subscription banner with and without its setting.
- The sign-in at Authentik over plain http, below `/hermes` behind Traefik, through `tests/run-oidc.sh`: Chromium and Firefox open the dashboard, sign in at Authentik and return without a form; the password login is off, forged callbacks are refused, and without its setting the dashboard refuses the http issuer.
- Alert delivery and subscription failure messages through `tests/run-alert.sh`, using ntfy as the chat and a LiteLLM service whose subscription model requests fail.
- Secret isolation through `tests/run-isolation.sh`, with the real agent searching for planted markers.
- Central OpenCode delegation and sandbox OpenCode through its gateway, in `tests/opencode-delegation.sh` and `tests/opencode-local.sh`.
- The forge MCP addresses and access paths through `tests/mcp-servers.sh`.

`tests/run-e2e.sh` rejects any occurrence of "warning" in the captured startup output of `gateway-memory-status` and `gateway-memory-status-login`, regardless of case. This check has no warning allowlist.

### Task API

The TODO plugin exposes `POST /api/plugins/todo/claim-next` to claim the first open task and `POST /api/plugins/todo/done/<id>` to mark an in-progress task done. The dashboard provides neither transition as a button. Its Accept, Reject and Delete actions use their own endpoints; deleting requires an accepted or cancelled task.

The cancel API accepts every declared task status, including states where the dashboard offers no Cancel button. These transitions describe the intended operator and agent workflow; the handler names do not establish separate authentication roles.

### Security workarounds

The [inspected Hermes manifest](https://github.com/NousResearch/hermes-agent/blob/bf0203a794a07aac3ff764972ab9087baa4e4f4e/pyproject.toml#L648-L659) declares a 3-day release-age limit when resolving its dependency lock and exempts `certifi`. Hindsight plugin dependencies follow their own version bounds, as described under [Remaining risks](#remaining-risks). A workaround must carry `SECURITY-WORKAROUND` and a review date at the affected source. `tests/docs-contract.sh` fails when such a date has passed.

### Images and tags

The stack builds three images, `mwaeckerlin/hermes:gateway`, `mwaeckerlin/hermes:dashboard` and `mwaeckerlin/hermes:sandbox`. The gateway and the dashboard build on `nousresearch/hermes-agent:latest`, the upstream Hermes this stack runs; the sandbox builds on `mwaeckerlin/sandbox-base`. The GitHub workflow `.github/workflows/docker.yml` calls the shared workflow of [mwaeckerlin/scratch](https://github.com/mwaeckerlin/scratch) on every push to `master`, and every hour it checks whether a parent image or a download changed or an image is a week old and then builds as well: it builds each image natively for amd64 and arm64 with `docker compose build`, tests the pushed images in one job per test range and architecture, and publishes one multi-platform image per tag. Every image is published under its tag, its tag with the build date, its tag with the version, and its tag with version and date. The gateway at version 1.0.2, built on 26 September 2026, carries these tags:

| Tag | Moves |
| --- | --- |
| `gateway` | with every build |
| `gateway-20260926` | with builds on that date |
| `gateway-1.0.2` | with every build of that version |
| `gateway-1.0.2-20260926` | with builds of that version on that date |

The version is the one in `package.json`. The repository needs the secret `DOCKERHUB_TOKEN`, a Docker Hub access token with read and write.

## Internals

### Base path mechanism

Upstream already serves the dashboard below a path when a proxy strips that path and names it in the header `X-Forwarded-Prefix`: the server writes the prefix into the page as `window.__HERMES_BASE_PATH__`, into the asset URLs of the page and the stylesheets, into the login page, the cookie paths and its redirects, and the browser bundle builds every API call, websocket, plugin URL and route from it. The image takes the place of that proxy, and changes one line of the bundle:

- **Hook** (`files/base-path/hermes_base_path.py`): the file `hermes-base-path.pth` in the site-packages of the hermes virtualenv calls `install()` at the start of every Python process of the virtualenv. Without `HERMES_BASE_PATH` it returns at once. With it, it waits for the import of `uvicorn.config` and wraps `Config.load`, which resolves the application uvicorn serves, so the dashboard's server serves through `BasePathApp`; a wrong value stops the start there with the message.
- **Requests** (`BasePathApp`, an ASGI application): every HTTP request and websocket below the base path reaches the dashboard without the base path and with `X-Forwarded-Prefix` set to it; the client's own header of that name is dropped. A root-absolute `Location` that does not lie below the base path gets it in front, and so does the absolute URL of the request itself on its host with a trailing slash added or dropped, which Starlette builds without the base path. Every other absolute `Location` stays, also one of the same host: with Authentik below `/auth` and the dashboard below `/hermes` on one host, the sign-in goes to `/auth/application/o/authorize/`. A `Location` already below the base path never gets it twice. `BasePathApp` changes no other header and no page: `Set-Cookie`, `Refresh`, HTML and scripts reach the browser as the dashboard writes them. The bare path is answered with a redirect to its slash form. Requests outside the base path reach the dashboard unchanged.
- **Preload helper** (the dashboard bundle in `$HERMES_WEB_DIST/assets`): upstream builds its bundle with Vite for the base `/`. A page the dashboard loads on demand, such as Pairing, is imported relative to its chunk and lands below the base path, but Vite's preload helper first preloads the page and its dependencies from `"/" + file`, its `assetsURL` function, which `X-Forwarded-Prefix` does not reach. The build replaces that function with one that puts `window.__HERMES_BASE_PATH__`, the prefix the page carries, in front; at the root that value is empty and the URLs stay as before.
- **Build check** (`files/base-path/install-hook.py`, run by `Dockerfile.dashboard`): counts the texts of upstream the mechanism relies on, the reading of `X-Forwarded-Prefix` and the prefix written into the page and into the login redirect, and stops the build with the file and the text when upstream changed them. It patches the preload helper only when the scripts of the bundle carry it exactly once, and otherwise stops the build with the count and the files. It then installs the `.pth` file and starts a fresh Python of the virtualenv once with and once without `HERMES_BASE_PATH`, to check that uvicorn serves through `BasePathApp` in the first case only.

### Sign-in mechanism

Upstream ships the OpenID Connect provider `self-hosted` and the password provider `basic` as plugins of the dashboard. With exactly one sign-in provider that has no password form, the dashboard sends a browser without a session straight to that provider's login. Upstream sets the session cookies without `Secure` on a request over http. Two of its checks stand in the way of a sign-in at Authentik over http, and the image changes both:

- **http issuer** (`plugins/dashboard_auth/self_hosted`): `_require_https_or_loopback()` refuses every http address outside `localhost`, for the issuer and for the authorization, token and key addresses of the discovery document. Upstream does not check the revocation address, to which it sends the refresh token and the client secret at sign-out; the image applies the same check to it. The patched function first calls `require_valid_setting()` of `files/dashboard-oidc/hermes_dashboard_oidc.py`, which makes the provider fail as a configuration error when `HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER` holds a value other than `true` or `false`, also beside an https issuer. Before it refuses an http address, it asks `admits_http()`, which admits it only while the setting is `true`, the issuer is http, and the address has the issuer's scheme, host and port. A refusal prints its reason to the start output, because upstream writes it to its log file alone.
- **Password login** (`plugins/dashboard_auth/basic`): `_settings()` first asks `basic_login_off()`, and skips the provider while issuer and client id are set, from the environment or from `dashboard.oauth.self_hosted` in `config.yaml`. With the sign-in at the identity provider configured, the password provider is never registered, also when the identity provider is refused.
- **Build check** (`files/dashboard-oidc/install.py`, run by `Dockerfile.dashboard`): counts the three upstream texts it changes and stops the build with the file and the count when one does not stand exactly once, before it changes any file. It then installs `hermes-dashboard-oidc.pth`, which puts the module on the path of the virtualenv, and starts a fresh Python of the virtualenv four times to check that the patched plugins admit the http issuer only with the setting, refuse every issuer on a malformed setting, refuse an http address of another host, also as the revocation address of a discovery document, and skip the password login only while issuer and client id are set.

### Architecture

![Service architecture](doc/architecture.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml architecture
actor User as user

cloud docker {

  node "mwaeckerlin/hermes:gateway" as gw {
    [Hermes Agent] as ctrl
    storage "hermes-data\n/opt/data" as cfg
    ctrl - cfg
  }

  node "mwaeckerlin/hermes:dashboard" as dash {
    [Dashboard] as ui
  }

  node "mwaeckerlin/hermes:sandbox" as sb {
    [SSH Daemon] as sshd
    storage "hermes-workspace\n/home/somebody" as ws
    sshd -right- ws
  }

  node "mwaeckerlin/dockindock" as dind {
    [Rootless Docker Daemon] as dd
    storage "hermes-docker\n/docker-data" as dv
    dd -left- dv
  }

  node "mwaeckerlin/mcp-github" as mcp {
    [GitHub MCP] as gh
  }
}

user --> ui : "HTTP :9119\n(web dashboard)"
user --> ctrl : "chat platforms"
ui --> ctrl : "GATEWAY_HEALTH_URL\nhttp://hermes-gateway:8642"
ctrl --> sshd : "SSH :22\n(execute commands)"
sshd -left-> dd : "docker\ntcp :2375"
sshd --> gh : "MCP :4000"
@enduml
```

</details>

## Licence

The [MIT licence](LICENSE) covers this repository. The images also include upstream software under its respective licences.
