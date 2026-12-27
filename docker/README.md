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

The development sandbox runs a separate container runtime sidecar outside this
repository's Compose files; [`SIDECAR.md`](SIDECAR.md) describes it and how to keep it off the host's network. (For
running nested containers from `app` or `agent` in rootful Docker deployments, see the `podman` profile of
[`docker-compose.yml`](../docker-compose.yml) below.)

How the sandbox was tested from the inside, and what those results do and do not cover, is in
[`SANDBOX-TESTING.md`](SANDBOX-TESTING.md).

## Services

| Service       | Built from / image                             | Networks                | Purpose                                                                       |
| ------------- | ---------------------------------------------- | ----------------------- | ----------------------------------------------------------------------------- |
| `ca-init`     | `docker/ca-init.Dockerfile`                    | none                    | one-shot CA and system trust-store initialization                             |
| `gateway`     | `ironsh/iron-proxy:0.65.0`                     | internal, edge, sandbox | DNS interception and allowlisted HTTP/HTTPS MITM proxy                        |
| `chrome`      | `docker/chrome.Dockerfile`                     | `service:app`           | browser with the proxy CA imported into its NSS database (`pocket` profile)   |
| `app`         | `docker/app.Dockerfile`                        | internal                | Pi Pocket (`pocket` profile)                                                  |
| `agent`       | `docker/agent.Dockerfile`                      | internal                | optional interactive Pi CLI, sharing sign-ins and workspace (`agent` profile) |
| `claude-code` | `docker/claude-code.Dockerfile`                | internal                | optional interactive Claude Code CLI (`claude` profile)                       |
| `roam`        | `docker/pi-roam.Dockerfile`                    | internal                | Pi Roam server (`roam` profile)                                                |
| `ingress`     | `nginx/nginx-unprivileged:1.31.10-alpine-perl` | frontend, internal      | reverse proxy for Pi Pocket and Pi Roam (`pocket`, `roam` profiles)            |
| `podman`      | `docker/podman-sidecar.Dockerfile`             | sandbox                 | rootless Podman daemon; on by default (`COMPOSE_PROFILES=podman` in `.env`)   |

## Network isolation

Three networks separate ingress, the apps, and egress. Only `edge` has a route to the internet, and only `ingress`
is reachable from the host.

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
  internal · 172.28.0.0/24 · macvlan on a host dummy link — no host address, no route out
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
                      │ iron-proxy .2             │
                      │ Docker: DNS :53 + :80/443 │
                      │ Podman: proxy :8888       │
                      └─────────────┬─────────────┘
  ────────────────────────────────┼──────────────────────────────────
  edge · the only network with a route to the internet
  ────────────────────────────────┼──────────────────────────────────
                                  ▼
                              the internet
```

The optional `agent` and `roam` services join `internal` only. Like the app, they reach the internet through the
allowlisted gateway; neither is started by the default `docker compose up`. A separate `sandbox` network (`172.29.0.0/24`,
`macvlan` on a host dummy link) connects `podman` (`172.29.0.10`) and `gateway` (`172.29.0.2:8888`). The network and
the gateway's tunnel listener always exist in `docker-compose.yml`; with the `podman` profile off there are simply
no clients on the segment. The profile is enabled by default through `COMPOSE_PROFILES=podman` in `.env`.

With the `podman` profile, the sidecar runs on its own isolated segment:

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
  ────────────────────────────────┼────────────────────────────────────────────────────
  internal · 172.28.0.0/24 · macvlan on a host dummy link — no host address, no route out
  ────────────────────────────────┼────────────────────────────────────────────────────
                                  ▼
     ┌───────────────────────┐  CDP:9222 ┌───────────────────────┐
     │ app 172.28.0.10       │           │ chrome                │
     │ agent 172.28.0.X      │           │ (shares app's netns)  │
     └───────────┬───────────┘           └───────────┬───────────┘
                 │ DNS :53, HTTP(S) :80/:443         │
                 └────────────────┬──────────────────┘
                                  ▼
                         image pulls via tunnel :8888
                      ┌─────────────────────────────┐      ┌───────────────────────┐
                      │ gateway (iron-proxy)        │      │ podman sidecar        │
                      │ internal  172.28.0.2        │◀─────│ 172.29.0.10           │
                      │ sandbox   172.29.0.2:8888   │      │ rootless, own uid     │
                      └───────────┬─────────────────┘      └───────────────────────┘
                                  │
  ────────────────────────────────┼────────────────────────────────────────────────────
  sandbox · 172.29.0.0/24 · macvlan on a host dummy link — gateway + podman only, no host address
  ────────────────────────────────┼────────────────────────────────────────────────────
                                  │
  ────────────────────────────────┼────────────────────────────────────────────────────
  edge · the only network with a route to the internet
  ────────────────────────────────┼────────────────────────────────────────────────────
                                  ▼
                               the internet
```

`app` and `agent` additionally reach the sidecar through a Unix socket in the `podman-sock` volume
(`/run/podman/podman.sock`) — a shared volume, not a network path, so it is not drawn. Only `gateway` and
`podman` attach to `sandbox`, the host has no address on it, and it has no route out.

What can talk to what:

| From                     | To          | Port   | What                                                    |
| ------------------------ | ----------- | ------ | ------------------------------------------------------- |
| host                     | `ingress`   | 8787   | the published app                                       |
| host                     | `ingress`   | 8799   | the published Pi Roam UI                                |
| `ingress`                | `app`       | 8787   | reverse proxy                                           |
| `ingress`                | `roam`      | 8799   | reverse proxy for Pi Roam                               |
| `app`                    | `chrome`    | 9222   | the DevTools protocol                                   |
| `app`, `agent`, `roam`, `chrome` | `gateway` | 53/UDP | DNS interception (`docker-compose.yml`)             |
| `app`, `agent`, `roam`, `chrome` | `gateway` | 80/443 | DNS-intercepted HTTP/HTTPS (`docker-compose.yml`)   |
| `app`, `agent`, `roam`, `chrome` | `gateway` | 8888   | explicit HTTP/HTTPS proxy (`docker-compose.podman.yml`) |
| `podman` (on by default) | `gateway`   | 8888   | explicit HTTP/HTTPS proxy (`--profile podman`)          |
| `gateway`                | internet    | 80/443 | allowed HTTP and HTTPS upstream requests                |
| `gateway`                | runtime DNS | 53     | upstream lookups for proxy requests                     |

What cannot happen:

- `app`, `chrome`, `agent`, and `roam` cannot reach the internet directly. They are on `internal`, which has no
  route out; their only way out is `gateway`.
- Nothing in the sandbox can reach services on the host itself. See "Host isolation" below.
- `chrome`'s DevTools port 9222 is never published to the host, and the endpoint has no authentication: anything on
  `internal` can drive the browser. See "Chrome DevTools" below.
- 8787 and 8799 are the published ports, and only `ingress` is on `frontend`.

## Host isolation

A Docker bridge puts the host itself on the sandbox subnet: the bridge gateway, `172.28.0.1`, is an address of the
host. `internal: true` removes the default route, so nothing reaches the internet that way, but it does not remove
that address. Every host service that listens on `0.0.0.0` is then reachable from inside the sandbox. On a TrueNAS
host, `sshd` (22), `rpcbind` (111) and NFS (2049) were all reachable at `172.28.0.1`, while services bound to a
specific address (web UI, SMB, iSCSI) were not.

`internal` in `docker-compose.yml` is therefore a **macvlan** network instead of a bridge. With no `parent` option, Docker creates a `dummy` link and uses it as the parent; Docker documents this as equivalent to `--internal` for this driver. The host has no address on that segment, so there is nothing to reach, and the containers still reach each other. The subnet and every container address stay as they were, so `iron-proxy.yaml`, DNS interception and `NO_PROXY` are untouched.

For **rootless Podman** (`docker-compose.podman.yml`), `internal` stays `driver: bridge` with `internal: true`: `netavark` does not auto-create a `dummy` parent for `macvlan` (omitting `parent` attaches to `pasta`'s tap device and leaks L2/ARP onto the LAN, while `parent: dummy0` in `--rootless-netns` fails `network create` validation). In rootless mode the bridge lives inside `--rootless-netns` where host `0.0.0.0` services are not listening; do not run `docker-compose.podman.yml` under **rootful** Podman without switching `internal` to `macvlan` on a host `dummy` link.

Do not set `parent` to a real interface: that puts the sandbox on a network the host can reach, and on the LAN it would also let containers bypass `gateway`.

Traffic still flows, and only the internal segment uses the dummy parent:

- **Container to container** on `internal` (`app` to `gateway`, `app` to `chrome`, `ingress` to `app`) is switched in
  software by the macvlan driver. In bridge mode it looks the destination MAC up in the port hash and calls
  `dev_forward_skb()`, so the frame never needs the parent to have an uplink. ARP works for the same reason:
  the request is broadcast to the siblings, and the reply is a unicast to a known port.
- **Egress to the internet** goes from the container to `gateway` on `internal` (previous point), and `gateway`
  forwards it out its own `edge` bridge, which is an ordinary Docker bridge with host NAT. The dummy carries none of
  this.
- **Ingress on 8787** is published by the host on the `frontend` bridge, where `ingress` also sits.

So the dummy parent carries container-to-container frames only, which is what Docker's own driver logs as
"Empty -o parent= limit communications to other containers inside of network".

`ingress` keeps its `frontend` bridge, and that bridge is what publishes 8787; macvlan does not carry published ports. Docker Desktop does not support macvlan, and Docker does not support it in rootless mode.

`tests/host-isolation.sh` checks this on a running stack: it sweeps the sandbox subnet and fails on any responder
that is not a stack container, so it catches a host address wherever it appears.

## Chrome DevTools

`chrome` runs with `network_mode: "service:app"`, so both share one network namespace. `app` reaches DevTools at
`127.0.0.1:9222` (`PI_POCKET_BROWSER_URL=http://127.0.0.1:9222`), without a network hop. `chrome` has no address or
service-name alias of its own, and `app` no longer depends on it: `chrome` depends on `app` instead, and Pi Pocket
connects to the browser when it needs it, not at startup.

Chromium binds DevTools on every interface of that namespace, so app's sandbox address answers on 9222 as well:
`gateway`, `ingress` and `agent` can drive the browser, and the endpoint has no authentication. That is accepted.
The endpoint stays inside the same sandbox as those containers, it is never published to the host or the LAN, and
the browser profile is a scratch directory in a tmpfs (`--user-data-dir=/tmp/chrome`), so it holds no durable
credentials of its own. Do not treat 9222 as a boundary: anything that reaches the `internal` network controls the
browser and can read the cookies of the pages Pi browsed.

The shared namespace has a second effect: a compromised Chromium shares a loopback with `app` and can reach
whatever `app` listens on locally. `app` listens on 8787 on all interfaces anyway, so the extra reach is small;
check before adding a loopback-only listener to `app`.

## DNS, explicit proxy, and the egress allowlist

Two Compose files select the egress routing mode while sharing `docker/iron-proxy.yaml`:

- **`docker-compose.yml` (Docker — transparent DNS interception):** Docker's embedded DNS (`127.0.0.11`) resolves
  Compose service names and forwards external queries to Iron-proxy at `172.28.0.2`. External A queries return
  `172.28.0.2`, **including names not on the allowlist** (the listener is UDP-only and returns no AAAA address for
  intercepted names). Clients connect directly to `172.28.0.2` on ports 80/443 without `HTTP_PROXY` env vars.
- **`docker-compose.podman.yml` (Podman — explicit HTTP proxy):** Podman's `aardvark-dns` refuses to forward external
  DNS queries on `internal: true` networks, and static IPs/`extra_hosts` entries on `internal` are shared in
  `docker-compose.base.yml`. `docker-compose.podman.yml` enables `IRON_PROXY_TUNNEL_LISTEN=172.28.0.2:8888` on
  `gateway` and configures `HTTP_PROXY`/`HTTPS_PROXY`/`NO_PROXY`, `NODE_USE_ENV_PROXY=1`, and Chrome's
  `--proxy-server=http://gateway:8888` so clients resolve `gateway` and send `CONNECT` / HTTP requests to `:8888`.

In both modes, `docker/iron-proxy.yaml` enforces the HTTP/HTTPS allowlist; an unlisted request is rejected by the
proxy, not DNS. `gateway` itself uses the runtime's upstream resolver, not its own interception listener, so it can
resolve real upstream addresses, including local names supplied by your host's DNS. Other direct internet traffic
remains blocked by the internal network.

The defaults allow `radius.earendil.com`, `radius.pi.dev`, `pi.dev`, the listed GitHub hosts, the local Git host,
package registries, `api.typesafe.ai`, and the Claude Code endpoints (`claude.ai`, `api.anthropic.com`; the former
is also the OAuth host for Claude Code's subscription auth). Pi Roam uses the same Radius, `pi.dev` model-catalog,
npm, and GitHub hosts for its server, Radius sign-in, and plugin sources; Radius-only model access needs no extra
allowlist entries. Edit the transform's `domains` or rules for your
providers; the same file
also configures secret replacement and injection. After editing it, recreate the gateway:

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
`agent`, `roam`, and `chrome`) mount that public store read-only at `/etc/ssl/certs`; common OpenSSL, curl, Git, Python,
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
- `docker/pi/agent/settings.json` — Pi agent settings, including `collapseChangelog: true`, `codemode`
  enabled by default via `defaultTools`; used by both the app and Pi CLI images.
- `docker/pi/agent/mcp.json` — MCP server configuration, pointing to the Radius MCP endpoint; used by both images.
- `src/pocket-mcp/` — the pinned pocket-mcp submodule. The image copies `mcp.ts` and `mcp/` into Pi Pocket's
  extensions directory.
- `docker/iron-proxy.yaml` — Iron-proxy listeners, CA paths, and initial host allowlist.
- `docker/ca-init.sh` and `docker/ca-init.Dockerfile` — initialize the CA and public trust store at startup.
- `docker/chrome-entrypoint.sh` — imports the current CA into Chrome's NSS database before launching.
- `docker/pi-roam.Dockerfile` and `docker/pi-roam/entrypoint.sh` — Pi Roam image and foreground server entrypoint
  (`roam` profile). `docker/nginx.conf` proxies both Pi Pocket and Pi Roam.
- `docker/podman-sidecar.Dockerfile` and `docker/podman/` — rootless Podman sidecar (`--profile podman` in
  `docker-compose.yml`, enabled by default via `.env`) for rootful Docker deployments.
- A remote extension (`whimsical.ts`) is fetched from GitHub at build time.

## Run the Pi CLI

The optional Pi CLI container shares `pi-data`, `pi-home`, and the `./workspace` bind mount with the app, so it
uses the same Pi sign-ins and working files. Start it interactively with:

```bash
docker compose --profile agent run --build --rm agent
# Or for Podman:
docker compose -f docker-compose.podman.yml --profile agent run --build --rm agent
```

The container targets `linux/amd64`, is available only on the internal network, and uses the same allowlisted
gateway for egress. On other host architectures it needs container-runtime emulation. `docker compose up` without the
`agent` profile does not start it.

## Run Claude Code

The `claude-code` container runs [Claude Code](https://code.claude.com/) from the pinned
`CLAUDE_CODE_VERSION` (`.env`). It shares the `./workspace` bind mount with the other harnesses and persists its
configuration and credentials in the `claude-home` volume (`/home/user`, i.e. `~/.claude`).

```bash
docker compose --profile claude run --build --rm claude-code
# Or for Podman:
docker compose -f docker-compose.podman.yml --profile claude run --build --rm claude-code
```

No Anthropic API keys are injected: Claude Code performs its own claude.ai subscription OAuth on first run (the browser flow
runs through the allowlist's `claude.ai` and `api.anthropic.com` entries) and stores the resulting credentials in
`~/.claude`. `pocket` and `claude` are meant to be chosen per deployment; combining them is possible but the
`claude-home` and `pi-home` volumes keep their state separate.

## Podman sidecar (running containers from `app` / `agent`)

For **rootful Docker** deployments (`docker-compose.yml` only — do not combine with `docker-compose.podman.yml`),
the `podman` profile adds a rootless `podman` sidecar service and exposes its Unix socket
(`/run/podman/podman.sock`, symlinked at `/var/run/docker.sock`) to `app`, `agent`, and `roam`. The repository's `.env`
sets `COMPOSE_PROFILES=podman`, so a plain `docker compose up` already includes the sidecar; disable it with:

```bash
COMPOSE_PROFILES= docker compose up -d --build
```

`app`, `agent`, and `roam` include `podman-remote` (with `podman` and `docker` symlinks) and `DOCKER_HOST` /
`CONTAINER_HOST` pointing at the sidecar socket. That wiring — and the `podman-sock` volume mounted at
`/run/podman` — is always present in the Docker stack; with the profile off there is simply no socket behind it, so
nested-container commands fail with a missing socket. `app`/`agent`/`roam` also have no `depends_on` on `podman`: it is
profile-gated, and a dependency from an always-on service would force the sidecar to start. The socket appears a few
seconds after boot; the sidecar's healthcheck reports readiness.

### Sidecar network, proxy, and TLS trust

`podman` joins only the `sandbox` network (`172.29.0.0/24`), which uses `driver: macvlan` (`internal: true`, no
`parent`) just like `internal` in `docker-compose.yml`. Because `pasta` translates inner-container traffic into the
sidecar's network namespace, keeping `sandbox` on an isolated `macvlan` segment prevents both `podman` (`172.29.0.10`)
and inner containers from reaching host `0.0.0.0` services via a bridge gateway. `gateway` always joins `sandbox` at
`172.29.0.2` and binds the tunnel listener there (`IRON_PROXY_TUNNEL_LISTEN=172.29.0.2:8888`); with the `podman`
profile off nothing reaches it. The Docker Hub registry domains (`docker.io`, `index.docker.io`, `auth.docker.io`,
`registry-1.docker.io`) are allowlisted in `docker/iron-proxy.yaml` already; other external registries are opt-in —
uncomment the domains you need.

Because `app` (`internal`) and `podman` (`sandbox`) share no network, inner containers cannot reach `app:8787`,
`chrome:9222`, or `ingress`, and `app` cannot connect to ports published (`-p`) on `podman`'s network interface.

Note how TLS trust works for pulls vs. inner containers:

- `podman` mounts `ca-public` at `/etc/iron-proxy-certs:ro` and sets `SSL_CERT_FILE` / `SSL_CERT_DIR` /
  `CURL_CA_BUNDLE`, so `podman pull` trusts the Iron-proxy MITM CA.
- `http_proxy = true` in `docker/podman/containers.conf` passes `HTTP_PROXY`, `HTTPS_PROXY`, and `NO_PROXY` into inner
  containers, **not** `SSL_CERT_FILE` or `/etc/iron-proxy-certs`. HTTPS inside inner containers (for example `apk`,
  `apt`, `curl`, or `pip` during `docker build` or `docker run`) fails certificate verification unless you explicitly
  mount and configure the CA inside the inner container. Remember that `-v SRC:DST` resolves `SRC` on the `podman`
  sidecar (`/etc/iron-proxy-certs`), not on `app` (`/etc/ssl/certs`).

Because nested rootless containers require creating user namespaces and mounting `/proc` and overlayfs, the `podman`
sidecar relaxes `no-new-privileges`, adds `SETUID`/`SETGID` (for `newuidmap`/`newgidmap`), sets `apparmor=unconfined`
and `systempaths=unconfined`, mounts `/dev/net/tun`, and disables kernel keyrings (`keyring = false` in
`docker/podman/containers.conf` so `crun` does not call `keyctl`).

### Running OCI containers from `app` / `agent`

Inside `app` or `agent`, the `docker` and `podman` commands are `podman-remote` clients pointing at the
sidecar socket (see the top of this chapter), so this is all it takes to run a public image:

```sh
docker run --rm -v "$PWD":/src -w /src golang:1.27.3 go test ./...
```

Common gotchas:

- **Inner containers must trust the MITM CA themselves.** The sidecar trusts the proxy CA and passes
  `HTTP_PROXY`/`HTTPS_PROXY`/`NO_PROXY` into inner containers, but not the CA (see
  [Sidecar network, proxy, and TLS trust](#sidecar-network-proxy-and-tls-trust)). Anything that does HTTPS
  inside the container — `go`, `apt`, `apk`, `pip`, `curl` — fails certificate verification until the
  workload's trust store contains it. Workloads that bundle their own trust store (or whose store path is
  not writable) need the CA mounted explicitly. In `app`/`agent` the CA lives at
  `/etc/ssl/certs/iron-proxy.pem`; copy it to the workspace and mount it where the image reads its certs:

  ```sh
  cp /etc/ssl/certs/iron-proxy.pem cabundle.pem

  docker run --rm \
    -v "$PWD":/src -w /src \
    -v cabundle.pem:/etc/ssl/certs/ca-certificates.crt:ro \
    golang:1.27.3 go test ./...
  ```

- **Only `./workspace` is shared.** The sidecar mounts `/workspace` (plus its own `/storage` and the
  socket); `pi-home`, `pi-data`, `pi-pocket-data`, and the gateway's secret environment
  (sourced from `secrets.env`) are not visible from inner containers. Pass everything the workload
  needs through the workspace.
- **No reach into the stack or the host.** Inner containers egress only through the allowlisted gateway via
  the sidecar's proxy environment; they cannot reach `app`, `chrome`, `ingress`, or host services, and
  ports published with `-p` are not reachable from `app`/`agent` either.
- **Inner `root` is not host `root`.** It maps to `PODMAN_UID` (`10002`) or a subordinate UID, so files a
  workload writes to `/workspace` are owned by those IDs. Shared paths need group-writable modes
  (`0775`/`0664`) for `app`/`agent` to keep writing (see
  [The sidecar runs as its own uid](#the-sidecar-runs-as-its-own-uid)).
- **Resource limits are the sidecar's.** The sidecar disables per-container cgroups, so `--cpus`/`--memory`
  on inner containers are not enforced; everything inside shares the sidecar's `mem_limit: 2g`,
  `cpus: 2`, and `pids_limit: 2048`.
- **The socket may not be ready (or present) yet.** `app`/`agent` have no startup dependency on the
  sidecar (it is profile-gated, see the top of this chapter); right after boot — or with the `podman`
  profile disabled — commands fail with a missing socket. Wait for the sidecar's healthcheck to pass before
  scripting against it.

### The sidecar runs as its own uid

The sidecar does not run as `APP_UID`. It runs as `PODMAN_UID` (default `10002`, `PODMAN_GID` default `10002`), and
`app`/`agent` reach its socket through `APP_GID` instead of owning it:

```
/storage                 10002:10002  0700   graphroot, unreachable for app/agent
/run/podman              10002:10001  2770   setgid, so the socket inherits APP_GID
/run/podman/podman.sock  10002:10001  0660   app/agent connect through the group
```

`docker/podman-sidecar.Dockerfile` bakes the uid, directory ownership, `setgid` (`2770`) on `/run/podman`, and the
supplementary `APP_GID` group into the image (which Docker copies onto fresh `podman-storage` and `podman-sock`
volumes), while `docker/podman/entrypoint.sh` ensures `/run/podman/podman.sock` gets group `APP_GID` and mode `0660`
once `podman system service` binds it (since `podman system service` forces `0600` regardless of `umask`). Set
`PODMAN_UID` / `PODMAN_GID` in `.env` to move the sidecar to another uid — do not set them to `APP_UID`/`APP_GID`
(`10001`) or `10003` (`gateway`/`ca-init`), and remove `podman-storage` and `podman-sock` (`docker volume rm`) if
changing `PODMAN_UID`, `PODMAN_GID`, or `APP_GID` on an existing stack so Docker recreates them with the new IDs.

What this gains: `app` and `agent` are no longer the same user as the sidecar, so they cannot read or `ptrace` its
process. That process holds the API state and any registry credential used for a pull, and it previously ran as their
uid.

What it does not gain: an inner container started through the socket runs as root inside the sidecar's user
namespace, which maps to `PODMAN_UID`. It can still write the graphroot, for example with `-v /:/host`, because the
socket lets the caller choose mounts. The uid split separates the agent from the sidecar's process, not from what a
container it starts can reach. Only a filtering socket proxy, or no socket at all, closes that.

By default, the sidecar uses the committed `docker/podman/seccomp.json` profile (pinned to `moby/profiles`
`seccomp/v0.3.0`), keeping Docker's default seccomp allowlist while adding only the syscalls needed for rootless
nesting. Override `PODMAN_SECCOMP` if needed, or refresh the file with:

```bash
./docker/podman/make-seccomp.sh
```

Compared with Docker's default seccomp profile, `docker/podman/seccomp.json` adds one `SCMP_ACT_ALLOW` rule for 11
syscalls:

- **User namespaces and rootfs switching:** `unshare`, `setns`, `clone`, `chroot`, `pivot_root`
- **Mounting inside the child namespace:** `mount`, `umount2`, `open_tree`, `move_mount`, `mount_setattr`
- **Inner container hostname (`crun`):** `sethostname`

`clone3`, `setdomainname` and the `fsopen`/`fsconfig`/`fsmount`/`fspick` mount API are not needed: nested runs,
`podman build` and bind mounts work without them. Docker's default profile returns `ENOSYS` for `clone3`, so glibc
falls back to `clone`.

Everything else blocked by Docker's default profile (`bpf`, `kexec_load`, `perf_event_open`, `keyctl`, module loading,
reboot, etc.) stays blocked on the sidecar—unlike `seccomp=unconfined`. Allowing `unshare`/`clone` does
expose kernel user-namespace attack surface on the sidecar, and anyone with access to `podman.sock` controls flags
(including `--security-opt`) for inner containers, though inner containers remain unprivileged relative to the host.

The sidecar mounts `./workspace:/workspace` (not `pi-home`, `pi-data`, `pi-pocket-data`, `ca-private`, or
`secrets.env`). Because `podman` runs as `PODMAN_UID` (`10002`) with `APP_GID` (`10001`) as a supplementary
group, inner containers can read `0755`/`0644` files created by `app`/`agent`, while writing to `/workspace` requires
group-writable permissions (`0775`/`0664`), and files created by inner containers are owned by `10002` (or subordinate
UIDs `100000+` when running non-root inside the container).

### Nested containers without the sidecar (socket bind mount)

Every harness image (`app`, `agent`, `claude-code`) ships `podman-remote` with `podman` and `docker` symlinks, plus
the `/run/podman/podman.sock -> /run/docker.sock` symlink. In a Docker deployment the sidecar is the default way to
get nested containers, but any harness can instead talk to a socket you mount yourself, e.g. the host's Docker or
rootless Podman socket:

```yaml
services:
  claude-code:  # or app / agent
    environment:
      DOCKER_HOST: unix:///run/docker.sock
      CONTAINER_HOST: unix:///run/docker.sock
    volumes:
      - /var/run/docker.sock:/run/docker.sock      # rootful host Docker
      # - ${XDG_RUNTIME_DIR:-/run/user/1000}/podman/podman.sock:/run/podman/podman.sock  # rootless Podman
```

Notes:

- The harness runs as `APP_UID`; for a rootless socket, make the socket group-readable by `APP_GID`
  (`podman system service` sockets are `0660`), or the commands will be refused.
- Egress of inner containers is no longer filtered by the gateway: they inherit the harness's network namespace and
  leave through the host's network, and the MITM CA is not passed to them. Only use this for harnesses you trust
  with the full host socket. The sidecar exists precisely to keep both of those out of the sandbox.
- The sidecar and a bind-mounted socket are alternatives: with the sidecar off and no socket mounted, the
  `docker`/`podman` commands simply fail with a missing socket.

## Data and the workspace

Named volumes hold internal stack state, and `./workspace` (or `PI_WORKSPACE_DIR`) is bind-mounted into `/workspace`:

| Mount / Volume   | Mounted at                                             | Holds                                                                   |
| ---------------- | ------------------------------------------------------ | ----------------------------------------------------------------------- |
| `pi-home`        | `/home/user`                                           | `$HOME`: git config, SSH keys, package caches, and other per-user state |
| `pi-data`        | `/home/user/.pi`                                       | Pi's sign-ins, models, skills, sessions, and MCP config                 |
| `pi-pocket-data` | `/home/user/.pi-pocket`                                | Pi Pocket's `config.json`, `pocket.sqlite`, drop-ins, and themes        |
| `claude-home`    | `/home/user` (in `claude-code`)                        | Claude Code's `~/.claude`: config, OAuth credentials, and session state |
| `roam-home`      | `/home/user` (in `roam`)                               | Pi Roam config, data, vault, sessions, logs, cache, and plugin sources  |
| `pi-workspace`   | `/workspace`                                           | host bind mount to `${PI_WORKSPACE_DIR:-./workspace}`                   |
| `chrome-nssdb`   | `/home/user/.local/share/pki/nssdb`                    | Chrome's writable NSS certificate database                              |
| `ca-private`     | `/run/iron-proxy` (gateway)                            | CA signing key and certificate                                          |
| `ca-public`      | `/etc/ssl/certs` (`/etc/iron-proxy-certs` on `podman`) | public system roots and proxy CA; regenerated by `ca-init`              |
| `podman-storage` | `/storage` (in the `podman` service)                   | rootless Podman image layers and container storage                      |
| `podman-sock`    | `/run/podman` (optional sidecar)                       | shared Podman API socket directory (`podman`, `app`, `agent`)           |

## Container identities and bind mounts

`app`, `agent`, `claude-code`, `roam`, `chrome`, and `ca-init` define a non-root account named `user` with
`HOME=/home/user`. By default,
`app`, `agent`, `claude-code`, `roam`, and `chrome` share UID/GID `10001` (`APP_UID`/`APP_GID`), `gateway` and `ca-init` run
as UID/GID `10003`, and `ingress` runs as `nginx`. With the `podman` profile enabled, `podman` runs as UID/GID
`10002` (`PODMAN_UID`/`PODMAN_GID`) with `APP_GID` as a supplementary group. Chrome mounts `/workspace`
read-only so it can read workspace files created by `app` and `agent` without being able to modify them. All base
services drop capabilities, including the CA initializer.

These IDs and paths assume **fresh named volumes**. This configuration does not migrate named volumes created by an
older version. Back up anything needed and create new volumes before starting it; `docker compose down -v` deletes
all named volumes (including the CA), while leaving the host `./workspace` directory intact.

For a rootful Docker host, set `APP_UID` and `APP_GID` in `.env` to match your host user's UID/GID, rebuild `app`,
`agent`, `claude-code`, `roam`, and `chrome`, and ensure `./workspace` (`PI_WORKSPACE_DIR`) is writable by that identity. The build args
create the `user` account with those IDs; changing them later does not change ownership of existing named volumes.
Do not select UID or GID 0.

For rootless Podman, container IDs are user-namespace IDs, not normally the host IDs with the same numbers. For the
workspace bind mount, use an appropriate Podman user-namespace mapping such as `keep-id` or arrange host ACLs for
the mapped IDs. Containers sharing volumes must use compatible mappings: in particular, `app`, `agent`, and `chrome`
share `APP_UID`/`APP_GID`, and `gateway` and `ca-init` need compatible mappings for `ca-private`. On SELinux
systems, arrange appropriate labels for bind mounts too. Do not recursively change ownership or labels without
understanding the impact on host files.

`secrets.env` (copied from `secrets.example.env`) holds any secrets to be injected by the egress proxy.
Compose loads the file on the
host and passes the values into the `gateway` container environment; the gateway's secret transforms
read them with `type: env` sources. The file is never mounted, so its ownership and mode only matter
to the user who runs Compose — keep it mode 0600, no host UID mapping needed. The values are visible
in the gateway container's environment (`docker inspect gateway`, `/proc/<pid>/environ` inside that
container) and nowhere else. The file is excluded from Git and the root build context.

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
- **The sign-in link is in the logs.** `docker compose logs app` prints the owner's sign-in link, and
  `docker compose logs roam` prints Pi Roam's owner link. Keep them private, as you would on the host.
- **Pi Roam's public-host admission is not authentication.** Pi Roam admits requests only for allowed host names
  (`--public-host` / Public address), but anyone who reaches the port can reach its sign-in page. The owner link is
  single-use and lasts 10 minutes. Keep `:8799` private to the TLS proxy, LAN, or tunnel; the hop from the internal
  ingress to `roam` is clear text and carries sign-in tokens. `roam-home` is separate from `pi-home`/`pi-data` so
  Pi Roam's vault and sessions do not mix with other harnesses.

## Operations

```bash
docker compose up -d --build      # build images and initialize the CA before starting services
docker compose logs -f app        # watch, and read the sign-in link
docker compose ps                 # service status and gateway health
docker compose down               # stop; the volumes stay
docker compose down -v            # stop and delete the named volumes too (keeps ./workspace)
```

For Podman, add `-f docker-compose.podman.yml` to the commands above.

### Pi Roam (`roam` profile)

The `roam` profile is opt-in. It runs Pi Roam's server in the foreground; the shared `ingress` service proxies it
on `${PI_ROAM_PORT:-8799}` (plain HTTP). The ingress publishes both `:8787` and `:8799` whenever it runs; `:8799`
returns a gateway error while the `roam` profile is off. Put an external TLS reverse proxy (preserving the `Host` header and WebSocket
upgrades) or a private tunnel in front of it, or use Pi Roam's Radius remote access instead of exposing the port. Set
`PI_ROAM_PUBLIC_HOST` to the browser `Host` (including the port when the proxy is not on 443; Pi Roam rejects
`localhost` and `127.x` as public hosts). If it is empty, Pi Roam admits only local requests and the published
ingress refuses proxied host names; use `pi-roam login --radius` or set a public host. Then start and read the
owner sign-in link from the logs:

```bash
PI_ROAM_PUBLIC_HOST=roam.example.com docker compose --profile roam up -d --build
docker compose logs -f roam
docker compose exec roam pi-roam login --link    # fresh owner link
docker compose exec roam pi-roam login --radius  # Radius device sign-in and remote access
```

The owner link is single-use and valid for 10 minutes. Pi Roam's server treats proxied requests as HTTPS, so the
printed link uses `https://${PI_ROAM_PUBLIC_HOST}/...`; terminate TLS at the proxy or use Radius remote access. The
internal ingress itself does not terminate TLS. Pi Roam's data, vault, sessions, logs, cache, and plugin sources live
in the dedicated `roam-home` volume; `docker compose down -v` deletes it.

`ca-init` must complete and `gateway` must pass its healthcheck (`nslookup` + `/healthz` on Docker, `/healthz` on
Podman) before `app`, `chrome`, `agent`, or `roam` starts. The launcher prints the address it detects inside the container;
open the published one instead: `http://localhost:8787` on the host, or `http://<host>:8787` from the network.

To verify the container identities, CA isolation, secret readability, and workspace permissions against a running
stack, build the optional agent (and roam if used) and run:

```bash
docker compose --profile agent build agent
docker compose --profile roam build roam
sh tests/container-identities.sh
# For Podman:
COMPOSE_ENGINE=podman COMPOSE_FILE=docker-compose.podman.yml sh tests/container-identities.sh
```

To check that nothing in the sandbox reaches the host while its own services still work, run
`sh tests/host-isolation.sh` (add `COMPOSE_ENGINE=podman COMPOSE_FILE=docker-compose.podman.yml` for Podman). It
sweeps `172.28.0.0/24` and takes about 10 seconds; [`SANDBOX-TESTING.md`](SANDBOX-TESTING.md) records the wider
manual testing behind it.

To check service-name resolution, DNS interception, allowed GitHub HTTPS, and rejected HTTP(S) requests against a
running Docker stack (`docker-compose.yml`), run `sh tests/iron-proxy-dns.sh`. It starts the optional agent image and
needs access to GitHub.
For a host-side test without containers, set `IRON_PROXY_BIN` to the verified v0.65.0 release binary and run
`sh tests/iron-proxy-local.sh`; this checks the proxy config, DNS, and direct HTTPS/HTTP interception.

## Caveats

- The container runtime must permit the gateway's namespaced `net.ipv4.ip_unprivileged_port_start` sysctl.
- Iron-proxy is pinned to version `0.65.0` without an image digest; pin digests for `iron-proxy`, Chrome, and other
  third-party images (and `quay.io/podman/stable:latest` for the `podman` sidecar, which is on by default)
  for a fully reproducible deployment.
- The app image installs `git`, `ca-certificates`, `ripgrep`, `fd-find`, and `podman-remote` (with `podman` and
  `docker` symlinks) on a Debian base, so Pi's shell tools work. It does not install a browser: that is the `chrome`
  service.
- The app runs with `PI_OFFLINE=1` and `PI_TELEMETRY=0` — no version checks or telemetry.
- `chrome` is capped at 2 GB of memory, 1 GB of shared memory, and 256 processes. Lower `shm_size` only together
  with `--disable-dev-shm-usage`.
- Pi Roam is installed from npm at the version pinned by `PI_ROAM_VERSION` in `.env`; update it and rebuild `roam`.
  The image includes `podman-remote` for the optional sidecar in Docker deployments, and does not install a browser.
  Pi Roam's agents can run commands in the container and read `roam-home` and the shared `/workspace`.
