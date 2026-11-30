#!/bin/sh
# Integration test against an already running Compose stack. It asserts that
# nothing in the sandbox can reach a service on the host, while the sandbox can
# still reach its own services.
#
# This is the regression test for the macvlan change: a bridge gives the host
# the address 172.28.0.1 on the sandbox subnet, which exposed sshd (22),
# rpcbind (111) and NFS (2049) to every container.
set -eu

docker compose exec -T app node <<'JS'
const net = require('node:net');

// A macvlan child cannot reach an address of the host on its parent link, so
// nothing answers here. A bridge gateway would accept the connection.
function reachable(host, port, timeout = 2000) {
  return new Promise((resolve) => {
    const socket = net.connect({ host, port, timeout });
    const done = (value) => { socket.destroy(); resolve(value); };
    socket.once('connect', () => done(true));
    socket.once('timeout', () => done(false));
    socket.once('error', () => done(false));
  });
}

const mustNotReach = [
  ['172.28.0.1', 22],   // sshd
  ['172.28.0.1', 111],  // rpcbind
  ['172.28.0.1', 2049], // NFS
];

const mustReach = [
  ['172.28.0.11', 443],  // gateway, TLS interception listener
  ['172.28.0.10', 9222], // chrome, DevTools
];

let failed = false;

(async () => {
  for (const [host, port] of mustNotReach) {
    if (await reachable(host, port)) {
      console.error(`FAIL: host service ${host}:${port} is reachable from the sandbox`);
      failed = true;
    }
  }
  for (const [host, port] of mustReach) {
    if (!(await reachable(host, port))) {
      console.error(`FAIL: ${host}:${port} is not reachable, the sandbox lost its own services`);
      failed = true;
    }
  }
  if (failed) process.exit(1);
  console.log('Host isolation test passed: no host service reachable, sandbox services still up.');
})();
JS
