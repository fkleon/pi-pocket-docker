FROM quay.io/podman/stable:latest

ARG APP_UID=10001
ARG APP_GID=10001

USER root
RUN test "$APP_UID" -gt 0 && test "$APP_GID" -gt 0 \
    && (groupmod -g "$APP_GID" podman 2>/dev/null || groupadd --gid "$APP_GID" podman) \
    && (usermod -u "$APP_UID" -g "$APP_GID" -d /tmp -s /bin/sh podman 2>/dev/null || useradd --uid "$APP_UID" --gid "$APP_GID" --home-dir /tmp --no-create-home --shell /bin/sh podman) \
    && printf 'podman:100000:65536\n' > /etc/subuid \
    && printf 'podman:100000:65536\n' > /etc/subgid \
    && mkdir -p /storage/tmp /storage/graph /run/podman \
    && chown -R "$APP_UID:$APP_GID" /storage /run/podman

USER podman
