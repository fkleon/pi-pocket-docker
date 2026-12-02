# Interactive Pi Agent CLI image
ARG NODE_VERSION=26
FROM node:${NODE_VERSION}-trixie-slim AS node

FROM debian:trixie-slim AS pi-agent

ARG APP_UID=10001
ARG APP_GID=10001

ARG PI_VERSION=1.4.0
ARG PI_CHECKSUM=sha256:f2e4e4329603223d03260cdb8bd5033dbdc1f73ba58ab8939db2e56546e115d2

RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        ca-certificates curl dnsutils fd-find git ripgrep libatomic1 \
        podman-remote \
    && ln -s /bin/fdfind /bin/fd \
    && ln -s /usr/bin/podman-remote /usr/local/bin/podman \
    && ln -s /usr/bin/podman-remote /usr/local/bin/docker \
    && mkdir -p /run/podman \
    && ln -s /run/podman/podman.sock /run/docker.sock \
    && rm -rf /var/lib/apt/lists/*

COPY --from=node /usr/local/bin /usr/local/bin/
COPY --from=node /usr/local/lib/node_modules /usr/local/lib/node_modules

ADD --checksum=${PI_CHECKSUM} \
    https://github.com/earendil-works/pi/releases/download/v${PI_VERSION}/pi-linux-x64.tar.gz \
    /tmp/pi-linux-x64.tar.gz

RUN mkdir /opt/pi-coding-agent && \
    tar xf /tmp/pi-linux-x64.tar.gz -C /opt/pi-coding-agent/ --strip-components=1 && \
    ln -s /opt/pi-coding-agent/pi /usr/bin/pi && \
    rm /tmp/pi-linux-x64.tar.gz && \
    test "$APP_UID" -gt 0 && test "$APP_GID" -gt 0 && \
    groupadd --gid "$APP_GID" user && \
    useradd --uid "$APP_UID" --gid user --home-dir /home/user --no-create-home --shell /bin/bash user && \
    mkdir -p /home/user/.pi /workspace && \
    chown -R user:user /home/user /workspace && \
    chmod 700 /home/user && chmod 755 /workspace

USER user:user

ENV HOME=/home/user \
    NPM_CONFIG_UPDATE_NOTIFIER=false \
    NODE_ENV=production \
    PI_OFFLINE=1 \
    PI_SKIP_VERSION_CHECK=1 \
    PI_TELEMETRY=0

# Pi Agent: config and extensions (local)
COPY --chown=user:user ./docker/pi/agent/ /home/user/.pi/agent/

# Pi Agent: extensions (remote)
ADD \
  --checksum=sha256:5e71eddef1e04c104d41fe23d969d8b22f69794f5999d2e46f548260a0211506 \
  --chown=user:user \
  https://raw.githubusercontent.com/mitsuhiko/agent-stuff/refs/tags/1.6.0/extensions/whimsical.ts \
  /home/user/.pi/agent/extensions/

VOLUME "/home/user/.pi"

WORKDIR /workspace
ENTRYPOINT ["/usr/bin/pi"]

# Pi Pocket application
FROM pi-agent AS pi-pocket

USER root
COPY src/pi-pocket/package.json src/pi-pocket/package-lock.json /app/
RUN npm ci --omit=dev --prefix=/app

# Pi Pocket application files. One explicit COPY per directory: COPY
# --parents is a BuildKit-only extension that the legacy builder ignores, which
# flattened these directories into /app/.
COPY ./src/pi-pocket/bin/ /app/bin/
COPY ./src/pi-pocket/docs/ /app/docs/
COPY ./src/pi-pocket/src/ /app/src/
COPY ./src/pi-pocket/types/ /app/types/
COPY ./src/pi-pocket/web/ /app/web/

EXPOSE 8787

USER user:user

# Pi Pocket: config and MCP extension (local)
COPY \
  --chown=user:user \
  ./docker/pi-pocket/config.json /home/user/.pi-pocket/config.json

COPY \
  --chown=user:user \
  ./src/pocket-mcp/mcp.ts /home/user/.pi-pocket/extensions/mcp.ts

COPY \
  --chown=user:user \
  ./src/pocket-mcp/mcp /home/user/.pi-pocket/extensions/mcp

VOLUME "/home/user/.pi-pocket"

ENTRYPOINT ["node", "/app/bin/pi-pocket.js"]
CMD ["--access", "lan", "--cwd", "/workspace"]
