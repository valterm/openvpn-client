#!/usr/bin/env bash

set -o errexit
set -o nounset
set -o pipefail

stop_openvpn() {
    if [[ -n "${openvpn_pid:-}" ]]; then
        kill -TERM "${openvpn_pid}" 2>/dev/null || true
        for ((check = 0; check < 10; check++)); do
            kill -0 "${openvpn_pid}" 2>/dev/null || break
            sleep 0.1
        done
        kill -KILL "${openvpn_pid}" 2>/dev/null || true
        wait "${openvpn_pid}" 2>/dev/null || true
        openvpn_pid=""
    fi

    if [[ -n "${temporary_config:-}" ]]; then
        rm -f "${temporary_config}"
        temporary_config=""
    fi
    if [[ -n "${management_socket:-}" ]]; then
        rm -f "${management_socket}"
    fi
}

cleanup() {
    if [[ -n "${health_pid:-}" ]]; then
        kill -TERM "${health_pid}" 2>/dev/null || true
        wait "${health_pid}" 2>/dev/null || true
    fi
    stop_openvpn
    if [[ -n "${auth_file:-}" ]]; then
        rm -f "${auth_file}"
    fi
    if [[ -n "${management_dir:-}" ]]; then
        rmdir "${management_dir}"
    fi
}

trap cleanup EXIT
trap 'exit 143' TERM
trap 'exit 130' INT

config_dir="${CONFIG_DIR:-/config}"
preferred_config=""
config_candidates=()

if [[ -n "${CONFIG_FILE:-}" ]]; then
    if [[ "${CONFIG_FILE}" = /* ]]; then
        preferred_config="${CONFIG_FILE}"
    else
        preferred_config="${config_dir}/${CONFIG_FILE}"
    fi
    if [[ ! -f "${preferred_config}" ]]; then
        echo "Config file not found: ${preferred_config}" >&2
        preferred_config=""
    fi
fi

if [[ -d "${config_dir}" ]]; then
    while IFS= read -r -d '' candidate; do
        if [[ -z "${preferred_config}" || ! "${candidate}" -ef "${preferred_config}" ]]; then
            config_candidates+=("${candidate}")
        fi
    done < <(find -L "${config_dir}" -type f -iname '*.ovpn' -print0)
fi

if [[ -z "${preferred_config}" ]] && (( ${#config_candidates[@]} == 0 )); then
    echo "No config file found. Mount an .ovpn file to ${config_dir} or set CONFIG_FILE." >&2
    exit 1
fi

# If $PASSWORD and $USERNAME are set, set auth_file to a temporary file containing the username and password
if [[ -n "${PASSWORD:-}" && -n "${USERNAME:-}" ]]; then
    auth_file="$(mktemp)"
    echo "${USERNAME}" > "${auth_file}"
    echo "${PASSWORD}" >> "${auth_file}"
fi

openvpn_args=( "--cd" "${config_dir}" )

# Optional OpenVPN 2.6+ cipher overrides.
# Use a modern, supported fallback by default so older server profiles still work.
if [[ -n "${DATA_CIPHERS:-}" ]]; then
    openvpn_args+=( "--data-ciphers" "${DATA_CIPHERS}" )
fi

if [[ -n "${DATA_CIPHERS_FALLBACK:-}" ]]; then
    openvpn_args+=( "--data-ciphers-fallback" "${DATA_CIPHERS_FALLBACK}" )
else
    openvpn_args+=( "--data-ciphers-fallback" "AES-256-CBC" )
fi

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


management_dir="$(mktemp -d)"
management_socket="${management_dir}/management.sock"
python3 "$(dirname "${BASH_SOURCE[0]}")/healthcheck.py" "${management_socket}" &
health_pid=$!

remaining=${#config_candidates[@]}
while [[ -n "${preferred_config}" ]] || (( remaining > 0 )); do
    if [[ -n "${preferred_config}" ]]; then
        config_file="${preferred_config}"
        preferred_config=""
    else
        random_index=$((RANDOM % remaining))
        config_file="${config_candidates[random_index]}"
        remaining=$((remaining - 1))
        config_candidates[random_index]="${config_candidates[remaining]}"
    fi

    echo "Using config file: ${config_file}"
    runtime_config_file="${config_file}"
    # OpenVPN rejects explicit-exit-notify with TCP in newer versions.
    if grep -Eq '^[[:space:]]*proto[[:space:]]+tcp' "${config_file}"; then
        temporary_config="$(mktemp)"
        awk '!/^[[:space:]]*explicit-exit-notify([[:space:]]+.*)?$/' "${config_file}" > "${temporary_config}"
        runtime_config_file="${temporary_config}"
        echo "Detected TCP profile; removed explicit-exit-notify for compatibility."
    fi

    SECONDS=0
    openvpn --config "${runtime_config_file}" "${openvpn_args[@]}" \
        --management "${management_socket}" unix &
    openvpn_pid=$!

    while (( SECONDS < 15 )) && kill -0 "${openvpn_pid}" 2>/dev/null; do
        if ! kill -0 "${health_pid}" 2>/dev/null; then
            echo "Health endpoint stopped unexpectedly." >&2
            exit 1
        fi
        if curl --noproxy '*' --fail --silent --max-time 0.3 http://127.0.0.1:18765/health >/dev/null; then
            wait "${openvpn_pid}"
            exit
        fi
        sleep 0.2
    done

    if (( SECONDS >= 15 )); then
        echo "VPN connection timed out after 15 seconds: ${config_file}" >&2
    else
        echo "OpenVPN exited before connecting: ${config_file}" >&2
    fi
    stop_openvpn
done

echo "Could not connect using any available OpenVPN config." >&2
exit 1
