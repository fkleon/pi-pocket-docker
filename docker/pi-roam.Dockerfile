# Pi Roam server image
#
# Pi Roam is installed from npm, pinned by PI_ROAM_VERSION in .env. The npm
# package includes the pi-env daemon binaries for Linux x64/arm64, so no
# separate installer download is needed at runtime.
ARG NODE_VERSION=26
FROM node:${NODE_VERSION}-trixie-slim

ARG APP_UID=10001
ARG APP_GID=10001
ARG PI_ROAM_VERSION=1.12.0

# Pi Roam requires Node 26.15.1 or newer (package.json engines).
RUN node -e 'const [a,b,c]=process.versions.node.split(".").map(Number); if (a<26 || (a===26 && (b<15 || (b===15 && c<1)))) { console.error("Node 26.15.1 or newer is required, found " + process.versions.node); process.exit(1); }'

RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        ca-certificates curl dnsutils fd-find git gzip jq libatomic1 procps ripgrep tar \
        podman-remote \
    && ln -s /bin/fdfind /bin/fd \
    && ln -s /usr/bin/podman-remote /usr/local/bin/podman \
    && ln -s /usr/bin/podman-remote /usr/local/bin/docker \
    && mkdir -p /run/podman \
    && ln -s /run/podman/podman.sock /run/docker.sock \
    && rm -rf /var/lib/apt/lists/*

RUN npm install -g --ignore-scripts "@earendil-works/pi-roam@${PI_ROAM_VERSION}" && \
    npm cache clean --force

RUN test "$APP_UID" -gt 0 && test "$APP_GID" -gt 0 && \
    groupadd --gid "$APP_GID" user && \
    useradd --uid "$APP_UID" --gid user --home-dir /home/user --no-create-home --shell /bin/bash user && \
    mkdir -p /home/user/.config/pi/server/default \
             /home/user/.local/share/pi \
             /home/user/.local/state/pi \
             /home/user/.cache/pi \
             /workspace && \
    chown -R user:user /home/user /workspace && \
    chmod 700 /home/user && chmod 755 /workspace

COPY ./pi-roam/entrypoint.sh /usr/local/bin/pi-roam-entrypoint
RUN chmod 755 /usr/local/bin/pi-roam-entrypoint

USER user:user

ENV HOME=/home/user \
    NPM_CONFIG_UPDATE_NOTIFIER=false \
    NODE_ENV=production \
    PI_TELEMETRY=0 \
    TMPDIR=/tmp

EXPOSE 8799

WORKDIR /workspace
ENTRYPOINT ["/usr/local/bin/pi-roam-entrypoint"]
