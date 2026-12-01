FROM alpine:3.24

# Install openvpn and dependencies
RUN apk add --no-cache openvpn bash iptables curl python3

# Copy scripts to working directory
COPY . /usr/local/bin

HEALTHCHECK --interval=5s --timeout=2s --start-period=60s --retries=3 \
    CMD curl --noproxy '*' --fail --silent --max-time 1 http://127.0.0.1:18765/health || exit 1

# Set entrypoint.sh as the entrypoint
ENTRYPOINT ["entrypoint.sh"]
