- 2026-12-19 **1.0.22**
    - The gateway starts again on the current hermes image. hermes moved its file tools from `tools/file_tools.py` and `tools/patch_parser.py` to `tools/builtin/files/`, so the plugin `sandbox-paths` of 1.0.21 could not load, and the gateway did not start; 1.0.21 published no image. The plugin now imports from the new modules, whose functions it uses are unchanged.
    - When the plugin `sandbox-paths` fails to load, the start names its error after `ERROR: the plugin sandbox-paths did not load:`. hermes lists a plugin that failed to load as not enabled, and the check of 1.0.21 asked whether the plugin was enabled before it asked for an error, so it reported `is not enabled`, also when `plugins.enabled` named the plugin. The check now reads `plugins.enabled` itself, by the key and the name of the plugin, and a configuration it cannot read stops the start with an `ERROR` line.
    - The plugin `sandbox-paths` refuses `terminal`, `read_file`, `write_file`, `patch` and `search_files` with a `device` that names an SSH machine stored in the gateway. hermes runs such a call on that machine, which every user of the gateway reaches, after the plugin has checked the path against the agent's home in the sandbox. `device` `agent` and no `device` work as before.
    - A call of `write_file` or `patch` with `device` `user`, which runs on the user's own computer, passes the plugin `sandbox-paths` unchanged. 1.0.21 checked its path against the agent's home in the sandbox, so `notes.txt` became `/home/somebody/notes.txt` on the user's computer and a path such as `/Users/<name>/x` was refused.
- 2026-12-19 **1.0.21**
    - `HERMES_UMASK` on the sandbox and the gateway sets the umask of the agent's SSH sessions, of everything they start, and of hermes. With `0007`, every file and folder the agent creates is readable and writable for its group and closed to others, so services that share the workspace through its group, such as Nextcloud, can change them. Unset or empty, nothing changes. A value that is no octal umask from 0 to 0777 stops the start with an error that names the setting.
    - The sandbox gives the root of the workspace group 500 and mode 2770 on every start, and the agent's user is a member of group 500. Before, every start gave every file of the workspace to the agent's user and closed the root to its group, which took the files of other services from their owners and group write from an ACL on the root. Nothing below the root changes now. Group 500 can now create, rename and delete every entry of the root, so a program of group 500 can put files in place that the agent's sessions run, such as its shell start files or its git configuration; in the homes layout these programs are the user's own tools.
    - The sandbox reads the key of the gateway from a file outside the workspace that belongs to root, and sshd keeps checking the modes of the key; before, the key lay in the workspace, whose root group 500 may not write for that check. The key file in the workspace stays and is no longer read.
    - The folders where the agent keeps its keys, credential files, configuration and sessions get mode 0700 and the agent's user as owner on every start, so group 500 opens none of them. Where a link or a file stands in place of one of them, the sandbox does not start and names it.
    - The agent's file tools `write_file` and `patch` can write in its workspace again. The hermes image allows them only `/opt/data`, so hermes refused every write in the sandbox. With the terminal backend `ssh`, which the image sets, the gateway now adds the agent's home in the sandbox, `HERMES_SANDBOX_HOME`, default `/home/somebody`, to the roots the image or the operator set; a home in `/opt/data` or `/tmp` stops the start. A relative path starts in the agent's session folder in the sandbox. The file tools still refuse a path outside that home, a path with `..`, and the folders where the agent keeps its state, such as `.ssh` and `.hermes`. `text_to_speech` no longer writes under that home on the gateway's own disk; other output paths are unchanged. With another terminal backend, the file tools work as before. The gateway does not start without the plugin that enforces this, `sandbox-paths`; a `HERMES_PLUGINS_YAML` or a `config.yaml` kept with `OVERWRITE_CONFIG=false` names it in `plugins.enabled`. The health check of the gateway fails when hermes runs without that plugin or `config.yaml` no longer enables it, so Docker Swarm replaces the gateway, about 32 minutes after its start with the timing of the health check, which is unchanged.
- 2026-12-16 **1.0.20**
    - With `HERMES_BASE_PATH`, the sign-in at an Authentik on the same host as the dashboard, such as Authentik below `/auth` and the dashboard below `/hermes`, reaches Authentik. Since 1.0.11 the dashboard put the base path in front of every redirect to its own host, so the browser went to `/hermes/auth/application/o/authorize/` instead of `/auth/application/o/authorize/` and came back to the login of the dashboard. Now only the addresses of the dashboard itself get the base path, and an address already below it never gets it twice.
- 2026-12-15 **1.0.19**
    - A test of `opencode-delegate` that cannot build its situation, such as a held model request that never reaches the proxy, ends at once and names the step that failed; before, it waited for the timeout of the command, 600s.
    - The tests of `opencode-delegate` get their model answers from a scripted model, which answers from templates in the format that `openai/openai.go` of Ollama writes for its OpenAI-compatible API, in place of `qwen3:0.6b` in Ollama. The small model did not reliably give the requested text or make the requested tool call, and its runs were slow, so the pipeline of 1.0.18 failed. The OpenCode server stays real, and no real model is tested any more. The test group no longer needs the memory of a model server.
    - The test of the storage order finds a tool call where OpenCode 2 stores it, in a part of type `tool` that names the tool in `name`; it read `tool` before, so it never found the call. Where the run holds no call, the test prints the parts of its messages.
- 2026-12-14 **1.0.18**
    - `opencode-delegate` takes the old API of OpenCode 1 only where the server answers its version question with 404, or with 200 and no version, as OpenCode 1 answers with its web page. Any other answer, such as a 502 of a proxy whose OpenCode server is away, ends the command with exit code 5 and a message that names the status; before, the task went to the routes of OpenCode 1.
    - The tests of `opencode-delegate` run against the real OpenCode server with a real model, `qwen3:0.6b` in Ollama with a fixed seed, in place of simulated servers. A proxy before the model delays, holds or fails a request only where a test asks for it. The front before the OpenCode server adds its password and answers a few requests itself where a test stages a proxy or an older server: the version question with 404, 502 or an HTML page, the wait route with 404, and a wait with 204 while the session is idle. These tests run in the pipeline and not on a workstation, because the model server takes about 4GB of memory.
    - A test job of the pipeline runs its tests again when the pulled images changed, also on unchanged files. The test of the dashboard's WebSocket below the base path waits for the socket instead of reading it at a fixed moment, which failed in Firefox.
    - The browser and audit images of the tests set `PIP_ROOT_USER_ACTION=ignore`, so their build prints no warning about pip running as root.

- 2026-12-14 **1.0.17**
    - 1.0.17 publishes the content of 1.0.16, whose image was not published because one of its automatic tests failed in Firefox on arm64. The test clicked a tab of the dashboard while the dashboard still moved its tabs; it now waits until the tabs stand still.

- 2026-12-14 **1.0.16**
    - The dashboard signs its users in at an OpenID Connect identity provider such as Authentik: opening the dashboard leads straight to the identity provider and back into the dashboard signed in as that user, with no second form. Every user the identity provider admits acts as the one owner of Hermes. `HERMES_DASHBOARD_OIDC_ISSUER` and `HERMES_DASHBOARD_OIDC_CLIENT_ID` switch it on; client id and client secret can come as the Docker secrets `hermes_dashboard_oidc_client_id` and `hermes_dashboard_oidc_client_secret`, and the shipped `docker-compose.yml` passes no client secret variable, so the client secret comes as the Docker secret.
    - While the sign-in at the identity provider is configured, the password login is off, also when its user name and password stay set.
    - With the sign-in at the identity provider, a signed-in browser stays signed in when the dashboard restarts. The session needs no secret of the dashboard; `HERMES_DASHBOARD_BASIC_AUTH_SECRET` belongs to the password login only.
    - `HERMES_DASHBOARD_OIDC_ALLOW_HTTP_ISSUER=true` admits an identity provider over plain http, such as Authentik at `http://swarm-01/auth/`, for addresses on its own host and port. Without the setting, the dashboard refuses an http identity provider and does not start; a value other than `true` or `false` stops the start with any identity provider. A revocation address of the discovery document, which receives the refresh token and the client secret at sign-out, gets the same check as the other addresses.
    - `opencode-delegate` now hands tasks to a central server of OpenCode 2. OpenCode 2.5.1 serves its API below `/api` and answered the old request with HTTP 405; the command asks the server for its version and keeps the old API for a server of OpenCode 1. The sandbox check takes the version output `opencode v2.5.1`. OpenCode 2 always asks for a password, so the README asks for a fixed server password and a proxy that adds it, with `HERMES_OPENCODE_URL` pointing at the proxy. The task goes with an id of its own, and the command prints the answer to that message, also when another client prompts the same session just before or after it, or the run ends in the millisecond of the prompt, and without waiting for the run of a later prompt; the result of a background job that comes back while the run goes on belongs to the answer. A run that recovers from a failed step answers with exit code 0.
    - `HERMES_OPENCODE_TIMEOUT` limits the whole `opencode-delegate` command. Each request had the full timeout as its own limit, so the command could take almost twice the setting. A value that is no whole number of seconds from 1 to 999999999 ends the command with exit code 3 and a message that names the setting.

- 2026-12-09 **1.0.15**
    - The Hindsight test imports `_load_mcp_config` from `tools.mcp.transport`. The current Hermes image no longer has the module `tools.mcp.config`, and the test failed with `ModuleNotFoundError`.

- 2026-12-03 **1.0.14**
    - The dashboard port 9119 is published on `127.0.0.1` of the host unless `BIND_ADDRESS` names another address, as in the other stacks of the family. Previously, an unset `BIND_ADDRESS` published it on every host address, where the sandbox reached it through the host and only the dashboard's login stood in its way. Access from the LAN needs `BIND_ADDRESS`; a Docker Swarm stack ignores the host address and stays reachable on every address of its nodes.
    - Grafana sends the webhook secret in the extra header `X-Gitlab-Token` of its contact point. The current Hermes image rejects the body-only HMAC in `X-Webhook-Signature`, which Grafana sent before, as replayable, and answers a missing or wrong secret with 404 like an unknown route, where it answered 401.
    - The isolation test passes `PROBE_VARIABLES` to its probe skill, and the check of the gateway process finds Hermes started through the Python launcher of the current image.

- 2026-12-03 **1.0.13**
    - The Hindsight test reads the MCP configuration through `tools.mcp.transport`, where the current Hermes image keeps `_load_mcp_config`.
    - The base path test checks that the login form posts below the prefix and that the page names no font of its own server outside it; the current login page loads its fonts from Google Fonts. The banner design test sets the viewport on the page it opens.
    - The isolation test writes its probe skill through the service `isolation-probe-skill`, so compose creates the gateway's data volume with the owner labels of the stack; `run -v` created it without them, and every later test of the stack refused to remove it.

- 2026-12-03 **1.0.12**
    - `BIND_ADDRESS` selects the host address on which dashboard port 9119 is published. `127.0.0.1` limits it to the local machine. Without the setting, the port remains published on every IPv4 and IPv6 host address.
    - The README identifies the gateway and dashboard base image and explains the workflow's hourly rebuild check.
    - `ARCHITECTURE.md` describes the stack's services, networks, secrets and diagrams in the arc42 structure.
    - `LITELLM_SUBSCRIPTION_LOGIN_URL` adds a model subscription login banner to every dashboard page, at the root and below a base path. A malformed address prevents dashboard and gateway startup with an error naming the setting.
    - Refused subscription login addresses are reported through the setting name and a fixed reason. Diagnostics omit the rejected value and parser exception text, including credentials embedded in unreadable URLs or invalid ports.
    - A failed subscription model request posts the configured login link into its conversation once per turn. `HERMES_SUBSCRIPTION_MODEL_PREFIX` selects the model names, with `mysubs/` as its default.
    - Alerts of Grafana reach a chat without the agent: `HERMES_WEBHOOK_DELIVER` and `HERMES_WEBHOOK_CHAT_ID` name the chat, the alert is signed with the secret `webhook_secret`, the webhook listens on port 8644 of the gateway, which the stack publishes on no address of the host, the alert sender reaches it over the network `grafana-gateway`, and the message carries the login link when it is set
    - From the network `grafana-gateway` the webhook is the only port of the gateway that answers
    - `npm test` selects due build and test groups from a journal it resumes after an interruption, runs at most two at a time while enough memory stays free, runs again only the groups that have not passed on the current files, and runs chosen groups with `--only`
    - An exclusive flock serializes regression calls sharing a journal. The scheduler and its direct npm children hold the descriptor, including during a pause. Checkout-specific stacks use their own project names and images; cleanup checks containers, volumes and networks and retains foreign or unresolved resources.
    - The tests run the gateway, dashboard and sandbox images that `npm run build:check` builds under tags of the checkout, so a build of another checkout cannot replace an image between its build and its test; `npm run build` for the publication keeps its names
    - Regression contracts cover source contents and modification times, invalidation after an edit or byte-identical restoration, and prerequisites checked against the identity measured before admission. Resume reruns the affected groups, and the final verdict counts passes for the ending identity.
    - The ownership contracts include volume and network discovery by project label and name prefix, labels on the main and optional Swarm fixtures, and a source guard for Docker or Compose options joined to their values.
    - Source contracts cover failed Git listings before and during a run, with the same-directory Git control. Ownership checks reject failed image-list producers, failed or unreadable Compose rendering and failed source scans.
    - A push cancels the running pipeline of an earlier commit of the same branch; a pipeline started by hand continues
    - Hindsight cloud mode defaults to `https://api.hindsight.vectorize.io`; local modes retain `http://localhost:8888`, and an explicit `HINDSIGHT_API_URL` takes precedence. Previously, cloud mode without that setting used the local address.
    - Hindsight tools-only mode disables automatic turn retention while keeping the memory tools. Hybrid and context modes retain turns automatically.
    - The gateway's startup log states the template's provider selection order: LiteLLM, OpenRouter, OpenAI, Anthropic, then Google.
    - The gateway's startup log removes user information, query and fragment from the LiteLLM, Hindsight, shared bank and subscription login addresses. Earlier logs printed those values as configured, including credentials.
    - The browser tests run in Chromium and Firefox. Their image installs `libatomic1`, required by Playwright's Node.js driver and absent from the updated `python:slim` base.
    - The sandbox rejects an MCP address containing a username or password, with an error naming the variable. Accepted MCP addresses reach every agent shell.
    - A subscription failure without a turn ID also posts one login link per turn. Previously, each retry posted another link.
    - The dashboard reaches the health check of the gateway, where it asks for the state of the gateway: the API server of the gateway listens on the gateway's address on the network `dashboard-gateway` alone, the address of the name `HERMES_API_SERVER_ALIAS` (`hermes-gateway-api`) the gateway carries there, where it listened on the loopback address and the dashboard's request at `GATEWAY_HEALTH_URL` was refused
    - `HERMES_PLATFORMS_YAML` and `HERMES_PLUGINS_YAML` override the corresponding sections of `config.yaml`.
    - `MCP_GITEA_URL` and `MCP_GITLAB_URL` on the sandbox give the agent the addresses of an MCP server for Gitea and one for GitLab beside `MCP_GITHUB_URL`, each server holding its own token; each address reaches the agent only when it is set, both are empty by default, and the agent works with Gitea through `mwaeckerlin/mcp-gitea`
    - Gateway Docker secrets preserve internal line breaks and remove trailing line breaks. Previously, each line break became the literal characters `\n`, which also reached the provider at the end of a key.
    - New tests through the real gateway entrypoint cover `OVERWRITE_CONFIG=false`, the refused start with `terminal.env_passthrough`, `terminal.credential_files` or a local MCP server, and the validation and attempt limit of `HERMES_PLUGIN_INSTALL_ATTEMPTS`.
    - New Hindsight tests cover automatic recall and retain in hybrid mode, context and tools mode, `HINDSIGHT_RETAIN_SOURCE`, `HINDSIGHT_TIMEOUT`, cloud mode, the key as Docker secret `hindsight_api_key`, and a successful connect of the shared bank as MCP server.
    - New alert tests cover a template with a field of the alert, a missing field and `{__raw__}`, and the answers 413, 429 and 502. The running gateway process carries no `HERMES_INTERACTIVE` and has local code execution off, also when the caller sets both.
    - The compose contract checks `no-new-privileges` on gateway, dashboard and sandbox, the sandbox's limit of 256 processes, and `BIND_ADDRESS` set to `[::1]` or `0.0.0.0`. Its text checks no longer count a match as a failure when `grep -q` closed the pipe early.
    - The dashboard network test asks `/health/detailed` with the gateway's key and without it. The MCP test checks that the GitLab token stays in `mcp-gitlab`, and its token search counts only observations that ran; `tests/mcp-token-checks-contract.sh` covers that check.
    - `npm run test:audit` audits the Python packages of the browser tests with `pip-audit` in a throwaway container.

- 2026-10-27 **1.0.11**
    - The dashboard serves below a path of its own, such as `/hermes`, set with `HERMES_BASE_PATH`: the page, the assets, the pages loaded on demand such as Pairing with their dependencies, the plugin tabs, every API call, the websockets and the redirects lie below it, and the reverse proxy forwards the path unchanged, with no StripPrefix and no rewriting; unset, the dashboard serves at the root as before, and a malformed path stops its start with a message that names the variable
    - The sandbox passes `OPENCODE_SMALL_MODEL` to the OpenCode of the agent, the model of LiteLLM for small tasks such as session titles

- 2026-10-27 **1.0.10**
    - The agent develops with OpenCode in its own sandbox, on its own checkout, with its tools and its Docker: OpenCode comes with `mwaeckerlin/sandbox-base` and reaches LiteLLM and Hindsight through the new service `hermes-opencode-gateway`, which holds the keys; the sandbox takes `OPENCODE_GATEWAY_URL`, `OPENCODE_MODELS`, `HINDSIGHT_SHARED_BANK` and `HINDSIGHT_OWN_BANK`
    - The central OpenCode server stays for the work the user follows or takes over in the browser; the skill `opencode-delegation` says which of the two takes a task
    - The tests search a container log only after reading it whole: a search that stopped at the first match ended the log command early, and with `pipefail` the match counted as a miss

- 2026-10-22 **1.0.9**
    - The gateway starts again with the current Hermes, which refuses a lock file that is a link: the gateway kept `gateway.pid` and `gateway.lock` as links into `/tmp` and stopped right after its start banner with exit code 1; both are files of the data volume now, a link left by an earlier image is removed on start, and Hermes itself clears the files a stopped container left behind

- 2026-10-22 **1.0.8**
    - The model that compresses long conversations is a setting: `HERMES_COMPRESSION_MODEL` replaces it for every model provider, and without it each provider keeps the model it had
    - The ownership bootstrap of the data volume gets its user in the variables its image reads, `RUN_USER` and `RUN_GROUP`, where the stack passed a variable the image ignores; the owner stays the image's default user
    - The README describes the environment variables as the way to change a setting, with `OVERWRITE_CONFIG=false` to keep the configuration of the volume, where it described editing that file

- 2026-10-19 **1.0.7**
    - The gateway turns healthy in Docker Swarm: its health check asked `/healthz`, which the API server of hermes does not serve, so Swarm stopped the gateway again and again; it asks `/health` now and prints the answer or what it waits for
    - The gateway creates the key of its API server in the data volume when none is given, as the upstream image does, so the API server and its health check run also without a dashboard on the volume
    - The shared Hindsight bank is reached with the gateway's Hindsight key: its MCP entry carries the key as bearer, filled in by hermes when it connects, where Hindsight refused the connect with 401
    - Test suite: the OpenCode delegation contract waits until the sandbox has written the OpenCode URL into the environment of the SSH sessions, where it read the environment as soon as the skills were copied and failed when the URL came a moment later

- 2026-10-18 **1.0.6**
    - The gateway gets through its first start on an empty data volume that the dashboard shares: the install of the Hindsight plugin is tried again when hermes refuses to publish it because the dashboard rewrote `config.yaml` meanwhile, up to `HERMES_PLUGIN_INSTALL_ATTEMPTS` times (default 5), and a gateway restarted in the middle of the install gets through as well
    - Test suite: the Hindsight end-to-end tests start again with the current upstream hermes, which takes the base site-packages off the path when it selects the plugin's dependencies, so pytest lost the metadata of pluggy

- 2026-10-15 **1.0.5**
    - The dashboard takes its password and session key from Docker secrets, so a swarm deployment shows neither in its configuration
    - The gateway image builds and starts again with the current Hermes, which reads YAML with another library
    - Hindsight memory with the current Hermes, where Hindsight became a plugin: the gateway installs it into the data volume on its first start, which needs GitHub and PyPI once
    - The current Hermes holds back only its own new Python packages for 14 days, no longer those of a plugin: Hindsight's packages arrive without the waiting period, a risk named in the README

- 2026-09-29 **1.0.4**
    - Development goes to OpenCode: the agent hands software development tasks to the central OpenCode server set in `HERMES_OPENCODE_URL` and reports its result; the sandbox carries the OpenCode client
    - A delegation that gets no answer ends after `HERMES_OPENCODE_TIMEOUT` seconds (two hours by default) with a message, and an unreachable or refusing OpenCode server is named as such

- 2026-09-29 **1.0.3**
    - Long-term memory with a self-hosted Hindsight server: the agent recalls and retains in its own memory bank and reaches a bank shared with other agents; everything is set from the environment, and the Hindsight key is optional
    - LiteLLM needs only its address; its key is optional, for a LiteLLM that needs none or a proxy that adds it
    - The agent never gets a token, a key or a password: no secret of the gateway reaches the sandbox, proven on every build by a test that lets the real agent search for planted secrets
        - the gateway's SSH key no longer lies in the data volume, from where a configuration could copy it into the sandbox; an old key file in the volume is removed
        - the gateway refuses to start with a configuration that hands variables or files to the sandbox, or with an MCP server running inside the gateway
    - The agent is told never to ask for a password or token, and to warn first when you offer one
    - The dashboard starts again with the current Hermes, which requires a login: set a user name and a password (or its hash)

- 2026-09-26 **1.0.2**
    - Images are built and published for amd64 and arm64 on each change and weekly. Each has a base tag and aliases with its build date, version, and version plus date.
    - Pairing tab: approving a pending request works again with the current Hermes, which no longer hands out the pairing code; the tab approves the request itself and no longer shows an empty code column
    - The dashboard's frontend plugins are built on the mwaeckerlin build image instead of a foreign Node image
    - README: the pairing tab, the roles in the TODO tab, the rootless docker-in-docker and the GitHub MCP network are described as they are

- 2026-07-28 **1.0.1**
    - The sandbox's Docker service now uses rootless mwaeckerlin/dockindock in place of docker:dind. The daemon runs as an unprivileged user, and its images persist on its configured data path.
        - no host configuration is needed for this (no AppArmor profile, no sysctl change)
        - inner images from the previous root daemon are not reused; they are simply pulled again on first use
    - The sandbox now builds on mwaeckerlin/sandbox-base, which supplies the shared toolset, SSH configuration and Docker client. The Hermes sandbox adds its own skills and entrypoint.
    - Feature and test registers added (FEATURES.md, TESTS.md) with an automatic guard, plus a stack wiring contract test (only mwaeckerlin images deployed, docker host/port wiring, privileges, skills, ownership bootstrap)
