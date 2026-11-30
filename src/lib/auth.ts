/**
 * Shared-password gate. The session cookie holds HMAC-SHA256(password, label),
 * so it is never the password itself and changing APP_PASSWORD logs everyone out.
 * Uses Web Crypto so it runs in proxy.ts and route handlers alike.
 */

export const SESSION_COOKIE = "ecpad_session";
export const SESSION_MAX_AGE = 60 * 60 * 24 * 30; // 30 days

export function appPassword(): string | null {
  const p = process.env.APP_PASSWORD?.trim();
  return p ? p : null;
}

export async function sessionToken(password: string): Promise<string> {
  const enc = new TextEncoder();
  const key = await crypto.subtle.importKey(
    "raw",
    enc.encode(password),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const sig = await crypto.subtle.sign("HMAC", key, enc.encode("ecpad-session-v1"));
  return Array.from(new Uint8Array(sig), (b) => b.toString(16).padStart(2, "0")).join("");
}

/** Constant-time string comparison. */
export function safeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

export async function isValidSession(cookie: string | undefined): Promise<boolean> {
  const password = appPassword();
  if (!password) return true; // gate disabled
  if (!cookie) return false;
  return safeEqual(cookie, await sessionToken(password));
}
