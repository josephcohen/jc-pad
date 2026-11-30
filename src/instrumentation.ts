export function register() {
  if (!process.env.APP_PASSWORD?.trim()) {
    console.warn(
      "\n[ec-pad] APP_PASSWORD is not set: the password gate is DISABLED and every route is open.\n",
    );
  }
}
