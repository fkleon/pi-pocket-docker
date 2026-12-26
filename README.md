# Pi Pocket Docker

Docker (rootful) and Podman (rootless) deployment for Pi Pocket, Pi Agent, Claude Code, and Pi Roam.

## Requirements

- **Docker Engine 29 or newer** (alternatively Podman 6 or newer).
- **Docker Compose v5** (alternatively Podman Compose 1.6).
- About 3 GB of memory for the default stack, most of it for the browser, plus up to 2 GB more while the
  Podman sidecar (enabled by default) runs nested containers.

See [docker/README.md](docker/README.md) for network layout, allowlist configuration, persistent volumes, and operations.

## Quick start

1. **Clone the repository** with submodules:

   ```sh
   git clone --recurse-submodules https://gitlab.wgtn.cat-it.co.nz/frederikl/pi-pocket-docker.git
   cd pi-pocket-docker
   ```

2. **Edit `.env`** with your UID and GID:

   ```sh
   vim .env
   ```

3. **Create `secrets.env`**:

   You can also add git author information in here which is shared into
   the sandbox.

   ```sh
   cp secrets.example.env secrets.env
   vim secrets.env
   ```

4. **Build and start the stack:**

   ```sh
   docker compose up -d --build
   ```

## Harness configurations

The sandbox offers multiple harness configurations and tools that can be
combined, selected with Compose profiles in `.env` (`COMPOSE_PROFILES`)
or the `--profile` flag:

| Name                 | Default | Profile  | What runs   | Interface |
| -------------------- | ------- | -------- | ----------- | --------- |
| **Mouse fender**     | Yes     | `pocket` | Pi Pocket   | web UI    |
| **CLI ninja**        | No      | `agent`  | Pi Agent    | TUI       |
| **Just get it done** | No      | `claude` | Claude Code | TUI       |
| **Pi Roam**          | No      | `roam`   | Pi Roam     | web UI    |

The following development tools are available:

| Name           | Default | Profile  | What runs               |
| -------------- | ------- | -------- | ----------------------- |
| **Containers** | Yes     | `podman` | Rootless Podman sidecar |


* Pi Pocket (web UI): open the sign-in link from the logs:

  ```sh
  docker compose up -d --build
  docker compose logs -f app
  ```

* Pi Agent (TUI):

  ```sh
  docker compose run --rm agent
  ```

* Claude Code (TUI): authenticate on first run; the CLI handles claude.ai subscription
  OAuth itself, so no Anthropic API keys are injected into the sandbox. Credentials
  persist in the `claude-home` volume.

  ```sh
  docker compose run --rm claude-code
  ```

* Pi Roam (web UI): opt in with the `roam` profile. Put an external TLS proxy
  in front of the published `:8799` ingress (or use Radius remote access),
  set `PI_ROAM_PUBLIC_HOST` to the proxy host, and read the owner sign-in link
  from the logs. State persists in the dedicated `roam-home` volume.

  ```sh
  docker compose --profile roam up -d --build
  docker compose logs -f roam
  ```

All harnesses run in the same isolated sandbox (egress only through the `gateway` allowlist),
share the `pi-workspace` volume as `/workspace`, and can all use nested containers via the
`podman` profile (Docker deployment only).

## Alternative deployment options

1. **Docker deployment** (using transparent DNS interception):

   Use the `docker-compose.yml` file:

   ```sh
   docker compose up -d --build
   ```

   In the Docker deployment, any harness can run nested containers
   on via an unprivileged Podman sidecar. The repository's `.env` enables the
   `podman` profile by default. You need to explicitly disable this if not
   needed.

2. **Podman deployment** (using explicit HTTP proxy):

   Use the `docker-compose.podman.yml` file:

   ```sh
   docker compose -f docker-compose.podman.yml up -d --build
   ```

   In the Podman deployment, nested containers are not available.
