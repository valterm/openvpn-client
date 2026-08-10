#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

# Cleanup openvpn process
cleanup() {
    if [[ -n "${openvpn_pid:-}" ]] && kill -0 "${openvpn_pid}" 2>/dev/null; then
        kill -SIGTERM "${openvpn_pid}" 2>/dev/null || true
        wait "${openvpn_pid}" 2>/dev/null || true
    fi

    if [[ -n "${auth_file:-}" && -f "${auth_file}" ]]; then
        rm -f "${auth_file}"
    fi

    if [[ -n "${runtime_config_file:-}" && -f "${runtime_config_file}" && "${runtime_config_file}" != "${config_file:-}" ]]; then
        rm -f "${runtime_config_file}"
    fi
}

# If the $CONFIG_FILE variable is set, set config_file to that value, else get a random *.ovpn from the /config directory
if [[ -n "${CONFIG_FILE:-}" ]]; then
    config_file="/config/${CONFIG_FILE}"
else
    config_file="$(find /config -type f -name '*.ovpn' | sort | shuf -n1)"
fi


# If no config files are present, print an error and exit
if [[ ! -f "${config_file}" ]]; then
    echo "No config file found. Please mount a config file to /config."
    exit 1
fi

# Print the config file name as info
echo "Using config file: ${config_file}"

runtime_config_file="${config_file}"

# OpenVPN rejects explicit-exit-notify with TCP in newer versions.
if grep -Eq '^[[:space:]]*proto[[:space:]]+tcp' "${config_file}"; then
    runtime_config_file="$(mktemp)"
    awk '!/^[[:space:]]*explicit-exit-notify([[:space:]]+.*)?$/' "${config_file}" > "${runtime_config_file}"
    echo "Detected TCP profile; removed explicit-exit-notify for compatibility."
fi

# If $PASSWORD and $USERNAME are set, set auth_file to a temporary file containing the username and password
if [[ -n "${PASSWORD:-}" && -n "${USERNAME:-}" ]]; then
    auth_file="$(mktemp)"
    echo "${USERNAME}" > "${auth_file}"
    echo "${PASSWORD}" >> "${auth_file}"
fi

# Initialize openvpn_args with required arguments
openvpn_args=(
    "--config" "${runtime_config_file}"
    "--cd" "/config"
    "--data-ciphers-fallback" "${DATA_CIPHERS_FALLBACK:-BF-CBC}"
)

# If ADAPTER is set, add the --dev option
if [[ -n "${ADAPTER:-}" ]]; then
    openvpn_args+=( "--dev" "${ADAPTER}" )
    echo "Using network adapter: ${ADAPTER}"
fi

# If auth_file is set, add the --auth-user-pass option
if [[ -n "${auth_file:-}" ]]; then
    openvpn_args+=( "--auth-user-pass" "${auth_file}" )
fi

# Set up IP routing to the specified LOCAL_NETWORK
if [[ -n "${LOCAL_NETWORK:-}" ]]; then
    # Get the default gateway in the container
    default_gateway=$(ip route | awk '/default/ {print $3}')
    # Add a route to the specified LOCAL_NETWORK via the default gateway
    ip route add "${LOCAL_NETWORK}" via "${default_gateway}"
fi


# Start openvpn with the given arguments
openvpn "${openvpn_args[@]}" &

# Set the openvpn_pid variable to the pid of the openvpn process
openvpn_pid=$!

# Set up a trap to cleanup the openvpn process on exit
trap cleanup EXIT

# Wait for the openvpn process to exit
wait "${openvpn_pid}"