# Sandbox Environment

Guidance for agents working in this workspace. The stack isolates all egress
through an allowlisted MITM proxy, and `docker`/`podman` here are remote
clients of a podman sidecar — most things "don't work" by design, not by bug.

## Egress

- **All outbound traffic goes through the egress proxy.** `HTTP_PROXY` /
  `HTTPS_PROXY` / `NO_PROXY` are preconfigured; most tools work as-is for
  allowlisted hosts. A failure to reach a host usually means it is not on the
  allowlist, not a DNS or firewall problem. The allowlist is maintained by the
  operator outside the sandbox: assume an allowlist miss and ask for a host to
  be added rather than working around it.
- **Secrets are injected at the proxy.** The proxy adds authentication headers
  for certain hosts (registry tokens, GitLab credentials) using host-side
  secrets that are not visible from here. Requests therefore *appear
  unauthenticated from here but arrive authenticated downstream*: don't add
  your own auth headers for covered hosts, and don't be surprised when an
  endpoint that 401s outside this sandbox works in here.
- **HTTPS is intercepted by the proxy.** The proxy CA is in the trust store
  here at `/etc/ssl/certs/iron-proxy.pem`, and the combined   system + proxy
  bundle is `/etc/ssl/certs/ca-certificates.crt`. Common tools are preconfigured
  via environment variables to point at them. Anything that ignores the standard
  store needs the bundle explicitly (next section).

## Running dev tools

- **Prefer worktrees over clean checkouts.** For repositories already in the
  workspace, add a `git worktree` to the existing clone instead of making a
  fresh checkout: it reuses the shared object store and remote configuration,
  and leaves the primary checkout alone.
- **Prefer throwaway containers over installing tooling into the agent
  environment.** Keep the agent image clean: run one-off toolchains with
  `docker run --rm` instead of `pip install`/`apt`-ing into the agent.
- **Expose the MITM CA to containers that do network access.** Inner
  containers do not inherit the proxy CA, so HTTPS workloads fail certificate
  verification until you mount it — especially images that bundle their own
  trust store (Go, Java, Rust). Mount sources resolve on the sidecar, which
  carries the same trust store at `/etc/iron-proxy-certs` (combined system +
  proxy bundle `ca-certificates.crt`, proxy CA `iron-proxy.pem`), so bind
  mount it directly — no copying needed:

  ```sh
  docker run --rm \
    -v "$PWD":/src -w /src \
    -v /etc/iron-proxy-certs/ca-certificates.crt:/etc/ssl/certs/ca-certificates.crt:ro \
    golang:1.27.3 go test ./...
  ```

  If the workload's store is not at the default path, mount the bundle where
  it expects one and/or forward the trust-store env vars with `-e` — the same
  names set in this sandbox, e.g.
  `-e CURL_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt`.
  Note Go/Java/Rust runtime bundles are files *inside the image*, so the mount
  (or an image-specific var like `-e SSL_CERT_FILE=...`) is still required;
  env vars alone only help tools that read them at all.
- **Only the workspace is shared.** Inner containers see `/workspace` and
  nothing else from this environment — not your home directory, Pi's data, or
  host secrets — so pass what a workload needs through the workspace. Mount
  sources resolve on the sidecar, which shares that same `/workspace` (plus
  its own storage and socket), not your filesystem: `-v "$PWD":/src` works
  only because both sides see the workspace at the same path, and a `-v`
  source anywhere else refers to the sidecar, not to a file here.
- **Inner `root` is not your uid.** Files a container writes to the workspace
  are owned by the sidecar's uid (or a subordinate uid), so keep shared paths
  group-writable (`0775`/`0664`) if you need to write them back.
- **No lateral reach.** Inner containers cannot reach `app`, `chrome`,
  `ingress`, or host services, and ports published with `-p` are unreachable
  from here; everything egresses through the proxy.
- **Resource limits are shared.** Per-container `--cpus`/`--memory` are not
  enforced; the whole sandbox shares ~2 CPUs, 2 GiB RAM, and 2048 pids. Keep
  builds and test runs modest.
