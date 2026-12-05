# SmolVM Engine nested-Docker PoC

This is a Compose overlay for the Pi Pocket explicit-proxy stack. It adds a
`docker:dind` sidecar. SmolVM Engine runs that Compose service as a SmolVM
machine; Docker containers created by its `dockerd` share the sidecar VM's
Linux kernel. The nested Docker API is not the outer SmolVM Engine socket.

## Start the PoC

Use `docker-compose.podman.yml` as the base. This avoids the root Compose
file's transparent-DNS override. The overlay changes `internal` from
unsupported `macvlan` to an internal `bridge` network. It also disables Iron
Proxy's DNS listener and moves its unused transparent HTTP/S listeners to high
ports. SmolVM Engine does not apply the base file's
`net.ipv4.ip_unprivileged_port_start` sysctl; the proxy runs as UID 10003 and
cannot bind ports 53, 80, or 443. Clients use the explicit proxy at
`gateway:8888`.

```sh
cd /workspace/pi-pocket-docker/smolvm-poc
smolvm engine

BASE=../docker-compose.podman.yml
POC=docker-compose.yml
PROJECT=..

docker --context smol compose --project-directory "$PROJECT" -f "$BASE" -f "$POC" config
```

Preload the two test images into the SmolVM Engine, then build the Pi images
and create the sidecar without starting it:

```sh
docker --context smol pull docker:dind
docker --context smol pull docker:cli

docker --context smol compose --project-directory "$PROJECT" -f "$BASE" -f "$POC" \
  --profile dind-poc build app chrome agent

docker --context smol compose --project-directory "$PROJECT" -f "$BASE" -f "$POC" \
  --profile dind-poc create dind
```

Apply an egress allowlist to the stopped DIND machine before its first start.
The Engine names the machine `docker-` plus the first 12 characters of the
Docker container ID:

```sh
cid=$(docker --context smol compose --project-directory "$PROJECT" -f "$BASE" -f "$POC" \
  --profile dind-poc ps -aq dind)
id=$(docker --context smol inspect --format '{{.Id}}' "$cid")
vm="docker-$(printf '%.12s' "$id")"

smolvm machine update --name "$vm" --reset-allow-list \
  --allow-host registry-1.docker.io \
  --allow-host auth.docker.io \
  --allow-host production.cloudflare.docker.com \
  --allow-host production.cloudfront.docker.com
```

Treat that list as a starting point. Add only registry/CDN hosts observed in
the test's egress-denial logs. The list is a native SmolVM allowlist on the
DIND machine. It permits direct connections to those approved hosts; it does
not force those requests through Iron Proxy.

Then start the stack and run the nested-client probe:

```sh
docker --context smol compose --project-directory "$PROJECT" -f "$BASE" -f "$POC" \
  --profile dind-poc up -d ca-init gateway chrome app ingress dind

docker --context smol compose --project-directory "$PROJECT" -f "$BASE" -f "$POC" \
  --profile dind-poc run --rm docker-client
```

The `docker-client` probe is a separate SmolVM workload on the same internal
network. It calls the DIND API over TLS, then starts a nested Alpine container.
It does not mount `/var/run/docker.sock`, which would grant access to the
**outer** SmolVM Engine. The nested child runs in the DIND VM, not in the
client VM.

The earlier `network_mode: service:app` client attempt failed before reaching
DIND: SmolVM could not find the `docker:cli` image layer inside the app VM. The
current overlay gives the client its own VM, avoiding that shared-machine image
preparation path. If the error repeats, preload the client image into the
SmolVM Engine and inspect its image/layer state; it is still an image-storage
failure, not a DIND API failure.

Run the existing one-shot Agent test separately:

```sh
docker --context smol compose --project-directory "$PROJECT" -f "$BASE" -f "$POC" \
  --profile agent run --build --rm agent
```

The Pi Agent image does not include the Docker CLI. The `docker-client` probe
proves the nested API path from a separate workload VM on the same internal
network. It does not prove a Docker command inside the Pi Agent process. The
Agent can use the API after it has a Docker client or SDK.

## Security and test gates

- Keep DIND on `internal` only. Do not publish port `2376` to the host. The
  TLS client certificate grants full control of the nested daemon, so keep
  this test service and volume limited to trusted clients.
- DIND's native allowlist controls the nested Docker daemon and its child
  containers at the outer VM network boundary. `block_private` is not set by
  this Compose Engine path. For a strict host/private-address floor, configure
  `SMOLVM_EGRESS_FLOOR=strict` in the actual Engine service environment, or
  apply an equivalent host-side policy. The socket-activated Engine does not
  forward every `SMOLVM_*` variable by default; a shell export alone may not
  reach its VMM subprocesses.
- **DNS:** the overlay disables Iron Proxy's DNS listener to avoid its
  privileged-port bind failure. This does not disable SmolVM's per-machine DNS
  forwarder. For internal-only Engine machines, CIDR egress denial does not
  itself stop unknown DNS names from being forwarded upstream. This PoC
  documents that gap rather than patching SmolVM. Do not treat it as a
  no-DNS-egress test.
- **Nested storage is a gate.** SmolVM's Docker-in-machine guide requires
  `/var/lib/docker` and `/var/lib/containerd` on the guest's ext4 disk for
  `overlay2`. Engine named volumes are host-backed shares; this Compose API
  path does not request guest-only disk volumes. In the first run, DIND pulled
  Alpine, then `docker run` failed when containerd mounted its overlay snapshot
  (`upperdir` and `workdir` under `/var/lib/docker/...`, `invalid argument`).
  Check `docker info` and the filesystem used by `/var/lib/docker`. A VFS-backed
  test may work, but verify the actual containerd snapshotter. The durable fix
  is guest-disk-volume support in the Engine or running DIND as a native
  SmolVM machine with `/var/lib/docker` and `/var/lib/containerd` on its ext4 disk.
- SmolVM Engine does not enable its `--unprivileged` workload profile for
  Docker-created containers. DIND needs root and broad guest capabilities;
  the outer SmolVM VM is its isolation boundary. Do not add host paths or the
  outer Engine socket to the DIND service.
- Host-backed workspace binds are explicit in this overlay. The base file's
  `pi-workspace` local-volume `driver_opts` are not implemented as a bind by
  SmolVM Engine.

This is a source-informed PoC, not a security certification. Validate it on the
target Linux host before using real credentials or an untrusted Agent.
