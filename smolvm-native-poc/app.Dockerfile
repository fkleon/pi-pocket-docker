ARG PI_POCKET_VERSION=0.31.2
FROM local/pi-pocket:${PI_POCKET_VERSION}

USER root
RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends chromium && \
    rm -rf /var/lib/apt/lists/* && \
    mkdir -p /opt/pi-defaults && \
    cp -a /home/user/.pi /opt/pi-defaults/pi && \
    cp -a /home/user/.pi-pocket /opt/pi-defaults/pi-pocket && \
    printf '#!/bin/sh\nset -e\nmkdir -p /home/user/.pi/agent /home/user/.pi-pocket\ncp -rn /opt/pi-defaults/pi/. /home/user/.pi/\ncp -rn /opt/pi-defaults/pi-pocket/. /home/user/.pi-pocket/\nexec node /app/bin/pi-pocket.js "$@"\n' > /usr/local/bin/pi-entrypoint.sh && \
    chmod +x /usr/local/bin/pi-entrypoint.sh

USER user:user
WORKDIR /workspace

ENTRYPOINT ["/usr/local/bin/pi-entrypoint.sh"]
CMD ["--access", "lan", "--cwd", "/workspace"]
