#!/bin/bash -e
# pam_umask sets the umask of every SSH session of the agent, so HERMES_UMASK
# goes there; empty: the line of the image again, also after a restart that had
# the setting
PAM_SESSIONS=(/etc/pam.d/common-session /etc/pam.d/common-session-noninteractive)
pam_umask_options=""
if [ -n "${HERMES_UMASK:-}" ]; then
  echo "==== Setting Umask ${HERMES_UMASK} ===="
  if [[ ! "${HERMES_UMASK}" =~ ^0?[0-7]{1,3}$ ]]; then
    echo "ERROR: HERMES_UMASK is '${HERMES_UMASK}'; it must be an octal umask from 0 to 0777, such as 0007, or empty for the default of the image" >&2
    exit 1
  fi
  pam_umask_options=" umask=${HERMES_UMASK} nousergroups"
fi
sed -i -E "s/^(session[[:space:]]+optional[[:space:]]+pam_umask\.so).*/\1${pam_umask_options}/" "${PAM_SESSIONS[@]}"
if [ -n "${HERMES_UMASK:-}" ]; then
  for pam_session in "${PAM_SESSIONS[@]}"; do
    if ! grep -Eq "^session[[:space:]]+optional[[:space:]]+pam_umask\.so umask=${HERMES_UMASK} nousergroups$" "${pam_session}"; then
      echo "ERROR: HERMES_UMASK is set, but ${pam_session} of the image has no line «session optional pam_umask.so», so the SSH sessions of the agent would not get it" >&2
      exit 1
    fi
  done
  umask "${HERMES_UMASK}"
fi
echo "==== Setting SSH Authorized Key ===="
if [ -n "${HERMES_SANDBOX_SSH_PUBLIC_KEY:-}" ]; then
  key="${HERMES_SANDBOX_SSH_PUBLIC_KEY}"
elif [ -r /run/secrets/hermes_sandbox_ssh_public_key ]; then
  key="$(cat /run/secrets/hermes_sandbox_ssh_public_key)"
else
  key=""
fi
if [ -z "$key" ]; then
  echo "ERROR: No SSH public key provided for sandbox. Please set HERMES_SANDBOX_SSH_PUBLIC_KEY variable or provide a secret named hermes_sandbox_ssh_public_key." >&2
  exit 1
fi
# sshd reads it from /etc/ssh/authorized_keys/<user>
# (files/sshd-authorized-keys.conf), outside the workspace
install -d -m 0755 -o root -g root /etc/ssh/authorized_keys
echo "$key" > "/etc/ssh/authorized_keys/${RUN_USER}"
chown root:root "/etc/ssh/authorized_keys/${RUN_USER}"
chmod 0644 "/etc/ssh/authorized_keys/${RUN_USER}"
echo "==== Setting Workspace ${RUN_HOME} ===="
# group 500 reads and writes the root of the workspace, and its setgid bit gives
# every new entry that group; on a directory with an ACL the group bits are the
# ACL mask, so rwx keeps the ACL in force. Nothing below the root changes: the
# files of other writers keep their owner, group and mode
chgrp 500 "${RUN_HOME}"
chmod 2770 "${RUN_HOME}"
as_agent() {
  setpriv --reuid="${RUN_USER}" --regid="${RUN_GROUP}" --init-groups -- "$@"
}
# the state of the agent, such as keys, configuration, tokens and sessions,
# lies in the folders of agent-state-folders, the list the file tools of the
# gateway keep out of; mode 0700 closes them to group 500. Group 500 may
# swap an entry of the root for a link at any time, so root changes only the
# entry itself (chown -h) and the agent's user does the rest, with no more
# rights than the agent
mapfile -t STATE_FOLDERS < <(grep -v -e '^#' -e '^$' /usr/local/share/hermes/agent-state-folders)
if [ ${#STATE_FOLDERS[@]} -eq 0 ]; then
  echo "ERROR: /usr/local/share/hermes/agent-state-folders names no folder of the agent's state" >&2
  exit 1
fi
for dir in "${STATE_FOLDERS[@]}"; do
  if [ -L "${RUN_HOME}/${dir}" ] || { [ -e "${RUN_HOME}/${dir}" ] && [ ! -d "${RUN_HOME}/${dir}" ]; }; then
    echo "ERROR: ${RUN_HOME}/${dir} is no folder; the sandbox keeps the state of the agent there, so remove or rename it" >&2
    exit 1
  fi
  as_agent mkdir -p "${RUN_HOME}/${dir}"
  if [ "$(stat -c '%U:%G' "${RUN_HOME}/${dir}")" != "${RUN_USER}:${RUN_GROUP}" ]; then
    chown -h "${RUN_USER}:${RUN_GROUP}" "${RUN_HOME}/${dir}"
  fi
  # 00700 clears the setgid bit a new folder takes from the root; GNU chmod
  # keeps it on a folder with 0700
  as_agent chmod 00700 "${RUN_HOME}/${dir}"
done
echo "==== Installing Skills ===="
# Pre-populate ~/.hermes/skills/ so the Hermes SSH backend finds them on first connect.
# Hermes also syncs skills from the gateway to this directory automatically.
# The agent's user copies them, so they are his without a chown
as_agent mkdir -p "${RUN_HOME}/.hermes/skills"
for source_dir in /opt/hermes/skills/*; do
  [ -d "$source_dir" ] || continue
  skill_name="$(basename "$source_dir")"
  target_dir="${RUN_HOME}/.hermes/skills/${skill_name}"
  as_agent rm -rf "$target_dir"
  as_agent cp -r --preserve=mode,timestamps "$source_dir" "${RUN_HOME}/.hermes/skills/"
done
if [ -n "${DOCKER_HOST:-}" ]; then
  echo "==== Enabling Docker Host ===="
  echo "DOCKER_HOST=${DOCKER_HOST}" >> /etc/environment
fi
# the address of an MCP server reaches every shell of the agent, so it holds
# no credential: the server holds the token
for name in MCP_GITHUB_URL MCP_GITEA_URL MCP_GITLAB_URL; do
  case "${!name:-}" in
    ""|http://[!@/]*|https://[!@/]*)
      case "${!name:-}" in
        *://*@*) ;;
        *) continue ;;
      esac ;;
  esac
  echo "ERROR: ${name} must be an http:// or https:// address without a user or a password, such as http://mcp-gitea:4000; the MCP server holds the token, the sandbox none" >&2
  exit 1
done
if [ -n "${MCP_GITHUB_URL:-}" ]; then
  echo "==== Setting MCP GitHub URL ===="
  echo "MCP_GITHUB_URL=${MCP_GITHUB_URL}" >> /etc/environment
fi
if [ -n "${MCP_GITEA_URL:-}" ]; then
  echo "==== Setting MCP Gitea URL ===="
  echo "MCP_GITEA_URL=${MCP_GITEA_URL}" >> /etc/environment
fi
if [ -n "${MCP_GITLAB_URL:-}" ]; then
  echo "==== Setting MCP GitLab URL ===="
  echo "MCP_GITLAB_URL=${MCP_GITLAB_URL}" >> /etc/environment
fi
if [ -n "${HERMES_OPENCODE_URL:-}" ]; then
  echo "==== Setting OpenCode URL ===="
  echo "HERMES_OPENCODE_URL=${HERMES_OPENCODE_URL}" >> /etc/environment
fi
if [ -n "${HERMES_OPENCODE_TIMEOUT:-}" ]; then
  echo "HERMES_OPENCODE_TIMEOUT=${HERMES_OPENCODE_TIMEOUT}" >> /etc/environment
fi
# OpenCode in the sandbox reaches the model and the memory through its gateway,
# which adds the keys; the sandbox gets the address and the names, never a key
for name in OPENCODE_GATEWAY_URL OPENCODE_MODELS OPENCODE_SMALL_MODEL HINDSIGHT_SHARED_BANK HINDSIGHT_OWN_BANK; do
  if [ -n "${!name:-}" ]; then
    echo "${name}=${!name}" >> /etc/environment
  fi
done
echo "==== Starting SSH Daemon ===="
exec /usr/sbin/sshd -D -e
