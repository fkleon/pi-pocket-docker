# Go SDK orchestrator

This is a small Go comparison for `../stack.sh`. It uses the embedded Go SDK,
not the `smolvm` CLI. `stack.sh` remains the reference implementation.

## SDK checkout requirement

`go.mod` uses a local replacement for the SDK because this PoC needs the
unreleased `DiskVolumes` field from commit `299a395` in `/workspace/smol`.
Keep that checkout beside `/workspace/pi-pocket-docker`, or change the `replace`
path in `go.mod`.

Use Go 1.25 or newer. The first SDK call downloads its version-matched local
runtime. Local execution needs a supported Linux/KVM host, macOS Apple Silicon,
or another SDK-supported host. Only `build` needs Docker on the host. The other
commands do not need the `smolvm` CLI.

## Run

From this directory:

```sh
# Load the same host credentials as stack.sh. The SDK reads them from this process.
set -a
source ../../.env
source ../.env
set +a

# Build the adapted images and save archives in the normal state directory.
go run . build

# Start the app and DIND VMs with local host and credential policies.
go run . up
go run . dind-test
go run . status
go run . agent --help   # non-interactive only; it has no TTY attach

go run . down
```

`go run . agent <Pi arguments...>` creates an ephemeral VM and runs the Pi
entrypoint. It needs non-interactive arguments. The SDK cannot attach a TTY, so
use `../stack.sh agent` for an interactive session.

Set `PI_WORKSPACE_DIR`, `SMOLVM_NATIVE_STATE_DIR`, or
`SMOLVM_NATIVE_POC_DIR` to override the corresponding paths. The defaults match
`stack.sh`. The Go project builds DIND only; it does not implement the Podman
alternative.

## What the SDK version does not match

The Go SDK has no `docker_socket` or `--mount-socket` API. The DIND VM runs, and
`dind-test` runs Docker commands inside that VM. The agent VM cannot use that
DIND daemon. `stack.sh` can mount the DIND socket into its agent VM.

The SDK configures `block_private`, `allow_private`, and credential `set_header`
for the local app, DIND, and agent machines. Cloud targets reject `set_header`
because the cloud API does not expose it. The agent still cannot use the DIND
socket, and the SDK cannot attach an interactive TTY; use `stack.sh` for those
features. `dind-test` runs inside the DIND VM, so a passing test does not mean a
separate agent VM can reach its daemon.

`dind-test` tests the daemon from inside the DIND VM. A successful result does
not mean that a separate agent VM can reach the daemon.
