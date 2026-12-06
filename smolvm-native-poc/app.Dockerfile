ARG PI_POCKET_VERSION=0.31.2
FROM local/pi-pocket:${PI_POCKET_VERSION}

USER root
RUN apt-get update && \
    DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends chromium && \
    rm -rf /var/lib/apt/lists/* && \
    mkdir -p /opt/pi-defaults && \
    cp -a /home/user/.pi /opt/pi-defaults/pi && \
    cp -a /home/user/.pi-pocket /opt/pi-defaults/pi-pocket

USER user:user
WORKDIR /workspace

ENTRYPOINT ["node", "/app/bin/pi-pocket.js"]
CMD ["--access", "lan", "--cwd", "/workspace"]
