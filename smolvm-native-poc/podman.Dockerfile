FROM alpine:latest

RUN apk add --no-cache podman && \
    mkdir -p /var/lib/containers /var/run

# Expose Podman's Docker+Libpod API on /var/run/docker.sock so SmolVM's
# `docker_socket = true` vsock bridge exports it identically to dind.
ENTRYPOINT ["podman", "system", "service", "--time=0", "unix:///var/run/docker.sock"]
