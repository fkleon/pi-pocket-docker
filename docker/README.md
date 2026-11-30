# Running Pi Pocket with Docker Compose

`docker-compose.yml` (for Docker, using transparent DNS interception) and `docker-compose.podman.yml` (for Podman,
using an explicit HTTP/HTTPS proxy on `:8888`) extend `docker-compose.base.yml` at the repository root to run Pi
Pocket with a browser of its own and gate every outbound request through an allowlist. The app runs unprivileged on a read-only root filesystem, with a
separate browser. Only the reverse proxy is reachable from outside. A one-shot initializer generates the egress CA on
first startup and shares its public trust store through a named volume.

This page describes the stack. The short version is in the repository's README:

```bash
docker compose up --build                              # Docker (transparent DNS interception)
docker compose -f docker-compose.podman.yml up --build # Podman (explicit HTTP proxy :8888)
```

Then open the published address on the Docker host: <http://localhost:8787>.

## Requirements

- **Docker Engine 29 or newer.** The app image uses `COPY --parents`, which older engines do not understand.
- **Docker Compose v5** (`docker compose`).
- About 3 GB of memory for the default stack, most of it for the browser. The optional `agent` service has a 512 MB
  memory limit; allow for that separately when running it alongside the stack.
- A Compose provider that supports `depends_on: condition: service_completed_successfully`. Test this when using
  Podman Compose; provider implementations may differ. In particular, podman-compose 1.6.0 maps this condition to
  `stopped`, without distinguishing successful from failed initialization: check the initializer exit codes before
  using the stack.

## Services

| Service   | Built from / image                   | Networks           | Purpose                                                     |
|-----------|--------------------------------------|--------------------|-------------------------------------------------------------|
| `ca-init` | `docker/ca-init.Dockerfile`          | none               | one-shot CA and system trust-store initialization           |
| `gateway` | `ironsh/iron-proxy:0.61.0`           | internal, edge     | DNS interception and allowlisted HTTP/HTTPS MITM proxy      |
| `chrome`  | `docker/chrome.Dockerfile`           | internal           | browser with the proxy CA imported into its NSS database    |
| `app`     | `docker/app.Dockerfile`              | internal           | Pi Pocket                                                   |
| `agent`   | `docker/agent.Dockerfile`            | internal           | optional interactive Pi CLI, sharing sign-ins and workspace |
| `ingress` | `nginxinc/nginx-unprivileged:alpine` | frontend, internal | reverse proxy; the only published port                      |

## Network isolation

Three networks separate ingress, the app, and egress. Only `edge` has a route to the internet, and only `ingress` is
reachable from the host.

```
                              host / LAN
                                  │
                          published :8787
                                  │
                                  ▼
                    ┌───────────────────────────┐
                    │ ingress                   │
                    │ nginx-unprivileged        │
                    │ frontend + internal       │
                    └─────────────┬─────────────┘
                                  │ http://app:8787
  ────────────────────────────────┼─────────────────────────────────────
  internal · 172.28.0.0/24 · internal: true — no route out
  ────────────────────────────────┼─────────────────────────────────────
                                  ▼
     ┌───────────────────────┐           ┌───────────────────────┐
     │ app                   │  CDP:9222 │ chrome                │
     │ Pi Pocket (user)      ├──────────▶│ headless-shell        │
     │ /workspace (rw)       │           │ 172.28.0.10 (ro)      │
     │                       │           │ /workspace (ro)       │
     └───────────┬───────────┘           └───────────┬───────────┘
                 │                                   │
                 │                                   │
                 └───────────────┬───────────────────┘
                                 ▼
                      ┌───────────────────────────┐
                      │ gateway                   │
                      │ iron-proxy .11            │
                      │ Docker: DNS :53 + :80/443 │
                      │ Podman: proxy :8888       │
                      └─────────────┬─────────────┘
  ────────────────────────────────┼──────────────────────────────────
  edge · the only network with a route to the internet
  ────────────────────────────────┼──────────────────────────────────
                                  ▼
                              the internet
```

The optional `agent` service joins `internal` only. Like the app, it reaches the internet through the allowlisted
gateway; it is not started by the default `docker compose up`.

What can talk to what:

| From                     | To          | Port   | What                                            |
|--------------------------|-------------|--------|-------------------------------------------------|
| host                     | `ingress`   | 8787   | the published app                               |
| `ingress`                | `app`       | 8787   | reverse proxy                                   |
| `app`                    | `chrome`    | 9222   | the DevTools protocol                           |
| `app`, `agent`, `chrome` | `gateway`   | 53/UDP | DNS interception (`docker-compose.yml`)         |
| `app`, `agent`, `chrome` | `gateway`   | 80/443 | DNS-intercepted HTTP/HTTPS (`docker-compose.yml`) |
| `app`, `agent`, `chrome` | `gateway`   | 8888   | explicit HTTP/HTTPS proxy (`docker-compose.podman.yml`) |
| `gateway`                | internet    | 80/443 | allowed HTTP and HTTPS upstream requests        |
| `gateway`                | runtime DNS | 53     | upstream lookups for proxy requests             |

What cannot happen:

- `app`, `chrome`, and `agent` cannot reach the internet directly. They are on `internal`, which has no route out;
  their only way out is `gateway`.
- `chrome`'s DevTools port 9222 is never published, and the endpoint has no authentication.
- 8787 is the only published port, and only `ingress` is on `frontend`.

## DNS, explicit proxy, and the egress allowlist

Two Compose files select the egress routing mode while sharing `docker/iron-proxy.yaml`:

- **`docker-compose.yml` (Docker — transparent DNS interception):** Docker's embedded DNS (`127.0.0.11`) resolves
  Compose service names and forwards external queries to Iron-proxy at `172.28.0.11`. External A queries return
  `172.28.0.11`, **including names not on the allowlist** (the listener is UDP-only and returns no AAAA address for
  intercepted names). Clients connect directly to `172.28.0.11` on ports 80/443 without `HTTP_PROXY` env vars.
- **`docker-compose.podman.yml` (Podman — explicit HTTP proxy):** Podman's `aardvark-dns` refuses to forward external
  DNS queries on `internal: true` networks, so `docker-compose.podman.yml` enables `IRON_PROXY_TUNNEL_LISTEN=172.28.0.11:8888`
  on `gateway` and configures `HTTP_PROXY`/`HTTPS_PROXY`/`NO_PROXY`, `NODE_USE_ENV_PROXY=1`, and Chrome's
  `--proxy-server=http://gateway:8888` so clients resolve `gateway` locally and send `CONNECT` / HTTP requests to `:8888`.

In both modes, `docker/iron-proxy.yaml` enforces the HTTP/HTTPS allowlist; an unlisted request is rejected by the
proxy, not DNS. `gateway` itself uses the runtime's upstream resolver, not its own interception listener, so it can
resolve real upstream addresses, including local names supplied by your host's DNS. Other direct internet traffic
remains blocked by the internal network.

The defaults allow `radius.earendil.com`, `radius.pi.dev`, `pi.dev`, the listed GitHub hosts, the local Git host and
`api.typesafe.ai`. Edit the transform's `domains` or rules for your providers; the same file also configures secret
replacement. After editing it, recreate the gateway:

```bash
docker compose up -d --force-recreate gateway
```

When upgrading from the dnsmasq stack, remove the old container before starting the gateway, which takes over its
internal IP (the named volumes are preserved):

```bash
docker compose down --remove-orphans
docker compose up -d --build --remove-orphans
```

## Egress-proxy CA and trust

On startup, `ca-init` creates a P-256 CA if the private volume is empty and reuses it on subsequent starts. It fails
on an incomplete, expired, or mismatched pair. The initializer publishes the certificate alongside the Debian
system roots as both a combined PEM bundle and an OpenSSL hashed certificate directory. Client services (`app`,
`agent`, and `chrome`) mount that public store read-only at `/etc/ssl/certs`; common OpenSSL, curl, Git, Python,
and Node (`NODE_EXTRA_CA_CERTS`) CA environment variables point to it, and Chrome imports the CA into its NSS
database at each startup. `gateway` reads its CA key and certificate directly from `ca-private` and keeps its
image's own system roots for upstream TLS. Tools with independent trust stores may require additional configuration.

The key and certificate are persisted in `ca-private`, mounted only by `ca-init` and `gateway`. Both run as UID
10003; the private directory is mode 0700 and the key mode 0600. The volume is not a substitute for protecting the
container host or engine. Back up
the private volume securely. The public store in `ca-public` is rebuilt on initialization from the CA and the
initializer image's Debian CA package; it does not include custom roots added separately to other images. Rebuild the
initializer image to pick up updated system roots. Unchanged stores are left
in place when another Compose invocation starts; updates replace files atomically per entry. `IRON_PROXY_CA_DAYS`
and `IRON_PROXY_CA_SUBJECT` affect newly generated CAs only.

To rotate the CA, stop all services, securely back up the old private volume if needed, remove **only** the two CA
volumes, then start again (this creates a new CA without rebuilding client images):

```bash
docker compose down
docker volume rm pi-pocket_ca-private pi-pocket_ca-public
docker compose up -d --build
```

Chrome replaces its `iron-proxy` NSS entry on startup; the `chrome-nssdb` volume need not be deleted. Test browser
and shell-tool HTTPS after rotation. `docker compose down -v` also deletes the CA and all application data volumes.

If upgrading from the old file-based setup, the files `secrets/iron-proxy/ca.key` and
`docker/iron-proxy-ca.crt` are not imported or deleted: a new CA is generated. Securely archive or delete the old
key after the transition. The MITM proxy can see decrypted traffic; do not log credential headers or request bodies.

## Configuration files

The app and optional Pi CLI images bundle their defaults, while Compose mounts the deployment-specific proxy
configuration and CA:

- `docker/pi-pocket/config.json` — Pi Pocket's initial `config.json` with an owner user and the MCP extension
  enabled. Contains a default `ownerToken` ("letmein") for development; rotate it on first login.
- `docker/pi/agent/settings.json` — Pi agent settings, including `collapseChangelog: true` and `codemode`
  enabled by default via `defaultTools`; used by both the app and Pi CLI images.
- `docker/pi/agent/mcp.json` — MCP server configuration, pointing to the Radius MCP endpoint; used by both images.
- `src/pocket-mcp/` — the pinned pocket-mcp submodule. The image copies `mcp.ts` and `mcp/` into Pi Pocket's
  extensions directory.
- `docker/iron-proxy.yaml` — Iron-proxy listeners, CA paths, and initial host allowlist.
- `docker/ca-init.sh` and `docker/ca-init.Dockerfile` — initialize the CA and public trust store at startup.
- `docker/chrome-entrypoint.sh` — imports the current CA into Chrome's NSS database before launching.
- A remote extension (`whimsical.ts`) is fetched from GitHub at build time.

## Run the Pi CLI

The optional Pi CLI container uses the same `pi-data`, `pi-home`, and `pi-workspace` volumes as the app, so it shares
Pi's sign-ins and the working files. Start it interactively with:

```bash
docker compose --profile agent run --build --rm agent
```

The container targets `linux/amd64`, is available only on the internal network, and uses the same allowlisted
gateway for egress. On other host architectures it needs container-runtime emulation. `docker compose up` without the
`agent` profile does not start it.

## Data and the workspace

Named volumes and the workspace bind mount hold state that must survive container recreation:

| Volume           | Mounted at                          | Holds                                                                   |
|------------------|-------------------------------------|-------------------------------------------------------------------------|
| `pi-home`        | `/home/user`                        | `$HOME`: git config, SSH keys, package caches, and other per-user state |
| `pi-data`        | `/home/user/.pi`                    | Pi's sign-ins, models, skills, sessions, and MCP config                 |
| `pi-pocket-data` | `/home/user/.pi-pocket`             | Pi Pocket's `config.json`, `pocket.sqlite`, drop-ins, and themes        |
| `pi-workspace`   | `/workspace`                        | bind mount to `${PI_WORKSPACE_DIR:-./workspace}` on the host            |
| `chrome-nssdb`   | `/home/user/.local/share/pki/nssdb` | Chrome's writable NSS certificate database                              |
| `ca-private`     | `/run/iron-proxy` (gateway)         | CA signing key and certificate                                          |
| `ca-public`      | `/etc/ssl/certs`                    | public system roots and proxy CA; regenerated by `ca-init`              |

`pi-workspace` defaults to a bind mount of `./workspace` (configurable via `PI_WORKSPACE_DIR` in `.env`); the other
volumes are named Docker volumes.

## Container identities and bind mounts

`app`, `agent`, `chrome`, and `ca-init` define a non-root account named `user` with `HOME=/home/user`. By default,
`app`, `agent`, and `chrome` share UID/GID `10001` (`APP_UID`/`APP_GID`), `gateway` and `ca-init` run as UID/GID
`10003`, and `ingress` runs as `nginx`. Chrome mounts `/workspace` read-only so it can read workspace files created
by `app` and `agent` without being able to modify them. All services drop capabilities, including the CA initializer.

These IDs and paths assume **fresh named volumes**. This configuration does not migrate volumes created by an
older version. Back up anything needed and create new volumes before starting it; `docker compose down -v` deletes
all stack data, including the CA.

For a rootful Docker host, set `APP_UID` and `APP_GID` in `.env` to match your host user's UID/GID, rebuild `app`,
`agent`, and `chrome`, and ensure `./workspace` (`PI_WORKSPACE_DIR`) is writable by that identity. The build args
create the `user` account with those IDs; changing them later does not change ownership of existing named volumes.
Do not select UID or GID 0.

For rootless Podman, container IDs are user-namespace IDs, not normally the host IDs with the same numbers. For the
workspace bind mount, use an appropriate Podman user-namespace mapping such as `keep-id` or arrange host ACLs for
the mapped IDs. Containers sharing volumes must use compatible mappings: in particular, `app`, `agent`, and `chrome`
share `APP_UID`/`APP_GID`, and `gateway` and `ca-init` need compatible mappings for `ca-private`. On SELinux
systems, arrange appropriate labels for bind mounts too. Do not recursively change ownership or labels without
understanding the impact on host files.

`proxy-secrets.json` (copied from `proxy-secrets.example.json`) is a file-backed Compose secret mounted only in
`gateway`. It must be readable by the gateway's mapped UID `10003`. Docker Compose file-backed secrets may retain
host-file ownership and permissions, so a mode-0600 file owned by another user will not work merely by setting
Compose secret `uid`/`gid`. Grant the gateway read access using an appropriate host ACL or use a suitable secret
provider; for rootless Podman the host-mapped UID and SELinux label must be used. Avoid making credentials
world-readable. The file is excluded from Git and the root build context.

Copy files out of the workspace volume, or back in:

```bash
docker compose cp app:/workspace/. ./workspace/
docker compose cp ./workspace/. app:/workspace/
```

## Security

- **The browser endpoint has no authentication.** Anyone who can reach port 9222 controls the browser and can read
  every page's cookies and files. It stays on `internal`, and port 9222 is not published.
- **Lancet Guard is off.** The compose sets `PI_POCKET_GUARD=off`. Remove the line to turn the guard on, and
  allowlist any host it needs.
- **Read-only root filesystem.** Every service, including `ca-init`, runs as a non-root user with `read_only: true`,
  all capabilities dropped, and `no-new-privileges`. The gateway sets the network-namespace
  `ip_unprivileged_port_start` to 0 so
  its non-root process can listen on ports 53, 80 and 443 without `NET_BIND_SERVICE`.
- **TLS interception.** Services trust the local proxy CA at runtime. Only `ca-init` and `gateway` mount its private
  key; rotate it if compromised.
- **Default-deny egress.** A process that escapes the app or `agent` still cannot reach the internet except
  through the allowlisted proxy.
- **Shared agent access.** `agent` can run commands against the shared workspace and read the shared home volume
  (including SSH keys) and Pi sign-ins. Use it only with work and credentials you intend it to access.
- **The sign-in link is in the logs.** `docker compose logs app` prints the owner's sign-in link. Keep it private,
  as you would on the host.

## Operations

```bash
docker compose up -d --build      # build images and initialize the CA before starting services
docker compose logs -f app        # watch, and read the sign-in link
docker compose ps                 # gateway health, including DNS
docker compose down               # stop; the volumes stay
docker compose down -v            # stop and delete the volumes too
```

`ca-init` must complete and `gateway` must pass its DNS and HTTP healthcheck before `app`, `chrome`, or `agent`
starts. The launcher prints the address it detects inside the container; open the published one instead:
`http://localhost:8787` on the Docker host,
or `http://<host>:8787` from the network.

To verify the container identities, CA isolation, secret readability, and workspace permissions against a running
stack, build the optional agent and run:

```bash
docker compose --profile agent build agent
sh tests/container-identities.sh
# For Podman:
COMPOSE_ENGINE=podman COMPOSE_FILE=docker-compose.podman.yml sh tests/container-identities.sh
```

To check service-name resolution, DNS interception, allowed GitHub HTTPS, and rejected HTTP(S) requests against a
running Docker stack (`docker-compose.yml`), run `sh tests/iron-proxy-dns.sh`. It starts the optional agent image and
needs access to GitHub.
For a host-side test without containers, set `IRON_PROXY_BIN` to the verified v0.61.0 release binary and run
`sh tests/iron-proxy-local.sh`; this checks the proxy config, DNS, and direct HTTPS/HTTP interception.

## Caveats

- The runtime must permit the gateway's namespaced `net.ipv4.ip_unprivileged_port_start` sysctl. Verify this and
  internal service-name resolution with your Podman Compose provider; behavior may differ from Docker Compose.
- Iron-proxy is pinned to version `0.61.0` without an image digest; pin digests for `iron-proxy`, Chrome, and other
  third-party images for a fully reproducible deployment.
- The app image installs `git`, `ca-certificates`, `ripgrep`, and `fd-find` on a Debian base, so Pi's shell tools
  work. It does not install a browser: that is the `chrome` service.
- The app runs with `PI_OFFLINE=1` and `PI_TELEMETRY=0` — no version checks or telemetry.
- `chrome` is capped at 2 GB of memory, 1 GB of shared memory, and 256 processes. Lower `shm_size` only together
  with `--disable-dev-shm-usage`.
