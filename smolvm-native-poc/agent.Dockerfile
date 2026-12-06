ARG PI_AGENT_VERSION=1.7.0
FROM docker:cli AS docker-cli
FROM local/pi-agent:${PI_AGENT_VERSION}

USER root
COPY --from=docker-cli /usr/local/bin/docker /usr/local/bin/docker
RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends podman && \
    rm -rf /var/lib/apt/lists/* && \
    mkdir -p /opt/pi-defaults && \
    cp -a /home/user/.pi /opt/pi-defaults/pi && \
    printf '#!/bin/sh\nset -e\nmkdir -p /home/user/.pi/agent\ncp -rn /opt/pi-defaults/pi/. /home/user/.pi/\nexec /usr/bin/pi "$@"\n' > /usr/local/bin/pi-entrypoint.sh && \
    chmod +x /usr/local/bin/pi-entrypoint.sh

USER user:user
WORKDIR /workspace

ENTRYPOINT ["/usr/local/bin/pi-entrypoint.sh"]
