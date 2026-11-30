# Pi Pocket Docker

Docker Compose deployment for Pi Pocket. The application source and MCP extension are pinned as Git submodules at
`src/pi-pocket/` and `src/pocket-mcp/`.

Clone with the submodules, create `proxy-secrets.json` from `proxy-secrets.example.json`, then start the stack.
The egress-proxy CA is generated automatically on first startup:

```bash
git clone --recurse-submodules <repository-url>
cd pi-pocket-docker
cp proxy-secrets.example.json proxy-secrets.json
docker compose up --build          # Docker (transparent DNS interception)
# or for Podman (explicit HTTP proxy :8888, since aardvark-dns blocks forwarding on internal networks):
docker compose -f docker-compose.podman.yml up --build
```

If you already cloned without submodules, initialize it before building:

```bash
git submodule update --init --recursive
docker compose up --build
```

Open <http://localhost:8787> on the Docker host. To run the optional Pi CLI container with the same sign-ins and
workspace, use `docker compose --profile agent run --build --rm agent`. See [docker/README.md](docker/README.md)
for requirements, network layout, allowlist configuration, persistent volumes, and operations.

The app image copies Pi Pocket from `src/pi-pocket/` and the MCP extension from `src/pocket-mcp/`. To update either revision, update that submodule and commit its new pointer.
