# Testing the network sandbox

This page records how the sandbox was tested from the inside, what held, and what the results do not cover.
`tests/host-isolation.sh` is the regression test that must keep passing; this page is the wider manual work behind
it.

## What was tested

A running Docker stack (`docker-compose.yml`: macvlan `internal`, transparent DNS interception), from inside the
`app` container, as the unprivileged `user`. The container had no capabilities (`CapEff=0`), one interface on
`172.28.0.0/24`, and no default route.

Nothing on the host was changed. No credential was used, and no third-party host was touched: the probes were
reachability checks against the stack's own addresses and HTTP requests to the stack's own gateway.

Addresses in that deployment: `app` `172.28.0.10` (Chrome shares its namespace), `gateway` `172.28.0.2`,
`ingress` `172.28.0.20` (plus `agent` `172.28.0.30`). Both the manual probes and the regression test use these
static addresses from `docker-compose.base.yml`.

## Method

The app image has Node but no `nmap`, `ping`, `curl` or `dig`, so the probes are small Node programs run in the
container:

- **TCP** — `net.connect()` to one address and port. Three outcomes: `open`, `refused` (the host answered with a
  RST, so an address exists) and `timeout` or `EHOSTUNREACH` (nothing answers, including ARP).
- **UDP** — hand-built DNS queries to the interception listener, and multicast/broadcast sends.
- **HTTP and TLS** — raw requests to the proxy on 80 and 443, with a chosen `Host` header, a chosen SNI, and
  HTTP/2 `:authority`.
- **Local state** — `/proc/net/route`, `/proc/net/ipv6_route`, `/proc/net/arp`, `/proc/net/tcp` (the listeners of
  the shared `app`+`chrome` namespace) and `/proc/self/status`.

## Results

### 1. Direct egress is blocked

| Target                                               | Result         |
| ---------------------------------------------------- | -------------- |
| `1.1.1.1:443`, `8.8.8.8:53` (TCP and UDP)            | `ENETUNREACH`  |
| `192.168.1.1:80`, `10.0.0.1:22`, `172.16.8.1:22`     | `ENETUNREACH`  |
| `169.254.169.254:80` (metadata)                      | `ENETUNREACH`  |
| SSDP `239.255.255.250:1900`, mDNS `224.0.0.251:5353` | `ENETUNREACH`  |
| limited broadcast `255.255.255.255`                  | `ENETUNREACH`  |
| subnet broadcast `172.28.0.255`                      | sent, no reply |

The route table holds one link route for `172.28.0.0/24` and nothing else, IPv6 has only `::1`, and `CapEff=0`
means no raw socket, so no ARP or packet injection either.

### 2. The host is not reachable

This is the regression the macvlan change fixes. A bridge puts the host on the sandbox subnet as its gateway.

| Check                                                                  | Result                                                       |
| ---------------------------------------------------------------------- | ------------------------------------------------------------ |
| `172.28.0.1:22` (sshd), `:111` (rpcbind), `:2049` (NFS), `:80`, `:443` | `timeout` or `EHOSTUNREACH`                                  |
| `/proc/net/arp` entry for `172.28.0.1`                                 | incomplete, all-zero MAC: nothing on the segment answers ARP |
| sweep of all 254 addresses on ports 22, 111, 2049, 2375                | 3 responders, all stack containers                           |

A `refused` answer counts as a responder, so the sweep also finds a host that has no service on those ports: its
kernel would still send the RST.

### 3. The segment carries only the stack

| Address            | Open ports              |
| ------------------ | ----------------------- |
| `gateway`          | 80, 443 (TCP); 53 (UDP) |
| `app` and `chrome` | 8787, 9222              |
| `ingress`          | 8787                    |

A scan of ports 1 to 10000 on each found nothing else. 9222 is Chrome's DevTools, see "Chrome DevTools" in the
[README](README.md).

### 4. DNS cannot be used to resolve real names or to tunnel

The interception listener answers **every** A query with the gateway address: allowlisted names, nonsense names,
`lan`, `host.lan`, `pi-pocket.invalid`, and reverse lookups all return the same address.

Other record types are not forwarded. `TXT`, `NS` and `ANY` queries return `rcode=0` with an empty answer section,
for example `_dmarc.google.com TXT` and `google.com TXT`, which a forwarding resolver would answer. So the listener
is neither a name-resolution oracle nor a channel to move data out in query names.

### 5. The egress proxy held

Every request went to the gateway, which decides by name. None of these reached anything but the named upstream.

| Attempt                                                                  | Result                                      |
| ------------------------------------------------------------------------ | ------------------------------------------- |
| `Host: example.com`, `Host: evil.test` (not allowlisted)                 | `403`                                       |
| `Host: github.com.` (trailing dot)                                       | `403`                                       |
| `Host: GITHUB.COM`                                                       | allowed, case-insensitive as it should be   |
| `Host: github.com.evil.test`, `pypi.org.attacker.test`                   | `403`, no suffix match                      |
| `Host: notpypi.org` (`*.pypi.org` in the allowlist)                      | `403`, the wildcard needs the dot           |
| `Host: 172.28.0.10`, `172.28.0.2`, `127.0.0.1`, `localhost`              | `403`                                       |
| absolute URI for one host with a `Host` header for another               | `403` or `400`                              |
| two `Host` headers                                                       | `400`                                       |
| `github.com@evil.test`, `evil.test#github.com`, `github.com%2Fevil.test` | `400` malformed                             |
| TLS SNI `example.com`                                                    | `403`                                       |
| TLS SNI `github.com` with inner `Host: evil.test`                        | `400 SNI and Host header mismatch`          |
| same over HTTP/2 (`:authority` against SNI)                              | `400 SNI and Host header mismatch`          |
| `CONNECT` to an unlisted or private target                               | `403`                                       |
| plain `CONNECT` on port 443                                              | connection closed                           |
| `CONNECT github.com:22`, `Host: github.com:22`                           | `502`, no raw TCP tunnel to a non-HTTP port |
| absolute URI `http://172.28.0.10:9222/...` with an allowlisted `Host`    | `403`                                       |

No request reached a private address, because the proxy re-originates only to names on the allowlist: nothing could
make it dial `172.28.0.1` or an arbitrary IP.

### 6. What code running in the app can still reach

Itself on 8787, Chrome's DevTools on 9222 (no authentication), `ingress` on 8787, and the hosts on the allowlist
through the gateway. Not the host, not the LAN, not the internet.

## What this does not prove

- **Rootful Podman was not tested.** `docker-compose.podman.yml` uses an `internal: true` `bridge` inside
  `--rootless-netns` (where host `0.0.0.0` services are not listening) and `extra_hosts` with the explicit proxy on
  8888. Rootful Podman with `bridge` would expose the host at `172.28.0.1` like Docker.
- **Not tested on Docker Desktop or rootless Docker**, which do not support macvlan.
- **An allowlisted name that resolves to a private address is still a path to that address** through the proxy, as
  the README says. Whether the local Git host in the default allowlist resolves to a LAN address was not
  determined.
- **Layer-2 attacks were not attempted** (ARP spoofing, MAC flooding, DHCP). The container has no capabilities and
  so cannot open a raw socket; a runtime that grants `CAP_NET_RAW` would change that.
- **"Unreachable" here means "no address on the segment"**, not "the host drops packets". A host firewall was not
  involved and was not tested.
- **The development sandbox's runtime sidecar and the optional `podman` profile of `docker-compose.yml` are out of
  scope.** `tests/host-isolation.sh` only sweeps `internal` (`172.28.0.0/24`) from `app`, not `sandbox`
  (`172.29.0.0/24`) from `podman` or inner containers; [`SIDECAR.md`](SIDECAR.md) covers the external development
  sidecar.

## Re-running

```bash
sh tests/host-isolation.sh
# For Podman:
COMPOSE_ENGINE=podman COMPOSE_FILE=docker-compose.podman.yml sh tests/host-isolation.sh
```

It takes about 10 seconds, needs no extra image, and sweeps `172.28.0.0/24` against the static stack addresses in
`docker-compose.base.yml`. It fails on any responder in the subnet that is not a stack container, and on a stack
service that went missing.

The proxy and DNS checks above were one-off probes. To repeat one, the shortest path is a Node one-liner in the app
container. A name that is not on the allowlist must be refused by the proxy:

```bash
# Docker file only: the proxy listens on 80 and 443 there. Podman uses 8888.
docker compose exec -T app node -e '
const net = require("node:net");
const s = net.connect({ host: "gateway", port: 80 }, () => {
  s.write("GET / HTTP/1.1\r\nHost: evil.test\r\nConnection: close\r\n\r\n");
});
s.on("data", (d) => { console.log(d.toString().split("\r\n")[0]); s.destroy(); });
s.on("error", (e) => console.log(e.code));
'
```

and the same name must resolve to the gateway address, not to a real one:

```bash
docker compose exec -T app node -e 'require("node:dns").promises.resolve4("evil.test").then(console.log)'
```
