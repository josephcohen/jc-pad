import { NextResponse } from "next/server";
import { SESSION_COOKIE, SESSION_MAX_AGE, appPassword, safeEqual, sessionToken } from "@/lib/auth";

/** Accepts a form post (from /login) or JSON `{ password }`. */
export async function POST(request: Request) {
  const type = request.headers.get("content-type") ?? "";
  let password = "";
  let next = "/";
  if (type.includes("application/json")) {
    const b = (await request.json().catch(() => ({}))) as { password?: unknown; next?: unknown };
    password = typeof b.password === "string" ? b.password : "";
    next = typeof b.next === "string" ? b.next : "/";
  } else {
    const form = await request.formData().catch(() => null);
    password = String(form?.get("password") ?? "");
    next = String(form?.get("next") ?? "/");
  }
  if (!next.startsWith("/") || next.startsWith("//")) next = "/";

  const expected = appPassword();
  const isForm = !type.includes("application/json");
  if (expected && !safeEqual(password, expected)) {
    if (isForm) return NextResponse.redirect(new URL("/login?error=1", request.url), 303);
    return NextResponse.json({ error: "Wrong password" }, { status: 401 });
  }

  const res = isForm
    ? NextResponse.redirect(new URL(next, request.url), 303)
    : NextResponse.json({ ok: true });
  if (expected) {
    res.cookies.set(SESSION_COOKIE, await sessionToken(expected), {
      httpOnly: true,
      sameSite: "lax",
      secure: process.env.NODE_ENV === "production",
      path: "/",
      maxAge: SESSION_MAX_AGE,
    });
  }
  return res;
}
