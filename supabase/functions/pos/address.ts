// Which addresses the server may fetch from. Only public unicast addresses are allowed:
// loopback, private, carrier-grade NAT, link-local, multicast, documentation, reserved and
// IPv4-in-IPv6 forms are refused, so a saved link cannot make the function reach the
// Supabase network, the cloud metadata service or anything else that is not on the internet.

/** The four bytes of a dotted-quad IPv4 address, or null. */
export function parseIPv4(text: string): number[] | null {
  const parts = text.split('.');
  if (parts.length !== 4) return null;
  const bytes: number[] = [];
  for (const p of parts) {
    if (!/^(0|[1-9][0-9]{0,2})$/.test(p)) return null;
    const n = Number(p);
    if (n > 255) return null;
    bytes.push(n);
  }
  return bytes;
}

/** The eight 16-bit groups of an IPv6 address (no brackets, no zone), or null. */
export function parseIPv6(text: string): number[] | null {
  if (text.length === 0 || text.length > 45 || !/^[0-9a-fA-F:.]+$/.test(text)) return null;
  let head = text;
  let tail: number[] = [];
  // A trailing dotted quad (::ffff:1.2.3.4) is two groups.
  const lastColon = text.lastIndexOf(':');
  if (text.indexOf('.', lastColon) >= 0) {
    const v4 = parseIPv4(text.slice(lastColon + 1));
    if (!v4) return null;
    tail = [(v4[0] << 8) | v4[1], (v4[2] << 8) | v4[3]];
    head = text.slice(0, lastColon + 1);
    if (head.endsWith(':') && !head.endsWith('::')) head = head.slice(0, -1);
  }
  const halves = head.split('::');
  if (halves.length > 2) return null;
  const parseGroups = (s: string): number[] | null => {
    if (s === '') return [];
    const out: number[] = [];
    for (const g of s.split(':')) {
      if (!/^[0-9a-fA-F]{1,4}$/.test(g)) return null;
      out.push(parseInt(g, 16));
    }
    return out;
  };
  const left = parseGroups(halves[0]);
  if (left === null) return null;
  if (halves.length === 1) {
    const groups = [...left, ...tail];
    return groups.length === 8 ? groups : null;
  }
  const right = parseGroups(halves[1]);
  if (right === null) return null;
  const missing = 8 - (left.length + right.length + tail.length);
  if (missing < 1) return null;
  return [...left, ...new Array(missing).fill(0), ...right, ...tail];
}

function inV4(b: number[], net: [number, number, number, number], bits: number): boolean {
  for (let i = 0; i < 4; i++) {
    const take = Math.max(0, Math.min(8, bits - i * 8));
    if (take === 0) return true;
    const mask = (0xff << (8 - take)) & 0xff;
    if ((b[i] & mask) !== (net[i] & mask)) return false;
  }
  return true;
}

const BLOCKED_V4: Array<[[number, number, number, number], number]> = [
  [[0, 0, 0, 0], 8], // "this network"
  [[10, 0, 0, 0], 8], // private
  [[100, 64, 0, 0], 10], // carrier-grade NAT
  [[127, 0, 0, 0], 8], // loopback
  [[169, 254, 0, 0], 16], // link-local, cloud metadata
  [[172, 16, 0, 0], 12], // private
  [[192, 0, 0, 0], 24], // IETF protocol assignments
  [[192, 0, 2, 0], 24], // documentation
  [[192, 88, 99, 0], 24], // 6to4 relay anycast
  [[192, 168, 0, 0], 16], // private
  [[198, 18, 0, 0], 15], // benchmarking
  [[198, 51, 100, 0], 24], // documentation
  [[203, 0, 113, 0], 24], // documentation
  [[224, 0, 0, 0], 4], // multicast
  [[240, 0, 0, 0], 4], // reserved, broadcast
];

export function isPublicIPv4(b: number[]): boolean {
  return !BLOCKED_V4.some(([net, bits]) => inV4(b, net, bits));
}

/**
 * IPv6: only global unicast (2000::/3) is public, minus documentation (2001:db8::/32) and
 * Teredo (2001::/32); 6to4 (2002::/16) is judged by the IPv4 address inside it. Everything
 * outside 2000::/3 is refused, which covers ::, ::1, IPv4-mapped and -compatible forms,
 * NAT64 (64:ff9b::/96), unique local (fc00::/7), link-local (fe80::/10) and multicast (ff00::/8).
 */
export function isPublicIPv6(g: number[]): boolean {
  if ((g[0] & 0xe000) !== 0x2000) return false;
  if (g[0] === 0x2001 && g[1] === 0x0db8) return false;
  if (g[0] === 0x2001 && g[1] === 0x0000) return false;
  if (g[0] === 0x2002) return isPublicIPv4([g[1] >> 8, g[1] & 0xff, g[2] >> 8, g[2] & 0xff]);
  return true;
}

/**
 * True only for a public unicast IPv4 or IPv6 address. Anything that does not parse as an
 * address (including an IPv6 address with a zone, "fe80::1%eth0") is not public.
 */
export function isPublicAddress(text: string): boolean {
  const a = text.startsWith('[') && text.endsWith(']') ? text.slice(1, -1) : text;
  const v4 = parseIPv4(a);
  if (v4) return isPublicIPv4(v4);
  const v6 = parseIPv6(a);
  if (v6) return isPublicIPv6(v6);
  return false;
}

/** A host name that is an address literal (as URL.hostname gives it: IPv6 in brackets). */
export function isAddressLiteral(hostname: string): boolean {
  if (parseIPv4(hostname)) return true;
  return hostname.startsWith('[') && hostname.endsWith(']');
}

/** Names that never leave the machine, refused before any lookup. */
export function isLocalName(hostname: string): boolean {
  const h = hostname.toLowerCase().replace(/\.$/, '');
  return h === 'localhost' || h.endsWith('.localhost') || h.endsWith('.local') || h.endsWith('.internal') ||
    !h.includes('.');
}
