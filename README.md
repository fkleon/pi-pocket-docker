# Pi Pocket Docker

Docker (rootful) and Podman (rootless) deployment for Pi Pocket and Pi Agent.

## Requirements

- **Docker Engine 29 or newer** (alternatively Podman 6 or newer).
- **Docker Compose v5** (alternatively Podman Compose 1.6).
- About 3 GB of memory for the default stack, most of it for the browser.

See [docker/README.md](docker/README.md) for network layout, allowlist configuration, persistent volumes, and operations.

## Quick start

1. **Clone the repository** with submodules:

   ```sh
   git clone --recurse-submodules https://gitlab.wgtn.cat-it.co.nz/frederikl/pi-pocket-docker.git
   cd pi-pocket-docker
   ```

2. **Set your UID and GID in `.env`**:

   ```sh
   vim .env
   ```

2. **Create the `proxy-secrets.json` file**:

   ```sh
   cp proxy-secrets.example.json proxy-secrets.json
   ```

3. **Build and start the stack:**

   ```sh
   docker compose up -d --build
   ```

## Interfaces

This tool comes with two primary interfaces:

* A web-based interface based on [Pi Pocket](https://github.com/TannerMidd/pi-pocket).

  To access the web interface, open the sign-in link from the logs:

  ```sh
  docker compose logs -f app
  ```

* A TUI-based interface based on [Pi Agent](https://github.com/earendil-works/pi).

  To access the CLI interface, start an agent session:

  ```sh
  docker compose run --rm agent
  ```

* To allow `app` and `agent` to run nested containers on rootful Docker via an
  unprivileged Podman sidecar, start the stack with the `podman` profile:

  ```sh
  docker compose --profile podman up -d --build
  ```

## Alternative deployment options

1. **Docker deployment** (using transparent DNS interception):

   Use the `docker-compose.yml` file:

   ```sh
   docker compose up --build
   ```

2. **Podman deployment** (using explicit HTTP proxy):

   Use the `docker-compose.podman.yml` file:

   ```sh
   docker compose -f docker-compose.podman.yml up --build
   ```
