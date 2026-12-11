import { BlockList, isIP } from 'node:net';

/**
 * Addresses the server must never connect to on a user's behalf.
 * Without this, node registration and verification can probe the server's
 * own network (Docker services, cloud metadata, LAN).
 */
const blocked = new BlockList();

for (const [net, prefix] of [
  ['0.0.0.0', 8],        // "this" network
  ['10.0.0.0', 8],       // private
  ['100.64.0.0', 10],    // carrier-grade NAT
  ['127.0.0.0', 8],      // loopback
  ['169.254.0.0', 16],   // link-local, cloud metadata
  ['172.16.0.0', 12],    // private (includes Docker networks)
  ['192.0.0.0', 24],     // IETF protocol assignments
  ['192.0.2.0', 24],     // documentation
  ['192.168.0.0', 16],   // private
  ['198.18.0.0', 15],    // benchmarking
  ['198.51.100.0', 24],  // documentation
  ['203.0.113.0', 24],   // documentation
  ['224.0.0.0', 4],      // multicast
  ['240.0.0.0', 4],      // reserved, broadcast
] as const) {
  blocked.addSubnet(net, prefix, 'ipv4');
}

for (const [net, prefix] of [
  ['::', 128],           // unspecified
  ['::1', 128],          // loopback
  ['64:ff9b::', 96],     // NAT64
  ['100::', 64],         // discard
  ['2001:db8::', 32],    // documentation
  ['fc00::', 7],         // unique local
  ['fe80::', 10],        // link-local
  ['ff00::', 8],         // multicast
] as const) {
  blocked.addSubnet(net, prefix, 'ipv6');
}

/**
 * True when `ip` is a valid, globally routable unicast address.
 */
export function isPublicIp(ip: string): boolean {
  const version = isIP(ip);
  if (version === 0) return false;

  if (version === 6) {
    // IPv4-mapped (::ffff:10.0.0.1) must be checked as IPv4
    const mapped = ip.toLowerCase().match(/^::ffff:(\d+\.\d+\.\d+\.\d+)$/);
    if (mapped) return isPublicIp(mapped[1]);
    return !blocked.check(ip, 'ipv6');
  }

  return !blocked.check(ip, 'ipv4');
}
