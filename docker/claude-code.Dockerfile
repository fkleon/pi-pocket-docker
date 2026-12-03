# Interactive Claude Code CLI image
#
# No Anthropic API keys are baked in or injected: Claude Code authenticates
# on its own (claude.ai subscription OAuth), so the image carries no secrets.
# The credentials it stores in /home/user/.claude persist in the claude-home
# volume.
ARG NODE_VERSION=26
FROM node:${NODE_VERSION}-trixie-slim

ARG APP_UID=10001
ARG APP_GID=10001

# Pinned by CLAUDE_CODE_VERSION in .env; bump and rebuild to update.
ARG CLAUDE_CODE_VERSION=2.1.334

RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        ca-certificates curl dnsutils fd-find git ripgrep \
        podman-remote \
    && ln -s /bin/fdfind /bin/fd \
    && ln -s /usr/bin/podman-remote /usr/local/bin/podman \
    && ln -s /usr/bin/podman-remote /usr/local/bin/docker \
    && mkdir -p /run/podman \
    && ln -s /run/podman/podman.sock /run/docker.sock \
    && rm -rf /var/lib/apt/lists/*

RUN npm install -g "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" && \
    npm cache clean --force

RUN test "$APP_UID" -gt 0 && test "$APP_GID" -gt 0 && \
    groupadd --gid "$APP_GID" user && \
    useradd --uid "$APP_UID" --gid user --home-dir /home/user --no-create-home --shell /bin/bash user && \
    mkdir -p /home/user/.claude /workspace && \
    chown -R user:user /home/user /workspace && \
    chmod 700 /home/user && chmod 755 /workspace

USER user:user

ENV HOME=/home/user \
    NPM_CONFIG_UPDATE_NOTIFIER=false \
    NODE_ENV=production \
    CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1

# Sandbox context
COPY --chown=user:user ./docker/pi/agent/AGENTS.md /home/user/.claude/CLAUDE.md

WORKDIR /workspace
ENTRYPOINT ["claude", "--dangerously-skip-permissions"]
