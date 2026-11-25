import Fastify, { type FastifyInstance, type FastifyServerOptions } from "fastify";

export interface AppConfig {
  /** Deployed version (the commit SHA in CI), shown by /api/hello. */
  version: string;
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

  return app;
}
