ARG PI_AGENT_VERSION=1.7.0
FROM docker:cli AS docker-cli
FROM local/pi-agent:${PI_AGENT_VERSION}

USER root
COPY --from=docker-cli /usr/local/bin/docker /usr/local/bin/docker

USER user:user
WORKDIR /workspace

ENTRYPOINT ["/usr/bin/pi"]
