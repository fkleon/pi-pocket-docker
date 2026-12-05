# SmolVM investigation handoff

## Scope and source snapshot

This note summarizes the SmolVM networking/orchestration investigation for `pi-pocket-docker`.
The SmolVM repository is checked out at `/workspace/smolvm-source`, commit
`143b632fc193857ccd9db8494c2aae4383cb0d3e`.

This was a source review. `cargo test -p smolvm-network switch::tests` could not run because
`cargo` is not installed in the workspace.

## Docker Engine / Compose findings

- `smolvm engine` exposes a Docker-compatible API. Docker Compose can target it, but each Docker
  workload becomes a SmolVM machine.
- SmolVM Engine supports user-defined `bridge` networks, Compose service-name DNS,
  `network_mode: service:<name>`, and health-based `depends_on`.
- It rejects network drivers other than `bridge`. Both Pi Pocket Compose definitions use
  `internal.driver: macvlan`, so they do not work unchanged.
- SmolVM Engine accepts custom IPv4 subnets and requested static IPv4 addresses. The project's
  `172.28.0.0/24` subnet and pinned service IPs appear compatible after changing the driver.
- `internal: true` gets a deny-all outbound policy when **all** of a workload's networks are
  internal. Peer traffic on a shared network still flows through SmolVM's container switch.
- Host gateway names are implemented, but actual host access is subject to the workload's egress
  policy. Correction to an earlier conversational answer: the names do not guarantee that every
  workload can connect to the host.
- The Pi Pocket `gateway` also joins `edge`, and `ingress` joins `frontend`. Those services are not
  internal-only, so do not assume the internal network setting isolates them from host or outbound
  access.
- SmolVM Engine does not expose a per-service hostname/CIDR egress allowlist through the Docker
  create model. `internal: true` is a coarse no-egress choice. Engine-wide egress-floor settings
  are not per-service allowlists. Native `smolvm machine` and Smolfiles have egress controls.
- Builds use Buildx; SmolVM Engine does not embed a builder. See `docs/docker-engine.md` for the
  documented `docker-container` Buildx path.

## Native SmolVM named networks

- Plain SmolVM supports `smolvm machine create --network NAME` for inter-VM connectivity.
- Members connect by IP, not service name. Their `100.96.x.x` addresses are leased at start and
  can change after restart.
- `--network` implies outbound networking. Native named networks have no documented equivalent
  of Docker's `internal: true`. Egress allowlists can limit external destinations while retaining
  network-member access, but this is not a zero-egress switch.
- A machine has one native `network_name` field. A single shared network therefore gives all
  members lateral connectivity; it cannot represent the Pi Pocket Compose layout's multiple
  network attachments and segmentation.
- A Smolfile describes one machine. Named-network membership is a CLI option, not a Smolfile
  service/stack declaration. SmolVM currently has no native multi-machine stack manifest.

A single `Smolstack.toml` plus a small orchestrator could define services inline and call the
SmolVM API/CLI. It would need to handle dependency health, dynamic IP discovery, and lifecycle.
That would be a custom layer, not a current SmolVM config format. Faithfully preserving Pi Pocket's
network boundaries needs more runtime support: multiple network attachments per machine, a
no-egress/internal network mode that still permits peers, and service discovery.

## Unix sockets, ports, and DoH

- SmolVM provides `--expose-socket GUEST[:HOST]` and `--mount-socket HOST:GUEST`. Together, they
  can connect two machines through a host-side Unix socket and vsock. This is host-mediated, not a
  direct VM-to-VM Unix socket. The flags are CLI-only in the checked-out source.
- The published-socket implementation uses Unix **stream** sockets. `socat` can adapt a TCP stream
  to that bridge. Example: service VM listens on TCP `127.0.0.1:8080`; in that VM run
  `socat UNIX-LISTEN:/run/api.sock,fork TCP:127.0.0.1:8080`. Expose `/run/api.sock`, mount it in the
  client VM, then run there:
  `socat TCP-LISTEN:18080,bind=127.0.0.1,reuseaddr,fork UNIX-CONNECT:/run/api.sock`.
  Client processes use `127.0.0.1:18080`. This is a byte-stream relay and does not preserve the
  original client IP.
- The SmolVM socket bridge does not carry native UDP datagrams. Use native networking/UDP port
  forwarding or implement a datagram-aware tunnel.
- DNS-over-HTTPS (DoH) over HTTPS/TCP can traverse a stream bridge. HTTP/3/QUIC uses UDP and cannot
  use this bridge. Standard system DNS clients still need a DoH-capable client or a local stub.
- Pi Pocket's `docker/iron-proxy.yaml` configures DNS on UDP port 53 and HTTP/S proxy listeners;
  it does not configure a DoH endpoint. The current transparent-DNS mode returns the gateway
  address for external A queries. Public DoH would return real addresses and change that routing
  behavior; do not assume it preserves the proxy allowlist.
- To retain current policy with DoH, a possible design is a DoH front end on the gateway that
  forwards requests to the existing DNS listener, plus a local DNS-to-DoH stub in each client.
  This requires new components/configuration. For HTTP(S) only, the repo already has an explicit
  proxy variant in `docker-compose.podman.yml`; that is not DoH and does not replace general DNS.

## Useful source files

- SmolVM Engine behavior: `/workspace/smolvm-source/docs/docker-engine.md`
- Engine network driver/IPAM: `/workspace/smolvm-source/src/engine/network.rs`
- Internal-network egress policy: `/workspace/smolvm-source/src/engine/containers.rs`
- Inter-machine switch/isolation: `/workspace/smolvm-source/crates/smolvm-network/src/switch.rs`
- Egress floors: `/workspace/smolvm-source/crates/smolvm-network/src/egress.rs`
- Native named networks: `/workspace/smolvm-source/docs/named-networks.md`
- Published socket design: `/workspace/smolvm-source/docs/security-model.md` and
  `/workspace/smolvm-source/crates/smolvm-agent/src/publish_socket.rs`
- Pi Pocket network intent: `/workspace/pi-pocket-docker/docker-compose.yml`,
  `/workspace/pi-pocket-docker/docker-compose.base.yml`,
  `/workspace/pi-pocket-docker/docker/README.md`, and
  `/workspace/pi-pocket-docker/docker/iron-proxy.yaml`
