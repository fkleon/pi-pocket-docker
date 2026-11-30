# Pi Pocket Docker

Docker/Podman Compose deployment for Pi Pocket and Pi Agent.

Clone with the submodules, create `proxy-secrets.json` from `proxy-secrets.example.json`, then start the stack.
The egress-proxy CA is generated automatically on first startup:

```sh
git clone --recurse-submodules <repository-url>
cd pi-pocket-docker
cp proxy-secrets.example.json proxy-secrets.json
```

1. **Docker deployment** (using transparent DNS interception):

   ```sh
   docker compose up --build
   ```

2. **Podman deployment** (using explicit HTTP proxy):

   ```sh
   docker compose -f docker-compose.podman.yml up --build
   ```

   Podman deployments must use the HTTP-proxy based egress setup, since aardvark-dns blocks forwarding on internal networks.

Open <http://localhost:8787> on the Docker host.

To run the optional Pi CLI container with the same sign-ins and workspace, use
`docker compose --profile agent run --build --rm agent` (or add `-f docker-compose.podman.yml` for Podman).
To allow `app` and `agent` to run nested containers on **rootful Docker** via an unprivileged Podman sidecar,
overlay `docker-compose.yml` with `-f docker-compose.podman-sidecar.yml` (do not combine it with
`docker-compose.podman.yml`; see [docker/README.md](docker/README.md)).

See [docker/README.md](docker/README.md)
for requirements, network layout, allowlist configuration, persistent volumes, and operations.

The application source and MCP extension are pinned as Git submodules at `src/pi-pocket/` and `src/pocket-mcp/`.