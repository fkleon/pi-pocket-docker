# The runtime sidecar

This file documents the **development sandbox** sidecar, not the default Compose stack. Nothing in
`docker-compose.yml`, `docker-compose.podman.yml`, or `docker-compose.base.yml` exposes a running container
runtime socket by default. (For the optional Compose sidecar on rootful Docker that applies the
`macvlan` + separate-UID pattern below, see the `podman` profile of [`docker-compose.yml`](../docker-compose.yml)
and [the Podman sidecar section of the README](README.md#podman-sidecar-running-containers-from-app--agent).)
The development sandbox sidecar exists so Pi can build and test the stack while it works on it.

## What it is

A separate container running rootless Podman 6.2.1. It publishes a socket that is bind-mounted into
the app container:

```
apps/docker             /run/podman  zfs rw
srw------- 1 user user  /run/podman/podman.sock
```

The socket arrives over the **filesystem**, so the sidecar needs no network to serve it.

## The problem

Rootless Podman uses **pasta** (`rootlessNetworkCmd: pasta`). pasta does not give a container its own
isolated island: it translates the container's traffic into the sidecar's network namespace. A
container started through the socket reports the sidecar's own address and the sidecar's own routes:

```
container ip : 172.16.8.3          <- the sidecar's address, not a private one
routes       : 172.16.8.0/24 link  <- the sidecar's route table, nothing else
```

So the container **inherits everything the sidecar can reach**. The sidecar sits on a bridge whose
gateway, `172.16.8.1`, is the host itself. Host services bound to `0.0.0.0` answer there:

```
172.16.8.1:22 OPEN    172.16.8.1:111 OPEN    172.16.8.1:2049 OPEN
banner: SSH-2.0-OpenSSH_9.2p1 Debian-2+deb12u5   (same as the host)
```

This is the **same defect as the `172.28.0.1` finding**, on a second bridge. It is not a route to
the internet: there is no default route, so no internet and no LAN beyond that `/24`. The reach is
the host.

## Why the obvious fixes do not work

| Attempt                                   | Why it fails                                                                 |
| ----------------------------------------- | ---------------------------------------------------------------------------- |
| `--network=none` per container            | Works, but the agent owns the socket and picks the flags. Nothing forces it. |
| `internal: true` on the sidecar's network | Keeps the host address. That is the bug.                                     |
| `DOCKER-USER` firewall rules              | Only see forwarded traffic. Packets to the host traverse `INPUT`.            |
| `network_mode: none` on the sidecar       | Correct, but the sidecar could no longer pull images.                        |

## The fix

The sidecar needs egress **for image pulls**, and it must not have a host address. Give it its own
macvlan segment with no uplink, and one relay that owns the only real uplink:

```yaml
networks:
  # macvlan with no `parent`: Docker creates a dummy link, so the host has no
  # address on this segment and nothing in it can reach the host.
  sidecar:
    driver: macvlan
    internal: true
    ipam:
      config:
        - subnet: 172.17.0.0/24
  # An ordinary bridge. Only the relay uses it.
  registry-egress:

services:
  sidecar:
    networks: [sidecar]
    # Pulls go through the relay, see registries.conf below.

  registry-relay:
    image: registry:2
    environment:
      REGISTRY_PROXY_REMOTEURL: https://registry-1.docker.io
    networks: [sidecar, registry-egress]
```

Point the sidecar's pulls at the relay, in `~/.config/containers/registries.conf`:

```toml
[[registry]]
location = "docker.io"

[[registry.mirror]]
location = "registry-relay:5000"
```

The relay is the only member of the sidecar segment that can reach the internet, so pulls still
work and the egress path is a single, inspectable container — the same shape as `gateway` in the
main stack.

### The simple alternative

If the relay is too much machinery, put the sidecar on **macvlan over the LAN interface**. Pulls
work, and macvlan blocks the host from the children by design. The cost is real: the sidecar and
everything it starts sit on the physical network with unproxied internet access, so the egress
allowlist no longer applies to them. Accept that only if the sidecar is trusted.

## Close the image-store tampering too

The socket and the graphroot are both owned by the agent's uid, so the agent can rewrite image
layers:

```
srw------- 1 user user   /run/podman/podman.sock
drwxr-xr-x 9 root root   /storage/graph     (root = 568 through the uid map)
```

Run the sidecar as a **different uid**, make the socket group-readable (`srw-rw----`), and keep the
graphroot owned by the sidecar's uid. The agent can then connect without owning the store.

## Verify

```bash
# Must fail after the change.
docker run --rm alpine:latest sh -c 'nc -z -w2 172.16.8.1 22' && echo "STILL OPEN" || echo "isolated"

# Must still succeed, or pulls are broken.
docker pull alpine:latest
```

Check the new segment too: `172.16.8.0/24` may hold other members worth knowing about. Only `.1` was
tested here, because sweeping it would mean scanning the owner's LAN.

## Still open

- The socket lets the agent run arbitrary compute and read the sidecar's root read-only, even with
  no network. A filtering socket proxy (allow `create`/`start`, deny `network`/`mount`) is the next
  step.
- The host key of `172.16.8.1` was not compared with the host's, because no SSH client exists on that
  segment. Same banner and same three open ports is strong evidence, not proof.
