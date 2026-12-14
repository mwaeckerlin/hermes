# Hermes architecture

| Entry | Value |
| --- | --- |
| Reader | Operators who deploy the stack, developers who change it |
| Subject | The services of `docker-compose.yml`, their images, networks, volumes and secrets |
| Basis | `docker-compose.yml`, the Dockerfiles, `files/`, [README.md](README.md), [FEATURES.md](FEATURES.md), [TESTS.md](TESTS.md) |
| Date | 2026-12-01 |

The structure follows [arc42](https://arc42.org/). Every external product is named by its function and mapped to its supplier in section 12.2.

## 1. Introduction and Goals

The gateway runs the [agent runtime](#agent-runtime) and holds its model and channel credentials. The agent's terminal and file tools run in a separate SSH sandbox. Dedicated MCP and OpenCode gateway services supply credentialed access from that sandbox.

### 1.1 Requirements Overview

The operator configures and starts the stack. Users talk to the agent through the dashboard or a [chat platform](#chat-platform); the agent runs commands in the sandbox and reports their results. An [alert sender](#alert-sender) can deliver a message through the gateway into a chat. The dashboard and matching subscription-model failures provide the configured login link. [FEATURES.md](FEATURES.md) describes F1 to F22.

![hermes user story](doc/hermes-user-story.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml hermes-user-story
hide empty description
[*] --> Configured : operator writes .env
Configured --> Running : npm start
Running --> Dashboard : open http://localhost:9119/
Dashboard --> Dashboard : log in, TODO, pairing
Dashboard --> Login : banner link to the subscription login
Running --> Chat : message on a chat platform
Running --> Chat : alert from the alert sender
Working --> Chat : login link when a subscription model fails
Login --> Running : signed in again
Chat --> Working : gateway hands the task to the agent
Dashboard --> Working : task on the TODO board
Working --> Chat : answer in the conversation
Working --> Dashboard : task marked done
Running --> [*] : npm stop
@enduml
```

</details>

### 1.2 Quality Goals

| Goal | What it means | Feature |
| --- | --- | --- |
| Secret isolation | no token, key or password reaches the sandbox or anything the agent sees | F12, F13 |
| Configuration by environment | the gateway renders its template from environment settings on each start | F1 |
| Persistence | gateway data, workspace and inner images survive a recreate | F4, F6 |
| Published address | the dashboard is published on the loopback address of the host unless `BIND_ADDRESS` names another | F17 |

### 1.3 Stakeholders

| Role | Expectation |
| --- | --- |
| Operator | configures and starts the stack with environment variables and Docker secrets |
| Chat user | talks to the agent through a [chat platform](#chat-platform), manages tasks and pairing in the dashboard |
| Developer | changes images and tests, and finds every test in [TESTS.md](TESTS.md) |

## 2. Architecture Constraints

- The sandbox, the inner container runtime, the MCP service and the ownership service come from `mwaeckerlin/…` images; the gateway and the dashboard build on the image of the [agent runtime](#agent-runtime), `nousresearch/hermes-agent:latest`.
- No container mounts a directory of the host; data lives on named volumes.
- The agent's commands run as the sandbox's unprivileged SSH user. The gateway initializes its files as root, then switches to `hermes` before running the agent runtime. The dashboard retains its upstream s6 initialization, which starts as root and launches the dashboard as `hermes`. The rootless inner container runtime `hermes-dind` remains a privileged service.
- The gateway's template settings come from environment variables or Docker secrets and render into `config.yaml`.
- Every image is built by `docker compose build` and published by the shared workflow of `mwaeckerlin/scratch` on the [CI service](#ci-service), from the branch `master`.

## 3. Context and Scope

### 3.1 Business Context

![hermes context](doc/hermes-context.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml hermes-context
left to right direction
actor "Operator / chat user" as user
rectangle "Hermes sandbox stack" as stack
cloud "[[#chat-platform Chat platform]]" as chat
cloud "[[#model-provider Model provider]]" as model
cloud "[[#memory-service Memory service]]" as memory
cloud "[[#code-hosting-service Code hosting service]]" as code
cloud "[[#development-agent Development agent server]]" as dev
cloud "[[#alert-sender Alert sender]]" as alerts
cloud "[[#identity-provider Identity provider]]" as idp
user --> stack : dashboard
user --> idp : sign-in
stack --> idp : OpenID Connect
user --> chat : messages
chat --> stack : bot API
stack --> model : prompts
stack --> memory : recall, retain
stack --> code : MCP
stack --> dev : delegated task
alerts --> stack : signed alert
@enduml
```

</details>

### 3.2 Technical Context

| Partner | Interface | Direction |
| --- | --- | --- |
| Operator | HTTP on port 9119 of the host's loopback address, or of `BIND_ADDRESS` where it names another, the dashboard | in |
| [Chat platform](#chat-platform) | the bot API of each platform, from the gateway | out |
| [Model provider](#model-provider) or [model proxy](#model-proxy) | HTTPS API, keys in the gateway | out |
| [Memory service](#memory-service) | HTTP, `HINDSIGHT_API_URL`, `HINDSIGHT_SHARED_MCP_URL` | out |
| [Code hosting service](#code-hosting-service) | API through `mcp-github`, which alone holds `GITHUB_TOKEN`; Gitea and GitLab through the MCP servers that `MCP_GITEA_URL` and `MCP_GITLAB_URL` name, each holding its token | out |
| [Development agent server](#development-agent) | HTTP, `HERMES_OPENCODE_URL`, from the sandbox | out |
| [Tool services](#tool-service) | HTTPS APIs for web search, images and speech, keys in the gateway | out |
| [Alert sender](#alert-sender) | HTTP POST on port 8644 of the gateway, network `grafana-gateway`, with `webhook_secret` in `X-Gitlab-Token` | in |
| Login page of the [model proxy](#model-proxy) | the link `LITELLM_SUBSCRIPTION_LOGIN_URL` in the dashboard and in the chat, opened by the operator's browser | out |
| [Identity provider](#identity-provider) | OpenID Connect at `HERMES_DASHBOARD_OIDC_ISSUER`: the operator's browser signs in there, the dashboard reads discovery, token and keys there | out |

## 4. Solution Strategy

- The agent is treated as untrusted: the gateway runs the [agent runtime](#agent-runtime) and holds the secrets, and every terminal and file tool of the agent runs in the sandbox over SSH.
- Every credentialed service the sandbox uses runs in a container of its own that holds the key and adds it on the way: `mcp-github` for the [code hosting service](#code-hosting-service), `hermes-opencode-gateway` for the [model proxy](#model-proxy) and the [memory service](#memory-service).
- Dedicated networks connect the service pairs that communicate. Host-published ports provide additional access paths; dashboard authentication is a separate control.
- The gateway renders `config.yaml` from the environment on every start and refuses a configuration that hands variables or files to the sandbox.

## 5. Building Block View

### 5.1 Whitebox Stack

![hermes building blocks](doc/hermes-building-blocks.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml hermes-building-blocks
package "mwaeckerlin" {
  component "hermes-gateway" as gw
  component "hermes-dashboard" as dash
  component "hermes-sandbox" as sb
  component "hermes-opencode-gateway" as ocgw
  component "hermes-dind" as dind
  component "mcp-github" as mcp
  component "allow-write-access" as owner
}
package "Nous Research" {
  component "[[#agent-runtime Agent runtime]]" as rt
}
package "GitHub, Inc." {
  component "[[#code-hosting-service Code hosting service]]" as gh
}
package "Vectorize" {
  component "[[#memory-service Memory service]]" as hs
}
gw ..> rt : image
dash ..> rt : image
dash --> gw : health
gw --> sb : SSH
gw --> hs : memory
sb --> dind : Docker API
sb --> mcp : MCP
sb --> ocgw : models, banks
mcp --> gh : API
owner ..> gw : volume ownership
@enduml
```

</details>

### 5.2 Services

| Service | Image | Task | Volume |
| --- | --- | --- | --- |
| `hermes-gateway` | `mwaeckerlin/hermes:gateway` | runs the agent, holds its credentials, renders `config.yaml`, receives alerts on port 8644 and posts the subscription login link through `subscription-login` | `hermes-data` on `/opt/data` |
| `hermes-dashboard` | `mwaeckerlin/hermes:dashboard` | web dashboard with the sign-in at an [identity provider](#identity-provider) or a password login, TODO and pairing plugins, the subscription login banner of the plugin `subscriptions`, optional base path | `hermes-data` on `/opt/data` |
| `hermes-sandbox` | `mwaeckerlin/hermes:sandbox` | SSH sandbox on `mwaeckerlin/sandbox-base`, the agent's tools and the [development agent](#development-agent) | `hermes-workspace` on `/home/somebody` |
| `hermes-opencode-gateway` | `mwaeckerlin/opencode:gateway` | adds the keys of the [model proxy](#model-proxy) and the [memory service](#memory-service) for the [development agent](#development-agent) in the sandbox | none |
| `hermes-dind` | `mwaeckerlin/dockindock` | rootless inner container runtime for the sandbox, TCP port 2375 | `hermes-docker` on `/docker-data` |
| `mcp-github` | `mwaeckerlin/mcp-github` | MCP server for the [code hosting service](#code-hosting-service), holds `GITHUB_TOKEN` | none |
| `allow-write-access` | `mwaeckerlin/allow-write-access` | hands `hermes-data` to the user `somebody` on start | `hermes-data` on `/app` |

## 6. Runtime View

### 6.1 Message to Command

![hermes runtime message](doc/hermes-runtime-message.svg)

<details>
<summary>PlantUML source</summary>

```plantuml
@startuml hermes-runtime-message
actor User as user
participant "[[#chat-platform Chat platform]]" as chat
participant "hermes-gateway" as gw
participant "[[#model-provider Model provider]]" as model
participant "hermes-sandbox" as sb
user -> chat : message
chat -> gw : update
gw -> model : prompt with tools
model --> gw : tool call
gw -> sb : command over SSH
sb --> gw : output
gw -> model : output
model --> gw : answer
gw -> chat : answer
chat --> user : answer
@enduml
```

</details>

The gateway sends the command with SSH; the sandbox's `sshd` accepts no variable that the gateway passes, so a variable that a skill requests never reaches the sandbox.

### 6.2 Start of the Gateway

The entrypoint `files/gateway-entrypoint.sh` exports each secret file as an uppercase variable, writes the SSH private key to `/run/hermes-ssh` outside `$HERMES_HOME`, then removes `HERMES_SANDBOX_SSH_PRIVATE_KEY` from the environment. It always renders `config.yaml.rendered` from `files/config.yaml.j2`. It copies that candidate to `config.yaml` by default; `OVERWRITE_CONFIG=false` preserves an existing active file. The startup check examines the active configuration and rejects `terminal.env_passthrough`, `terminal.credential_files` and an MCP server with `command`.

### 6.3 Alert and Subscription Login

The [alert sender](#alert-sender) posts to `http://hermes-gateway:8644/webhooks/<route>`. Its `X-Gitlab-Token` header carries `webhook_secret`. The [agent runtime](#agent-runtime) compares it with the secret, renders the route's template from the JSON payload and delivers the text to the [chat platform](#chat-platform) selected by `HERMES_WEBHOOK_DELIVER`. This `deliver_only` route makes no agent or model call. The webhook returns 200 once the chat accepts the message.

When a request of the agent to a model whose name starts with `HERMES_SUBSCRIPTION_MODEL_PREFIX` fails at the [model proxy](#model-proxy), the runtime fires the plugin hook `api_request_error` on a worker thread that carries the session of the turn; the plugin `subscription-login` posts the login link once per turn into that conversation with `post_message`. The dashboard asks its plugin API `/api/plugins/subscriptions/login-url` behind its login and shows the link in the slot `header-banner`.

### 6.4 Development Task

The skill `opencode-delegation` selects the [development agent](#development-agent) in the sandbox by default. It reaches the [model proxy](#model-proxy) and [memory service](#memory-service) through `hermes-opencode-gateway`. For work followed in a browser, or when no sandbox gateway is configured, `opencode-delegate` submits the task to `HERMES_OPENCODE_URL`. It asks `GET /api/info` first: a server of OpenCode 2 gets its API below `/api`, a server that answers 404, or 200 without a version, gets the API of OpenCode 1, and any other status ends the command with exit code 5. The helper waits for the answer, with a default timeout of 7200s for the whole command.

## 7. Deployment View

### 7.1 Single Host

`npm start` runs the sample services on one host with the [container engine](#container-engine), using `docker compose`. Its networks connect these service pairs:

| Network | Services |
| --- | --- |
| `gateway-sandbox` | `hermes-gateway`, `hermes-sandbox` |
| `dashboard-gateway` | `hermes-dashboard`, `hermes-gateway` |
| `sandbox-dind` | `hermes-sandbox`, `hermes-dind` |
| `sandbox-mcp-github` | `hermes-sandbox`, `mcp-github` |
| `sandbox-opencode-gateway` | `hermes-sandbox`, `hermes-opencode-gateway` |
| `grafana-gateway` | `hermes-gateway` and the [alert sender](#alert-sender) of another stack |

The sample publishes dashboard port 9119 on the host's loopback address unless `BIND_ADDRESS` selects another. The gateway webhook listens on port 8644 across the gateway's networks and requires `webhook_secret`, which the sandbox and dashboard do not hold. On `grafana-gateway`, that webhook is the gateway's only listener. The API on port 8642 binds to the gateway's address selected by `HERMES_API_SERVER_ALIAS` on `dashboard-gateway`, where the dashboard reads gateway health.

### 7.2 Docker Swarm

On a swarm, the networks get `driver_opts.encrypted: "true"`, the credentials come as Docker secrets, and the dashboard is reached through a TLS reverse proxy, below `HERMES_BASE_PATH` where the proxy shares one address. Docker Swarm ignores the host address of a port mapping, so `BIND_ADDRESS` has no effect there.

### 7.3 Images

The shared workflow of `mwaeckerlin/scratch` builds `gateway`, `dashboard` and `sandbox` on every push to `master` and in its hourly check, natively for amd64 and arm64, tests the pushed images in one job per test range and architecture, and publishes each under its tag, the tag with the build date, the tag with the version and the tag with version and date on the [image registry](#image-registry).

## 8. Cross-cutting Concepts

### 8.1 Secrets

The gateway receives its model, channel and memory credentials as Docker secrets or environment variables. The sandbox receives the SSH public key and service addresses. The keys used through its [development agent](#development-agent) remain in `hermes-opencode-gateway`. GitHub's token stays in `mcp-github`; Gitea and GitLab tokens stay in their separately deployed MCP servers. The dashboard accepts its own login credentials and session secret, and the client id and client secret of its sign-in at the [identity provider](#identity-provider), through Docker secrets.

### 8.2 Configuration

The template reads the gateway's environment. The sample forwards the variables declared in `docker-compose.yml`; additional template variables require a service environment entry or the corresponding Docker secret. `OVERWRITE_CONFIG=false` preserves an existing `config.yaml`, while the newly rendered candidate remains in `config.yaml.rendered`. With the memory provider enabled, its `hindsight/config.json` is rendered on every start regardless of that switch.

### 8.3 Persistence and Ownership

The sample persists gateway and dashboard data in `hermes-data`, sandbox files in `hermes-workspace` and inner Docker data in `hermes-docker`. The external memory service keeps its own storage. `allow-write-access` prepares ownership of `hermes-data` at startup.

### 8.4 Base Path

With `HERMES_BASE_PATH`, the dashboard serves every page, asset, plugin, API call, websocket and redirect below that path; `files/base-path/` patches the built bundle at image build time, and the reverse proxy forwards the path unchanged.

### 8.5 Subscription Login

`LITELLM_SUBSCRIPTION_LOGIN_URL` is parsed by one module, `files/subscription-login/hermes_subscription_login_url.py`, which both images put on the path of their Python environment with a `.pth` file. The dashboard's copy stops the start of its server on a malformed address, as `HERMES_BASE_PATH` does; the gateway entrypoint runs the same check before it renders `config.yaml`, and the address enables the plugin `subscription-login` there.

### 8.6 Dashboard Sign-in

With `HERMES_DASHBOARD_OIDC_ISSUER` and `HERMES_DASHBOARD_OIDC_CLIENT_ID`, the dashboard signs its users in at the [identity provider](#identity-provider) through the provider `self-hosted` of the [agent runtime](#agent-runtime), and the password provider stays unregistered, so the dashboard sends a browser without a session straight there. `files/dashboard-oidc/` patches both plugins at image build time: `HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER=true` admits an http issuer and the http addresses on its scheme, host and port, a revocation address of the discovery document gets the same check as the other addresses, a value of the setting other than `true` or `false` stops the start, and the build stops when upstream changed the code the patch replaces.

### 8.7 Tests

`npm test` schedules the journal's due groups: image builds, register checks, plugin and Python tests, memory, base path, sign-in at the identity provider, isolation, OpenCode, MCP and alert end-to-end tests, the Compose contract and the `pip-audit` of the browser tests' Python packages. Source identity and prerequisite checks govern reuse and admission. The scheduler and its direct npm children share the journal lock; a separate checkout stack lock serializes each Compose stack. Cleanup checks containers, volumes and networks before removing the stack. The pipeline runs the groups in five ranges (`npm run test:range:*`), each in a job of its own, on the images its build job pushed; `tests/pipeline-contract.sh` keeps the ranges and the groups in step. [TESTS.md](TESTS.md) maps the registered cases and their scope.

## 9. Architecture Decisions

### 9.1 Sandbox over SSH

The agent's terminal and file tools run in a separate container over SSH, and local execution in the gateway is off: a command of the agent cannot read the process environment that holds the secrets.

### 9.2 Rootless Inner Container Runtime

`mwaeckerlin/dockindock` runs the sandbox's Docker daemon as an unprivileged user. The service still needs `privileged: true`; rootless execution does not establish protection against every container or host vulnerability.

### 9.3 Isolated Credentials

`mcp-github` holds the forge token. `hermes-opencode-gateway` holds the model and memory credentials and adds each to its corresponding route. The agent can use the permissions those credentials grant.

### 9.4 Dashboard Address

The dashboard port lies on the loopback address `127.0.0.1` of the host unless `BIND_ADDRESS` names another, as in the other stacks of the family. A port published on another address of the host is reachable from every bridge network through the host, the sandbox's included, so the default keeps the sandbox and the LAN out; access from the LAN needs `BIND_ADDRESS`. The dashboard speaks plain HTTP and can read and change keys, so every address other than the loopback belongs behind a TLS reverse proxy. Docker Swarm ignores the host address, so a Swarm stack stays reachable on every address of its nodes.

### 9.5 Alert Signature over the Body

The [agent runtime](#agent-runtime) rejects the body-only HMAC V1 as replayable. With a timestamp header, the [alert sender](#alert-sender) signs `timestamp:body`, while the runtime's V2 expects `<timestamp>.<body>` under another header, so the two never match. The sender therefore sends the secret itself in `X-Gitlab-Token`, which a captured request carries again; the network `grafana-gateway` and the secret limit who can capture and send one.

### 9.6 Subscription Model by Name

The plugin `subscription-login` recognises a subscription model by its name, not by the error text: the hook carries the text, but the text of an expired login comes from the plugin of the [model proxy](#model-proxy) and is not fixed.

### 9.7 Sign-in Patch of the Agent Runtime

The [agent runtime](#agent-runtime) refuses an http issuer and offers no setting for it, and it registers its password provider beside the provider `self-hosted`, which keeps a form in front of the [identity provider](#identity-provider). The image therefore patches both plugins at build time instead of keeping a fork of them: the patch inserts two calls into upstream functions and leaves the rest of the plugins as upstream ships them. The build counts the replaced upstream texts and stops when upstream changed them, so a new upstream version cannot silently drop the http admission or bring the password form back.

## 10. Quality Requirements

### 10.1 Quality Scenarios

| Scenario | Expected result | Test |
| --- | --- | --- |
| The real agent searches the sandbox for planted secret markers | no marker is found | `tests/run-isolation.sh` |
| A configuration enables variable/file passthrough or a local MCP command | the isolation helper rejects it, and the real entrypoint stops before starting Hermes | `tests/test_isolation_check.py` and `tests/run-e2e.sh`: env_passthrough_stops_the_entrypoint, credential_files_stop_the_entrypoint, local_mcp_server_stops_the_entrypoint |
| The stack is started without `BIND_ADDRESS` | the dashboard port lies on the loopback address of the host, and the sandbox reaches it on no address | `tests/compose-contract.sh`, `tests/run-isolation.sh` |
| The stack is started with `BIND_ADDRESS` | the dashboard port lies on that address alone | `tests/compose-contract.sh` |
| The dashboard is opened below `/hermes` | every request of the page stays below `/hermes` | `tests/run-base-path.sh` |
| The dashboard with the sign-in at the identity provider is opened | the browser signs in at the identity provider and returns into the dashboard without a password form; a forged return opens no session | `tests/run-oidc.sh` |
| The identity provider uses http and `HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER` is not `true` | the dashboard refuses the issuer and does not start | `tests/run-oidc.sh` |
| An alert arrives without the secret, or with a body-only HMAC | it is refused with 404 and reaches no chat | `tests/run-alert.sh` |
| A subscription model fails in a conversation | the conversation receives the login link once | `tests/run-alert.sh` |

## 11. Risks and Technical Debt

### 11.1 Risks

- A flaw in the [agent runtime](#agent-runtime), a plugin or a gateway dependency can expose the credentials held by the gateway.
- The rule against asking for secrets is an instruction to the model; nothing technical stops a question in the chat.
- Whoever logs in on the dashboard can read and change keys and configuration; a configuration changed there is checked at the next start only.
- The SSH key of the sandbox lies in the gateway; the gateway connects with `StrictHostKeyChecking=no` and relies on the isolation of the Docker network.
- The Python dependencies of the [memory service](#memory-service) plugin follow its version bounds. The inherited manifest of the [agent runtime](#agent-runtime) declares a 3-day release-age limit for its own dependency lock with a CA-store exception; that declaration does not establish an install-time waiting period for the plugin. The dependency-policy task remains in [TODO.md](TODO.md).
- The central [development agent server](#development-agent) without a password trusts every container on its network.
- The alert webhook runs inside the gateway process and can expose that process's credentials if compromised. Its shared secret travels in a header, so a captured request can be repeated (9.5).
- Every account the [identity provider](#identity-provider) signs in for the dashboard acts as the one owner of Hermes, with the same chats, memory, agent and terminal; the binding of the application at the identity provider alone limits who that is.
- With `HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER=true`, the client secret, the authorization code, the tokens and the session cookies travel in clear text; whoever reads the network traffic can take over a session.

### 11.2 Technical Debt

- `hermes-dind` runs with `privileged: true`.
- The gateway and the dashboard build on an image outside `mwaeckerlin/…`, the image of the [agent runtime](#agent-runtime) itself.
- The dashboard image patches two sign-in plugins of the [agent runtime](#agent-runtime) (9.7); a change of the replaced upstream code stops the build until the patch is adapted.

## 12. Glossary

### 12.1 Terms

| Term | Meaning |
| --- | --- |
| Gateway | the service `hermes-gateway`, which runs the agent and holds the secrets |
| Sandbox | the service `hermes-sandbox`, where the agent's commands and files run |
| Skill | an instruction file of the agent, such as `files/SKILL.md` |
| MCP | Model Context Protocol, the interface between the agent and a tool server |

### 12.2 Logical Designations

<table>
<thead><tr><th>Logical designation</th><th>Description</th><th>Company in the UK</th><th>Company in Switzerland</th></tr></thead>
<tbody>
<tr><td><a id="agent-runtime"></a>Agent runtime</td><td>the agent software that the gateway and the dashboard run, from the image <code>nousresearch/hermes-agent</code></td><td colspan="2">Nous Research</td></tr>
<tr><td><a id="model-provider"></a>Model provider</td><td>the service of the language model that answers the agent</td><td colspan="2">Anthropic, OpenAI, Google, OpenRouter</td></tr>
<tr><td><a id="model-proxy"></a>Model proxy</td><td>an OpenAI-compatible endpoint in front of several model providers, self-hosted</td><td colspan="2">BerriAI (LiteLLM)</td></tr>
<tr><td><a id="chat-platform"></a>Chat platform</td><td>the messaging service through which a user talks to the agent</td><td colspan="2">Telegram Messenger, Meta (WhatsApp), Discord, Salesforce (Slack)</td></tr>
<tr><td><a id="memory-service"></a>Memory service</td><td>the self-hosted long-term memory with the agent's own bank and a bank shared with other agents</td><td colspan="2">Vectorize (Hindsight)</td></tr>
<tr><td><a id="code-hosting-service"></a>Code hosting service</td><td>the service that holds the repositories the agent works on</td><td colspan="2">GitHub, Inc.; Gitea (CommitGo, Inc., or the operator's own instance); GitLab (GitLab Inc., or the operator's own instance)</td></tr>
<tr><td><a id="development-agent"></a>Development agent server</td><td>the coding agent, in the sandbox on the agent's own checkout and as the central server of the cluster that a user can follow in the browser</td><td colspan="2">OpenCode, open-source project</td></tr>
<tr><td><a id="tool-service"></a>Tool service</td><td>web search, content extraction, image generation, speech and browser automation for the agent</td><td colspan="2">Exa, Firecrawl, Parallel, Tavily, fal, ElevenLabs, Browserbase, Groq</td></tr>
<tr><td><a id="alert-sender"></a>Alert sender</td><td>the monitoring service that posts alerts to the webhook of the gateway</td><td colspan="2">Grafana Labs (Grafana), Prometheus project (Alertmanager)</td></tr>
<tr><td><a id="identity-provider"></a>Identity provider</td><td>the self-hosted OpenID Connect service at which the operator signs in to the dashboard</td><td colspan="2">Authentik Security (authentik)</td></tr>
<tr><td><a id="image-registry"></a>Image registry</td><td>the registry that serves the published images</td><td colspan="2">Docker, Inc.</td></tr>
<tr><td><a id="container-engine"></a>Container engine</td><td>Docker Engine with Compose and Swarm, which runs the stack and its test stacks</td><td colspan="2">Docker, Inc.</td></tr>
<tr><td><a id="ci-service"></a>CI service</td><td>the service that runs the workflow which builds, tests and publishes the images</td><td colspan="2">GitHub, Inc.</td></tr>
</tbody>
</table>
