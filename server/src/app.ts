import { readFile } from "node:fs/promises";
import { join } from "node:path";
import Fastify, { type FastifyInstance, type FastifyServerOptions } from "fastify";

export interface AppConfig {
  /** Deployed version (the commit SHA in CI), shown by /api/hello. */
  version: string;
  /** Where the Key Vault CSI driver mounts secrets. */
  secretsDir: string;
}

export function buildApp(config: AppConfig, opts: FastifyServerOptions = {}): FastifyInstance {
  const app = Fastify({
    // pino JSON logs to stdout; never log request bodies or secret values.
    logger: { level: process.env.LOG_LEVEL ?? "info" },
    ...opts,
  });

  app.get("/api/healthz", async () => ({ status: "ok" }));

  app.get("/api/hello", async () => ({
    message: "Hello from minijourney",
    version: config.version,
  }));

  // Proves the CSI mount works without ever revealing the secret.
  app.get("/api/secret-check", async (request) => {
    try {
      const value = await readFile(join(config.secretsDir, "demo-secret"), "utf8");
      return { secretMounted: true, length: value.length };
    } catch (err) {
      request.log.warn({ code: (err as NodeJS.ErrnoException).code }, "demo-secret not readable");
      return { secretMounted: false, length: 0 };
    }
  });

  return app;
}
