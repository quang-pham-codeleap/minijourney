import { strict as assert } from "node:assert";
import { describe, it } from "node:test";
import { buildApp } from "../src/app.ts";

describe("server", () => {
  it("GET /api/healthz returns ok", async () => {
    const app = buildApp({ version: "test" }, { logger: false });
    const res = await app.inject({ url: "/api/healthz" });
    assert.equal(res.statusCode, 200);
    assert.deepEqual(res.json(), { status: "ok" });
  });

  it("GET /api/hello includes the version", async () => {
    const app = buildApp({ version: "abc123" }, { logger: false });
    const res = await app.inject({ url: "/api/hello" });
    assert.equal(res.statusCode, 200);
    assert.equal(res.json().version, "abc123");
  });
});
