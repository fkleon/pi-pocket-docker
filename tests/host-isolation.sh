#!/bin/sh
# Integration test against an already running Compose stack. It asserts that
# nothing in the sandbox reaches a service on the host, while the sandbox can
# still reach its own services.
#
# This is the regression test for the macvlan change: a Docker bridge puts the
# host on the sandbox subnet as its gateway (172.28.0.1), which exposed
# sshd (22), rpcbind (111) and NFS (2049) to every container.
#
# Sweeps 172.28.0.0/24 against the static stack addresses defined in
# docker-compose.base.yml. Any responder outside the stack fails the test.
#
# COMPOSE_ENGINE may be docker (default) or podman; the selected engine's
# Compose provider is used.
set -eu
engine=${COMPOSE_ENGINE:-docker}
file=${COMPOSE_FILE:-docker-compose.yml}

"$engine" compose -f "$file" exec -T app env "COMPOSE_ENGINE=$engine" node <<'JS'
const net = require('node:net');

// Ports a host service would answer on, plus the Docker API. On Docker
// macvlan there is no host on the segment, so nothing answers at all. On
// rootless Podman's internal bridge, 172.28.0.1 is the --rootless-netns
// bridge interface, so closed ports reply ECONNREFUSED ('refused') while any
// 'open' port (or any responder elsewhere in the subnet) still fails.
const HOST_PORTS = [22, 111, 2049, 2375];
const TIMEOUT = 700;
const CONCURRENCY = 64;

const BRIDGE_GW_IP = '172.28.0.1';
const GATEWAY_IP = '172.28.0.2';
const APP_IP = '172.28.0.10';
const STACK_IPS = new Set([
  GATEWAY_IP,    // gateway
  APP_IP,        // app (+ chrome, shared network namespace)
  '172.28.0.20', // ingress
  '172.28.0.30', // agent
]);
const allowBridgeGwRefused = process.env.COMPOSE_ENGINE === 'podman';

// 'open' or 'refused' both mean a host answered: 'refused' is its RST.
function answer(host, port, timeout = TIMEOUT) {
  return new Promise((resolve) => {
    const socket = net.connect({ host, port, timeout });
    const done = (value) => { socket.destroy(); resolve(value); };
    socket.once('connect', () => done('open'));
    socket.once('timeout', () => done(null));
    socket.once('error', (e) => done(e.code === 'ECONNREFUSED' ? 'refused' : null));
  });
}

(async () => {
  // Sweep 172.28.0.1..172.28.0.254: any responder that is not a stack
  // container is a host service the sandbox can reach.
  const targets = Array.from({ length: 254 }, (_, i) => `172.28.0.${i + 1}`);
  const responders = [];
  let next = 0;
  const worker = async () => {
    while (next < targets.length) {
      const host = targets[next++];
      for (const port of HOST_PORTS) {
        const state = await answer(host, port);
        if (!state) continue;
        if (allowBridgeGwRefused && host === BRIDGE_GW_IP && state === 'refused') {
          // Keep checking the remaining ports on 172.28.0.1 so an open service is still caught.
          continue;
        }
        responders.push({ host, port, state });
        break;
      }
    }
  };
  await Promise.all(Array.from({ length: CONCURRENCY }, worker));

  const unexpected = responders.filter((r) => !STACK_IPS.has(r.host));
  for (const r of unexpected) {
    console.error(`FAIL: host service answers at ${r.host}:${r.port} (${r.state}) from the sandbox`);
  }
  if (unexpected.length) process.exitCode = 1;
  console.log(`sweep       ${targets.length} addresses, ${responders.length} responders, ` +
    `${unexpected.length} outside the stack`);

  // The sandbox must keep working: egress proxy, app, and browser.
  const mustReach = [
    ['app', APP_IP, 8787],
    ['chrome DevTools', APP_IP, 9222],
  ];
  for (const [label, host, port] of mustReach) {
    const state = await answer(host, port, 2000);
    if (state !== 'open') {
      console.error(`FAIL: ${label} is not reachable at ${host}:${port} (${state || 'timeout'})`);
      process.exitCode = 1;
    }
  }

  // The gateway's proxy port depends on the Compose file: 80/443 for DNS
  // interception, 8888 for the explicit proxy.
  const proxyPorts = process.env.COMPOSE_ENGINE === 'podman' ? [8888] : [80, 443];
  let proxy = null;
  for (const port of proxyPorts) {
    const state = await answer(GATEWAY_IP, port, 2000);
    if (state === 'open') { proxy = port; break; }
  }
  if (!proxy) {
    console.error(`FAIL: the egress gateway does not answer on ${GATEWAY_IP} (tried ${proxyPorts.join(', ')})`);
    process.exitCode = 1;
  } else {
    console.log(`gateway     ${GATEWAY_IP}:${proxy}`);
  }

  if (process.exitCode) {
    console.error('Host isolation test failed.');
    return;
  }
  console.log('Host isolation test passed: no host service reachable, sandbox services still up.');
})();
JS
