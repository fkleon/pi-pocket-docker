# Pi Pocket Docker

Docker (rootful) and Podman (rootless) deployment for Pi Pocket and Pi Agent.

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

3. **Create the `proxy-secrets.json` file**:

   You can also add git author information in here which is shared into
   the sandbox.

   ```sh
   cp proxy-secrets.example.json proxy-secrets.json
   vim proxy-secrets.json
   ```

4. **Build and start the stack:**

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

## Alternative deployment options

1. **Docker deployment** (using transparent DNS interception):

   Use the `docker-compose.yml` file:

   ```sh
   docker compose up --build
   ```

   In the Docker deployment, `app` and `agent` can run nested containers
   on via an unprivileged Podman sidecar. The repository's `.env` enables the
   `podman` profile by default. You need to explicitly disable this if not
   needed.

2. **Podman deployment** (using explicit HTTP proxy):

   Use the `docker-compose.podman.yml` file:

   ```sh
   docker compose -f docker-compose.podman.yml up --build
   ```

   In the Podman deployment, nested containers are not available.
