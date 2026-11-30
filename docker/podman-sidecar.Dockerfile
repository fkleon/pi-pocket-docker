FROM quay.io/podman/stable:latest

# The sidecar runs as its own uid, not the app's uid. APP_GID stays a
# supplementary group so the sidecar can still read the shared workspace, and
# the socket directory is setgid so app/agent can connect through that group
# without owning anything the sidecar writes.
ARG PODMAN_UID=10002
ARG PODMAN_GID=10002
ARG APP_GID=10001

USER root
RUN set -eu; \
    test "$PODMAN_UID" -gt 0; \
    test "$PODMAN_GID" -gt 0; \
    (groupmod -g "$PODMAN_GID" podman 2>/dev/null || groupadd --gid "$PODMAN_GID" podman); \
    (usermod -u "$PODMAN_UID" -g "$PODMAN_GID" -d /tmp -s /bin/sh podman 2>/dev/null || useradd --uid "$PODMAN_UID" --gid "$PODMAN_GID" --home-dir /tmp --no-create-home --shell /bin/sh podman); \
    (getent group "$APP_GID" >/dev/null || groupadd --gid "$APP_GID" pi-app); \
    usermod -aG "$(getent group "$APP_GID" | cut -d: -f1)" podman; \
    printf 'podman:100000:65536\n' > /etc/subuid; \
    printf 'podman:100000:65536\n' > /etc/subgid; \
    mkdir -p /storage/tmp /storage/graph /run/podman; \
    chown -R "$PODMAN_UID:$PODMAN_GID" /storage; \
    chmod 0700 /storage /storage/graph; \
    chown "$PODMAN_UID:$APP_GID" /run/podman; \
    chmod 2770 /run/podman

USER podman

COPY podman/entrypoint.sh /usr/local/bin/podman-entrypoint
ENTRYPOINT ["/bin/sh", "/usr/local/bin/podman-entrypoint"]
