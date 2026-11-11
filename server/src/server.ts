import { buildApp } from "./app.ts";

const port = Number(process.env.PORT ?? 8080);
const host = process.env.HOST ?? "0.0.0.0";

const app = buildApp({
  version: process.env.APP_VERSION ?? "dev",
  secretsDir: process.env.SECRETS_DIR ?? "/mnt/secrets-store",
});

// Graceful shutdown: stop accepting connections, finish in-flight requests.
let shuttingDown = false;
for (const signal of ["SIGTERM", "SIGINT"] as const) {
  process.once(signal, async () => {
    if (shuttingDown) return;
    shuttingDown = true;
    app.log.info({ signal }, "shutting down");
    try {
      await app.close();
      process.exit(0);
    } catch (err) {
      app.log.error(err, "error during shutdown");
      process.exit(1);
    }
  });
}

try {
  await app.listen({ port, host });
} catch (err) {
  app.log.error(err, "failed to start");
  process.exit(1);
}
