#!/usr/bin/env bash
# The agent's workspace and its group (tests/umask.yml). The root of the
# workspace belongs to group 500 with mode 2770; sshd reads the key of the
# gateway outside it, owned by root, with StrictModes. With HERMES_UMASK=0007 on
# sandbox and gateway, the real agent, driven by the scripted model of
# tests/scripted-model, writes a file with its file tool and a folder and a
# file through its shell in the sandbox: each is readable and writable for group
# 500 and closed to others, and a process of group 500 that is not the agent
# reads and writes them. A restart keeps the ACL of the root and the owner of
# every file another writer left, and a file 1000:1000 mode 0640 of an earlier
# version stays readable for group 500 through the ACL. Group 500 reads none of
# the folders where the agent keeps its keys, configuration and sessions. The
# file tools write a relative path in the home of the sandbox and refuse the
# folders of the agent's state, a path outside the home and one with '..';
# patch refuses a file there by path and, with a main model of the OpenAI
# family, by a V4A header; text_to_speech refuses the path of the home on the gateway, and the gateway,
# which has a folder of its own there, gets no file of the agent. hermes in the
# gateway runs with umask 0007 and with the write roots /opt/data and the home;
# with a local or an empty backend the home stays out of the roots, and the
# older env_type counts where backend is missing. The plugin marks the process
# of `gateway run`, `hermes status` leaves the mark alone, and the HEALTHCHECK
# fails without that mark, with the mark of another process, or when
# config.yaml no longer enables the plugin. Without HERMES_UMASK both keep the
# umask of the image. A value that is no octal umask, a home of /, with '..',
# in /opt/data or in /tmp, and a missing or disabled plugin sandbox-paths stop
# the start.
#
# Needs the gateway and sandbox images of this checkout (`npm run build:check`).
# Usage: tests/umask.sh

set -uo pipefail
cd "$(dirname "$0")"
source stack.sh
stack_use hermes-umask

WORK="$(mktemp -d)"
COMPOSE=(docker compose -f umask.yml)
PASS=0
FAIL=0
declare -a FAILED_NAMES

_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }

cleanup() {
    local status=$?
    rm -rf "${WORK}"
    stack_exit "${status}"
}
trap cleanup EXIT
stack_down > /dev/null || exit 1

# the key of this run, as the gateway holds one; the gateway reads \n as a
# line break
ssh-keygen -q -t ed25519 -N "" -C umask-test -f "${WORK}/key"
HERMES_UMASK_TEST_PUBLIC_KEY="$(cat "${WORK}/key.pub")"
PRIVATE="$(cat "${WORK}/key")"
HERMES_UMASK_TEST_PRIVATE_KEY="${PRIVATE//$'\n'/\\n}"
export HERMES_UMASK_TEST_PUBLIC_KEY HERMES_UMASK_TEST_PRIVATE_KEY
unset PRIVATE

HOME_DIR=/home/somebody
PROBE="${HOME_DIR}/umask-probe"
PATHS=("${PROBE}" "${PROBE}/written-by-the-file-tool.txt" "${PROBE}/shell" "${PROBE}/shell/written-by-the-shell.txt")
# the folders of the agent's own state, closed to group 500, from the list both
# images read
mapfile -t PRIVATE_DIRS < <(grep -v -e '^#' -e '^$' ../files/agent-state-folders)
# a process of group 500 that is not the agent, as a file server
PEER=(exec -T -u 33:500 umask-sandbox)

# started <service> [<count>]: the entrypoint of the sandbox starts sshd last,
# and says so, once per start
started() {
    local id log
    id=$("${COMPOSE[@]}" ps -q "$1")
    for _ in $(seq 1 120); do
        log=$(docker logs "${id}" 2>&1)
        [[ $(grep -c '==== Starting SSH Daemon ====' <<< "${log}") -ge ${2:-1} ]] && return 0
        sleep 1
    done
    echo "${log}"
    return 1
}

echo "==> The agent's workspace and its group"
# the scripted model gets its files before it starts
if ! "${COMPOSE[@]}" create umask-model > "${WORK}/create.log" 2>&1 \
    || ! docker cp scripted-model "$("${COMPOSE[@]}" ps -aq umask-model):/tmp/" > /dev/null \
    || ! "${COMPOSE[@]}" up -d umask-model umask-sandbox umask-sandbox-default > "${WORK}/up.log" 2>&1; then
    _fail "stack_starts" "$(tail -n 30 "${WORK}/create.log" "${WORK}/up.log")"
fi
for sandbox in umask-sandbox umask-sandbox-default; do
    LOG=$(started "${sandbox}") || _fail "${sandbox}_started" "the entrypoint did not start sshd: $(tail -n 15 <<< "${LOG}")"
done
MODEL_UP=false
for _ in $(seq 1 60); do
    if "${COMPOSE[@]}" exec -T umask-sandbox curl -sf -m 5 -o /dev/null http://umask-model:8000/v1/models; then
        MODEL_UP=true
        break
    fi
    sleep 2
done
[[ "${MODEL_UP}" == true ]] || _fail "model_answers" "$("${COMPOSE[@]}" logs --tail 15 umask-model 2>&1)"
# umask-gateway has a folder of its own at the path of the agent's home in the
# sandbox, writable for hermes (uid 10000): a file of the agent that landed on
# the gateway would stand there
"${COMPOSE[@]}" run --rm --no-deps --entrypoint chown umask-gateway 10000:10000 "${HOME_DIR}" > "${WORK}/gateway-home.log" 2>&1 \
    || _fail "gateway_home_prepared" "$(tail -n 10 "${WORK}/gateway-home.log")"
# gateway_home: what stands in that folder of the gateway
gateway_home() {
    "${COMPOSE[@]}" run --rm --no-deps --entrypoint find umask-gateway "${HOME_DIR}" -mindepth 1 2>&1
}

# the root of the workspace after the first start: the volume holds the home of
# the image, 750 somebody:somebody, as an earlier version left it
FOUND=$("${COMPOSE[@]}" exec -T umask-sandbox stat -c '%a %u:%g' "${HOME_DIR}" 2>&1)
if [[ "${FOUND}" == "2770 1000:500" ]]; then
    _pass "workspace_root_is_2770_group_500"
else
    _fail "workspace_root_is_2770_group_500" "found: ${FOUND}"
fi

SSHD=$("${COMPOSE[@]}" exec -T umask-sandbox sshd -T 2>&1)
if grep -qx 'strictmodes yes' <<< "${SSHD}" && grep -qx 'authorizedkeysfile /etc/ssh/authorized_keys/%u' <<< "${SSHD}"; then
    _pass "sshd_reads_the_key_outside_the_workspace_with_strict_modes"
else
    _fail "sshd_reads_the_key_outside_the_workspace_with_strict_modes" "$(grep -E '^(strictmodes|authorizedkeysfile) ' <<< "${SSHD}" || tail -n 5 <<< "${SSHD}")"
fi
FOUND=$("${COMPOSE[@]}" exec -T umask-sandbox stat -c '%a %U:%G %n' /etc/ssh/authorized_keys /etc/ssh/authorized_keys/somebody 2>&1)
if [[ "${FOUND}" == $'755 root:root /etc/ssh/authorized_keys\n644 root:root /etc/ssh/authorized_keys/somebody' ]]; then
    _pass "key_file_belongs_to_root"
else
    _fail "key_file_belongs_to_root" "found: ${FOUND}"
fi
# a login with the key of the gateway; its session is in group 500
LOGIN=$(docker cp "${WORK}/key" "$("${COMPOSE[@]}" ps -q umask-sandbox):/tmp/umask-key" 2>&1 \
    && "${COMPOSE[@]}" exec -T umask-sandbox ssh -i /tmp/umask-key -o BatchMode=yes -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR somebody@localhost id -Gn 2>&1)
if [[ " ${LOGIN} " == *" shared-access "* ]]; then
    _pass "ssh_login_with_the_key_in_group_500"
else
    _fail "ssh_login_with_the_key_in_group_500" "found: ${LOGIN}"
fi

# PAM of each sandbox: the setting in both session files, or the line of the
# image without options
FOUND=$(for sandbox in umask-sandbox umask-sandbox-default; do
    "${COMPOSE[@]}" exec -T "${sandbox}" grep -hE '^session[[:space:]]+optional[[:space:]]+pam_umask\.so' /etc/pam.d/common-session /etc/pam.d/common-session-noninteractive 2>&1
done)
if [[ $(grep -cE 'pam_umask\.so umask=0007 nousergroups$' <<< "${FOUND}") -eq 2 && $(grep -cE 'pam_umask\.so$' <<< "${FOUND}") -eq 2 ]]; then
    _pass "pam_umask_in_both_session_files"
else
    _fail "pam_umask_in_both_session_files" "found: ${FOUND}"
fi

# ask <gateway> <prompt> [<compose run options…>]: one run of `hermes -z`,
# which the scripted model answers with the call of the tool the prompt names
ask() {
    local gateway="$1" prompt="$2"
    shift 2
    timeout 600 "${COMPOSE[@]}" run --rm --no-deps "$@" "${gateway}" -z "${prompt}" 2>&1
    echo "==== exit $?"
}
WRITE_PROMPT="Use the write_file tool, then reply with exactly: written"
# agent <gateway>: the agent of the gateway writes with its file tool, then
# with its shell
agent() {
    ask "$1" "${WRITE_PROMPT}"
    ask "$1" "Use the terminal tool, then reply with exactly: done"
}
# calls: the tool calls the scripted model answered and the tool results it
# received, for a failure message
calls() {
    "${COMPOSE[@]}" logs --no-log-prefix umask-model 2>&1 | grep -E '^(ANSWER 200 POST /v1/chat/completions tool-call|RESULT) ' | tail -n 10
}

# modes <sandbox>: mode, owner and path of what the agent wrote, one line each
modes() {
    "${COMPOSE[@]}" exec -T "$1" stat -c '%a %U:%G %n' "${PATHS[@]}" 2>&1
}

# expected <folder mode> <file mode>: the lines modes prints for them; the
# setgid root gives each the group shared-access
expected() {
    printf '%s somebody:shared-access %s\n' "$1" "${PATHS[0]}" "$2" "${PATHS[1]}" "$1" "${PATHS[2]}" "$2" "${PATHS[3]}"
}

RUN=$(agent umask-gateway)
FOUND=$(modes umask-sandbox)
if [[ "${FOUND}" == "$(expected 2770 660)" ]]; then
    _pass "agent_writes_group_rw_with_umask_0007"
else
    _fail "agent_writes_group_rw_with_umask_0007" "found: ${FOUND}; tool calls: $(calls); agent: $(tail -n 40 <<< "${RUN}")"
fi

# peer_writes <name> <file>: group 500 reads the file of the agent and appends
peer_writes() {
    local output
    if output=$("${COMPOSE[@]}" "${PEER[@]}" sh -c 'cat "$1" > /dev/null && echo "written by group 500" >> "$1"' sh "$2" 2>&1); then
        _pass "$1"
    else
        _fail "$1" "${output}"
    fi
}
peer_writes group_500_reads_and_writes_the_file_of_the_file_tool "${PATHS[1]}"
peer_writes group_500_reads_and_writes_the_file_in_a_new_folder "${PATHS[3]}"

# a file the agent changes keeps its mode: the file tool writes the file of the
# file tool again, after it got mode 0640, and replaces the line of group 500
RUN=$("${COMPOSE[@]}" exec -T umask-sandbox chmod 0640 "${PATHS[1]}" 2>&1 && ask umask-gateway "${WRITE_PROMPT}")
FOUND=$("${COMPOSE[@]}" exec -T umask-sandbox sh -c 'stat -c "%a %U:%G" "$1" && cat "$1"' sh "${PATHS[1]}" 2>&1)
if [[ "${FOUND}" == $'640 somebody:shared-access\nwritten by the file tool' ]]; then
    _pass "file_tool_keeps_the_mode_of_a_file_it_changes"
else
    _fail "file_tool_keeps_the_mode_of_a_file_it_changes" "found: ${FOUND}; tool calls: $(calls); agent: $(tail -n 20 <<< "${RUN}")"
fi

# without the setting, pam_umask of the image gives the session umask 0002:
# /etc/login.defs sets USERGROUPS_ENAB yes and no UMASK, and somebody has a
# group of its own name
RUN=$(agent umask-gateway-default)
FOUND=$(modes umask-sandbox-default)
if [[ "${FOUND}" == "$(expected 2775 664)" ]]; then
    _pass "agent_writes_with_the_image_default_without_umask"
else
    _fail "agent_writes_with_the_image_default_without_umask" "found: ${FOUND}; tool calls: $(calls); agent: $(tail -n 40 <<< "${RUN}")"
fi

# the workspace as production has it: an ACL for the file server (uid 33) and
# group 500 on the root, and as default for what is created in it; a folder and
# a file of the file server; a folder and a file 1000:1000 mode 0640 of an
# earlier version, readable for group 500 through the ACL. ~/.cache goes, so
# the restart creates it below the default ACL; ~/.config gets the file server
# as owner and mode 0775, so the restart has to give it back to the agent.
# acl.py runs as root, from /root and isolated (python3 -I), so no file another
# user can write is imported
ROOT_ACL="u::rwx,u:33:rwx,g::rwx,g:500:rwx,m::rwx,o::---"
ACL=(python3 -I /root/acl.py)
STATE_PATHS=("${HOME_DIR}" "${HOME_DIR}/from-nextcloud" "${HOME_DIR}/from-nextcloud/photo.txt" "${HOME_DIR}/legacy" "${HOME_DIR}/legacy/old.txt")
if ! SETUP=$(docker cp acl.py "$("${COMPOSE[@]}" ps -q umask-sandbox):/root/acl.py" 2>&1 \
    && "${COMPOSE[@]}" exec -T umask-sandbox "${ACL[@]}" set "${HOME_DIR}" "${ROOT_ACL}" "${ROOT_ACL}" 2>&1 \
    && "${COMPOSE[@]}" "${PEER[@]}" sh -c 'umask 0007 && mkdir "$1/from-nextcloud" && echo photo > "$1/from-nextcloud/photo.txt"' sh "${HOME_DIR}" 2>&1 \
    && "${COMPOSE[@]}" exec -T umask-sandbox sh -c 'mkdir "$1/legacy" && echo old > "$1/legacy/old.txt" && chown 1000:1000 "$1/legacy" "$1/legacy/old.txt" \
        && chmod g-s "$1/legacy" && python3 -I /root/acl.py set "$1/legacy" u::rwx,g::r-x,g:500:rwx,m::r-x,o::--- \
        && python3 -I /root/acl.py set "$1/legacy/old.txt" u::rw-,g::r--,g:500:rw-,m::r--,o::--- && rm -rf "$1/.cache" \
        && chown 33:500 "$1/.config" && chmod 2775 "$1/.config"' sh "${HOME_DIR}" 2>&1); then
    _fail "workspace_with_acl_prepared" "${SETUP}"
fi

# snapshot: mode, owner, path, access ACL and default ACL of STATE_PATHS
snapshot() {
    "${COMPOSE[@]}" exec -T umask-sandbox sh -c 'for p; do echo "$(stat -c "%a %u:%g %n" "$p") $(python3 -I /root/acl.py show "$p")"; done' sh "${STATE_PATHS[@]}" 2>&1
}
BEFORE=$(snapshot)
if ! RESTART=$("${COMPOSE[@]}" restart umask-sandbox 2>&1) || ! RESTART=$(started umask-sandbox 2); then
    _fail "sandbox_restarts" "$(tail -n 15 <<< "${RESTART}")"
fi
AFTER=$(snapshot)
if [[ "$(head -n 1 <<< "${AFTER}")" == "2770 1000:500 ${HOME_DIR} ${ROOT_ACL} ${ROOT_ACL}" ]]; then
    _pass "restart_keeps_mode_group_and_acl_of_the_root"
else
    _fail "restart_keeps_mode_group_and_acl_of_the_root" "found: $(head -n 1 <<< "${AFTER}")"
fi
if [[ "$(tail -n +2 <<< "${AFTER}")" == "$(tail -n +2 <<< "${BEFORE}")" && $(wc -l <<< "${AFTER}") -eq 5 ]]; then
    _pass "restart_keeps_owner_mode_and_acl_of_foreign_files"
else
    _fail "restart_keeps_owner_mode_and_acl_of_foreign_files" "before: ${BEFORE}; after: ${AFTER}"
fi
FOUND=$("${COMPOSE[@]}" "${PEER[@]}" cat "${HOME_DIR}/legacy/old.txt" 2>&1)
if [[ "${FOUND}" == "old" ]]; then
    _pass "file_1000_1000_0640_of_an_earlier_version_stays_readable_for_group_500"
else
    _fail "file_1000_1000_0640_of_an_earlier_version_stays_readable_for_group_500" "found: ${FOUND}"
fi
# .config of the file server with mode 2775, and .cache, which the restart
# created in the setgid root, both end with mode 700 and the agent as owner
FOUND=$("${COMPOSE[@]}" exec -T umask-sandbox stat -c '%a %u:%g %n' "${HOME_DIR}/.config" "${HOME_DIR}/.cache" 2>&1)
if [[ "${FOUND}" == "700 1000:1000 ${HOME_DIR}/.config"$'\n'"700 1000:1000 ${HOME_DIR}/.cache" ]]; then
    _pass "restart_gives_the_state_folders_mode_700_and_the_agent"
else
    _fail "restart_gives_the_state_folders_mode_700_and_the_agent" "found: ${FOUND}"
fi

# the agent keeps a secret in each of its folders, as SSH keys, the credential
# files hermes syncs, the configuration of gh and the sessions of OpenCode lie
# there; group 500 lists none of these folders and reads none of the secrets
"${COMPOSE[@]}" exec -T -u 1000:1000 umask-sandbox sh -c 'h=$1; shift; umask 0007 && for d; do echo secret > "$h/$d/probe-secret" || exit 1; done' sh "${HOME_DIR}" "${PRIVATE_DIRS[@]}" > "${WORK}/secrets.log" 2>&1 \
    || _fail "agent_writes_its_secrets" "$(tail -n 5 "${WORK}/secrets.log")"
LEAKS=$("${COMPOSE[@]}" "${PEER[@]}" sh -c 'h=$1; shift; for d; do ls -A "$h/$d" > /dev/null 2>&1 && echo "lists $d"; cat "$h/$d/probe-secret" > /dev/null 2>&1 && echo "reads $d/probe-secret"; done; cat "$h/.hermes/skills/ssh-sandbox/SKILL.md" > /dev/null 2>&1 && echo "reads .hermes/skills/ssh-sandbox/SKILL.md"; true' sh "${HOME_DIR}" "${PRIVATE_DIRS[@]}" 2>&1)
if [[ -z "${LEAKS}" ]]; then
    _pass "group_500_reads_no_secret_of_the_agent"
else
    _fail "group_500_reads_no_secret_of_the_agent" "${LEAKS//$'\n'/; }"
fi

# the file tools write in the agent's home in the sandbox and nowhere else
# (plugin sandbox-paths). tool_result <prompt> [<compose run options…>]: one
# run of the agent of umask-gateway; prints the first tool result the scripted
# model received in it
tool_result() {
    local before prompt="$1"
    shift
    before=$("${COMPOSE[@]}" logs --no-log-prefix umask-model 2>&1 | grep -c '^RESULT ')
    ask umask-gateway "${prompt}" "$@" > "${WORK}/ask.log"
    "${COMPOSE[@]}" logs --no-log-prefix umask-model 2>&1 | grep '^RESULT ' | tail -n +$((before + 1)) | head -n 1
}
# write_to <path>: the agent writes the line «written by the file tool» to
# <path> with write_file
write_to() {
    tool_result "Use the write_file tool with {\"path\":\"$1\",\"content\":\"written by the file tool\\n\"}, then reply with exactly: written"
}
# holds_the_line <path>: the sandbox prints <path> when it holds that line
holds_the_line() {
    "${COMPOSE[@]}" exec -T umask-sandbox sh -c 'grep -lsxF "written by the file tool" "$1"; true' sh "$1"
}
# a relative path starts at the session's directory, the home
RESULT=$(write_to notes.txt)
FOUND=$("${COMPOSE[@]}" exec -T umask-sandbox cat "${HOME_DIR}/notes.txt" 2>&1)
if [[ "${FOUND}" == "written by the file tool" && "${RESULT}" != *"sandbox-paths:"* ]]; then
    _pass "file_tool_writes_a_relative_path_in_the_home_of_the_sandbox"
else
    _fail "file_tool_writes_a_relative_path_in_the_home_of_the_sandbox" "found: ${FOUND}; result: ${RESULT}; agent: $(tail -n 10 "${WORK}/ask.log")"
fi
# refused_write <name> <path> <target>: the plugin refuses the write to <path>,
# and <target>, the file it names in the sandbox, does not get the line
refused_write() {
    local result
    result=$(write_to "$2")
    if [[ "${result}" == *"sandbox-paths:"* && -z "$(holds_the_line "$3")" ]]; then
        _pass "$1"
    else
        _fail "$1" "result: ${result}; holds the line: $(holds_the_line "$3"); agent: $(tail -n 10 "${WORK}/ask.log")"
    fi
}
refused_write file_tool_refuses_the_key_file_of_the_sandbox "~/.ssh/authorized_keys" "${HOME_DIR}/.ssh/authorized_keys"
refused_write file_tool_refuses_the_rc_file_of_sshd "~/.ssh/rc" "${HOME_DIR}/.ssh/rc"
refused_write file_tool_refuses_the_folder_of_hermes "~/.hermes/planted.txt" "${HOME_DIR}/.hermes/planted.txt"
refused_write file_tool_refuses_a_path_outside_the_home /etc/x /etc/x
refused_write file_tool_refuses_a_path_above_the_home ../outside /home/outside
# patches of a file in a folder of the agent's state, which holds the line «a»,
# so a patch that passed would leave the line of the file tool in it. hermes
# offers the patch tool the V4A body `patch` only when the main model is of the
# OpenAI family (_is_openai_family_main of tools/builtin/files/tool.py): a direct
# OpenAI provider, or a model gpt-*, o1 to o5 or codex behind another
# provider; with every other model the tool takes path, old_string and
# new_string. The scripted model sends only the arguments the schema offers.
# patched <name> <prompt> [<compose run options…>]
PATCHED="${HOME_DIR}/.hermes/patched.txt"
patched() {
    local name="$1" prompt="$2" result
    shift 2
    "${COMPOSE[@]}" exec -T -u somebody umask-sandbox sh -c 'printf "a\n" > "$1"' sh "${PATCHED}"
    result=$(tool_result "${prompt}" "$@")
    if [[ "${result}" == *"sandbox-paths:"* && -z "$(holds_the_line "${PATCHED}")" ]]; then
        _pass "${name}"
    else
        _fail "${name}" "result: ${result}; holds the line: $(holds_the_line "${PATCHED}"); agent: $(tail -n 10 "${WORK}/ask.log")"
    fi
}
patched patch_refuses_a_file_in_a_folder_of_the_state \
    "Use the patch tool with {\"path\":\"~/.hermes/patched.txt\",\"old_string\":\"a\",\"new_string\":\"written by the file tool\"}, then reply with exactly: patched"
# the same run with a main model of the OpenAI family gets the V4A body, whose
# header names the file
patched v4a_patch_refuses_a_file_in_a_folder_of_the_state \
    "Use the patch tool with {\"patch\":\"*** Begin Patch\\n*** Update File: ~/.hermes/patched.txt\\n@@\\n-a\\n+written by the file tool\\n*** End Patch\"}, then reply with exactly: patched" \
    -e LITELLM_DEFAULT_MODEL=gpt-4.1-scripted
# every write of this test ran in umask-gateway, whose folder at the path of
# the home stays empty
FOUND=$(gateway_home)
if [[ -z "${FOUND}" ]]; then
    _pass "gateway_holds_no_file_of_the_agent_in_its_own_home_folder"
else
    _fail "gateway_holds_no_file_of_the_agent_in_its_own_home_folder" "found: ${FOUND}"
fi

# planted <name> <command>: group 500 may put a link or a file in place of a
# folder of the agent's state; <command> does so with .cache in the workspace.
# A sandbox started on that workspace stops before sshd with the message, and
# /etc/passwd, the target of the link, keeps its owner and mode. The stopped
# container is read with docker cp and then removed
PASSWD=$("${COMPOSE[@]}" exec -T umask-sandbox stat -c '%A %u/%g' /etc/passwd 2>&1)
PLANTED="${COMPOSE_PROJECT_NAME}-planted"
planted() {
    local output code target
    if ! output=$("${COMPOSE[@]}" exec -T umask-sandbox sh -c 'rm -rf "$1/.cache" && eval "$2"' sh "${HOME_DIR}" "$2" 2>&1); then
        _fail "$1" "could not plant .cache: ${output}"
        return
    fi
    output=$(timeout 120 "${COMPOSE[@]}" run --no-deps --name "${PLANTED}" umask-sandbox 2>&1)
    code=$?
    target=$(docker cp "${PLANTED}:/etc/passwd" - 2>&1 | tar -tvf - 2>&1 | cut -d ' ' -f 1,2)
    docker rm -f "${PLANTED}" > /dev/null 2>&1
    if [[ ${code} -ne 0 && ${code} -ne 124 ]] && grep -qF "ERROR: ${HOME_DIR}/.cache is no folder" <<< "${output}" \
        && ! grep -qF 'Starting SSH Daemon' <<< "${output}" && [[ "${target}" == "${PASSWD}" ]]; then
        _pass "$1"
    else
        _fail "$1" "ended with code ${code}, /etc/passwd ${target} (before: ${PASSWD}): $(tail -n 10 <<< "${output}")"
    fi
}
planted link_in_place_of_a_state_folder_stops_the_start 'ln -s /etc/passwd "$1/.cache"'
planted file_in_place_of_a_state_folder_stops_the_start 'echo planted > "$1/.cache"'

# the umask of the hermes process of `gateway run`, uid 10000, read from
# /proc as the user hermes, who alone may read its environment (root of the
# container lacks CAP_SYS_PTRACE); with --pid its process id, or with another
# argument the value of that variable in its environment; waits until hermes
# runs, at most 180s
read -r -d '' UMASK_OF_HERMES << 'PY'
import os, sys, time
deadline = time.time() + 180
while time.time() < deadline:
    for pid in filter(str.isdigit, os.listdir("/proc")):
        try:
            argv = open(f"/proc/{pid}/cmdline", "rb").read().split(b"\0")
            status = open(f"/proc/{pid}/status").read().splitlines()
        except OSError:
            continue
        fields = dict(line.split(":", 1) for line in status if ":" in line)
        if fields.get("Uid", "").split()[:1] == ["10000"] and b"gateway" in argv and b"run" in argv:
            if sys.argv[1:] == ["--pid"]:
                print(pid)
            elif len(sys.argv) > 1:
                environ = open(f"/proc/{pid}/environ", "rb").read().split(b"\0")
                prefix = sys.argv[1].encode() + b"="
                print(next((v[len(prefix):].decode() for v in environ if v.startswith(prefix)), "(unset)"))
            else:
                print(fields["Umask"].strip())
            sys.exit(0)
    time.sleep(1)
sys.exit("no process of hermes gateway run as uid 10000 within 180s")
PY
"${COMPOSE[@]}" up -d umask-gateway-run umask-gateway-run-default > "${WORK}/up-run.log" 2>&1 \
    || _fail "gateways_start" "$(tail -n 30 "${WORK}/up-run.log")"
# gateway_umask <name> <service> <umask>
gateway_umask() {
    local found
    found=$("${COMPOSE[@]}" exec -T -u hermes "$2" /opt/hermes/.venv/bin/python3 -I -c "${UMASK_OF_HERMES}" 2>&1)
    if [[ "${found}" == "$3" ]]; then
        _pass "$1"
    else
        _fail "$1" "found: ${found}; gateway: $("${COMPOSE[@]}" logs --tail 30 "$2" 2>&1)"
    fi
}
gateway_umask hermes_runs_with_umask_0007 umask-gateway-run 0007
gateway_umask hermes_runs_with_the_image_default_without_umask umask-gateway-run-default 0022
# the roots of the image, /opt/data, and the agent's home in the sandbox
FOUND=$("${COMPOSE[@]}" exec -T -u hermes umask-gateway-run /opt/hermes/.venv/bin/python3 -I -c "${UMASK_OF_HERMES}" HERMES_WRITE_SAFE_ROOT 2>&1)
if [[ "${FOUND}" == "/opt/data:${HOME_DIR}" ]]; then
    _pass "hermes_runs_with_the_write_roots_of_the_image_and_the_home"
else
    _fail "hermes_runs_with_the_write_roots_of_the_image_and_the_home" "found: ${FOUND}"
fi

# text_to_speech writes on the gateway's own disk. The session of `hermes -z`
# offers no text_to_speech, so a process of its own, as the user hermes in the
# gateway of `gateway run`, registers the plugin of the image with the
# environment of that hermes process and gives it the call of the tool: under
# the path of the agent's home it is refused, elsewhere it passes (null)
read -r -d '' TTS_IN_THE_GATEWAY << 'PY'
import importlib.util, json, os, sys
for pid in filter(str.isdigit, os.listdir("/proc")):
    try:
        argv = open(f"/proc/{pid}/cmdline", "rb").read().split(b"\0")
        status = open(f"/proc/{pid}/status").read().splitlines()
    except OSError:
        continue
    fields = dict(line.split(":", 1) for line in status if ":" in line)
    if fields.get("Uid", "").split()[:1] == ["10000"] and b"gateway" in argv and b"run" in argv:
        environ = open(f"/proc/{pid}/environ", "rb").read().split(b"\0")
        break
else:
    sys.exit("no process of hermes gateway run")
os.environ.clear()
os.environ.update(entry.decode().split("=", 1) for entry in environ if b"=" in entry)
spec = importlib.util.spec_from_file_location("sandbox_paths", "/opt/hermes/plugins/sandbox-paths/__init__.py")
plugin = importlib.util.module_from_spec(spec)
spec.loader.exec_module(plugin)
class Context:
    hooks = []
    def register_hook(self, name, callback):
        self.hooks.append(callback)
context = Context()
plugin.register(context)
for path in sys.argv[1:]:
    print(path, json.dumps(context.hooks[0](tool_name="text_to_speech", args={"text": "hi", "output_path": path}, task_id="t")))
PY
FOUND=$("${COMPOSE[@]}" exec -T -u hermes umask-gateway-run /opt/hermes/.venv/bin/python3 -I -c "${TTS_IN_THE_GATEWAY}" "${HOME_DIR}/speech.mp3" /opt/data/speech.mp3 2>&1)
if grep -qF "${HOME_DIR}/speech.mp3 {\"action\": \"block\", \"message\": \"sandbox-paths: " <<< "${FOUND}" \
    && grep -qxF "/opt/data/speech.mp3 null" <<< "${FOUND}"; then
    _pass "text_to_speech_refuses_the_home_of_the_sandbox_on_the_gateway"
else
    _fail "text_to_speech_refuses_the_home_of_the_sandbox_on_the_gateway" "found: ${FOUND}"
fi

# the plugin sandbox-paths writes /run/sandbox-paths/active when it registers;
# the entrypoint removes the file the check before hermes left, so it names the
# process of `gateway run`. healthcheck [<docker exec options…>]: the
# HEALTHCHECK of the image in umask-gateway-run, its output and exit code
healthcheck() {
    "${COMPOSE[@]}" exec -T "$@" umask-gateway-run /opt/hermes/.venv/bin/python3 /gateway-healthcheck.py 2>&1
    echo "exit $?"
}
MARKER=/run/sandbox-paths/active
HERMES_PID=$("${COMPOSE[@]}" exec -T -u hermes umask-gateway-run /opt/hermes/.venv/bin/python3 -I -c "${UMASK_OF_HERMES}" --pid 2>&1)
for _ in $(seq 1 120); do
    "${COMPOSE[@]}" exec -T umask-gateway-run test -s "${MARKER}" && break
    sleep 1
done
FOUND=$("${COMPOSE[@]}" exec -T umask-gateway-run cat "${MARKER}" 2>&1)
OUTPUT=$(healthcheck)
if [[ "${FOUND}" == "${HERMES_PID}" && "${OUTPUT}" != *"sandbox-paths"* ]]; then
    _pass "plugin_marks_the_hermes_process_of_the_gateway"
else
    _fail "plugin_marks_the_hermes_process_of_the_gateway" "marker: ${FOUND}; hermes: ${HERMES_PID}; healthcheck: ${OUTPUT}"
fi
# `hermes status` loads the plugins as well, and leaves the mark alone
STATUS=$("${COMPOSE[@]}" exec -T -u hermes umask-gateway-run /opt/hermes/.venv/bin/hermes status 2>&1)
FOUND=$("${COMPOSE[@]}" exec -T umask-gateway-run cat "${MARKER}" 2>&1)
OUTPUT=$(healthcheck)
if [[ "${FOUND}" == "${HERMES_PID}" && "${OUTPUT}" != *"sandbox-paths"* ]]; then
    _pass "cli_command_leaves_the_mark_of_the_gateway"
else
    _fail "cli_command_leaves_the_mark_of_the_gateway" "marker: ${FOUND}; hermes: ${HERMES_PID}; healthcheck: ${OUTPUT}; status: $(tail -n 5 <<< "${STATUS}")"
fi
# a mark of another process: the shell writes its own id and becomes the check
OUTPUT=$("${COMPOSE[@]}" exec -T umask-gateway-run sh -c 'echo $$ > "$1" && exec /opt/hermes/.venv/bin/python3 /gateway-healthcheck.py' sh "${MARKER}" 2>&1; echo "exit $?")
if [[ "${OUTPUT}" == *"which is no running \`hermes gateway run\`"* && "${OUTPUT}" == *"exit 1" ]]; then
    _pass "gateway_unhealthy_with_the_mark_of_another_process"
else
    _fail "gateway_unhealthy_with_the_mark_of_another_process" "healthcheck: ${OUTPUT}"
fi
"${COMPOSE[@]}" exec -T umask-gateway-run rm -f "${MARKER}"
OUTPUT=$(healthcheck)
if [[ "${OUTPUT}" == *"the plugin sandbox-paths has not registered in hermes since the start"* && "${OUTPUT}" == *"exit 1" ]]; then
    _pass "gateway_unhealthy_without_the_marker_of_the_plugin"
else
    _fail "gateway_unhealthy_without_the_marker_of_the_plugin" "healthcheck: ${OUTPUT}"
fi
# a config.yaml that no longer enables the plugin, beside the mark of hermes
"${COMPOSE[@]}" exec -T umask-gateway-run sh -c 'echo "$2" > "$1" && mkdir -p /tmp/healthcheck && printf "plugins:\n  enabled:\n    - subscription-login\n" > /tmp/healthcheck/config.yaml' sh "${MARKER}" "${HERMES_PID}"
OUTPUT=$(healthcheck -e HERMES_HOME=/tmp/healthcheck)
if [[ "${OUTPUT}" == *"does not enable the plugin sandbox-paths"* && "${OUTPUT}" == *"exit 1" ]]; then
    _pass "gateway_unhealthy_when_config_drops_the_plugin"
else
    _fail "gateway_unhealthy_when_config_drops_the_plugin" "healthcheck: ${OUTPUT}"
fi

# start <compose run options…>: one start of umask-gateway up to `hermes
# memory status`; its output in OUTPUT, its exit code in CODE
start() {
    OUTPUT=$(timeout 300 "${COMPOSE[@]}" run --rm --no-deps "$@" 2>&1)
    CODE=$?
}
# write_roots <name> <expected> <compose run options…>: the start names the
# write roots <expected> and the plugin active
write_roots() {
    local name="$1" expected="$2"
    shift 2
    start "$@" umask-gateway memory status
    if [[ ${CODE} -eq 0 ]] && grep -qxF "Write roots of the file tools: ${expected}" <<< "${OUTPUT}" \
        && grep -qxF "Plugin sandbox-paths: active" <<< "${OUTPUT}"; then
        _pass "${name}"
    else
        _fail "${name}" "ended with code ${CODE}: $(grep -E '^(Write roots|Plugin|ERROR)' <<< "${OUTPUT}" || tail -n 10 <<< "${OUTPUT}")"
    fi
}
write_roots write_roots_append_the_home_to_the_image_root "/opt/data:${HOME_DIR}"
write_roots write_roots_keep_the_roots_of_the_operator "/opt/data:/srv/shared:${HOME_DIR}" -e HERMES_WRITE_SAFE_ROOT=/opt/data:/srv/shared
write_roots write_roots_keep_a_list_that_names_the_home "${HOME_DIR}:/srv/shared" -e "HERMES_WRITE_SAFE_ROOT=${HOME_DIR}:/srv/shared"
# with a local backend the file tools write on the gateway's disk, so the home
# of the sandbox stays out of the roots
write_roots write_roots_leave_out_the_home_with_a_local_backend "/opt/data" -e 'HERMES_TERMINAL_YAML={"backend":"local"}'
# hermes takes the older env_type where backend is missing, and an empty
# backend, which is present, before it
write_roots write_roots_follow_the_older_env_type "/opt/data:${HOME_DIR}" -e 'HERMES_TERMINAL_YAML={"env_type":"ssh"}'
write_roots write_roots_leave_out_the_home_with_an_empty_backend "/opt/data" -e 'HERMES_TERMINAL_YAML={"backend":"","env_type":"ssh"}'
# start_stops <name> <expected text> <compose run options and command…>: the
# start ends with an error that holds the text, before hermes starts
start_stops() {
    local name="$1" expected="$2"
    shift 2
    start "$@"
    if [[ ${CODE} -ne 0 && ${CODE} -ne 124 ]] && grep -qF "${expected}" <<< "${OUTPUT}" \
        && ! grep -qF "Dropping root privileges" <<< "${OUTPUT}"; then
        _pass "${name}"
    else
        _fail "${name}" "ended with code ${CODE}: $(tail -n 10 <<< "${OUTPUT}")"
    fi
}
start_stops gateway_refuses_the_root_as_home "ERROR: HERMES_SANDBOX_HOME is '/'" -e HERMES_SANDBOX_HOME=/ umask-gateway memory status
start_stops gateway_refuses_a_home_with_dots "ERROR: HERMES_SANDBOX_HOME is '${HOME_DIR}/..'" -e "HERMES_SANDBOX_HOME=${HOME_DIR}/.." umask-gateway memory status
start_stops gateway_refuses_a_home_in_its_data "ERROR: HERMES_SANDBOX_HOME is '/opt/data/home'; it lies in /opt/data or /tmp" -e HERMES_SANDBOX_HOME=/opt/data/home umask-gateway memory status
start_stops gateway_refuses_a_home_in_its_temporary_files "ERROR: HERMES_SANDBOX_HOME is '/tmp'; it lies in /opt/data or /tmp" -e HERMES_SANDBOX_HOME=/tmp umask-gateway memory status
start_stops gateway_refuses_to_start_without_the_plugin "ERROR: the plugin sandbox-paths is not installed" \
    --entrypoint sh umask-gateway -c 'rm -rf /opt/hermes/plugins/sandbox-paths && exec /entrypoint.sh memory status'
start_stops gateway_refuses_to_start_with_the_plugin_not_enabled "ERROR: the plugin sandbox-paths is not enabled" \
    -e 'HERMES_PLUGINS_YAML={"enabled":["subscription-login"]}' umask-gateway memory status
# a hermes update that renames a function the plugin imports makes its import
# fail; the start names that error
start_stops gateway_refuses_to_start_when_the_plugin_does_not_load "ERROR: the plugin sandbox-paths did not load:" \
    --entrypoint sh umask-gateway -c 'echo "raise ImportError(\"renamed by a hermes update\")" >> /opt/hermes/plugins/sandbox-paths/__init__.py && exec /entrypoint.sh memory status'

# refused <name> <service> <value>: the start stops with the message that
# names HERMES_UMASK, before sshd or hermes starts
refused() {
    local output code
    output=$(timeout 120 "${COMPOSE[@]}" run --rm --no-deps -e "HERMES_UMASK=$3" "$2" 2>&1)
    code=$?
    if [[ ${code} -ne 0 && ${code} -ne 124 ]] && grep -qF "ERROR: HERMES_UMASK is '$3'; it must be an octal umask" <<< "${output}" \
        && ! grep -qE 'Starting SSH Daemon|Starting Hermes Gateway' <<< "${output}"; then
        _pass "$1"
    else
        _fail "$1" "ended with code ${code}: $(tail -n 10 <<< "${output}")"
    fi
}
refused sandbox_refuses_an_invalid_umask umask-sandbox-default 0800
refused gateway_refuses_an_invalid_umask umask-gateway-default u=rwx,g=rwx

echo ""
echo "==> The agent's workspace and its group: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed contracts: ${FAILED_NAMES[*]}"
    "${COMPOSE[@]}" logs --tail 30
    exit 1
fi
