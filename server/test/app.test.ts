import { strict as assert } from "node:assert";
import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { after, before, describe, it } from "node:test";
import { buildApp } from "../src/app.ts";

describe("server", () => {
  let dir: string;

  before(async () => {
    dir = await mkdtemp(join(tmpdir(), "minij-"));
  });
  after(async () => {
    await rm(dir, { recursive: true, force: true });
  });

  it("GET /api/healthz returns ok", async () => {
    const app = buildApp({ version: "test", secretsDir: dir }, { logger: false });
    const res = await app.inject({ url: "/api/healthz" });
    assert.equal(res.statusCode, 200);
    assert.deepEqual(res.json(), { status: "ok" });
  });

  it("GET /api/hello includes the version", async () => {
    const app = buildApp({ version: "abc123", secretsDir: dir }, { logger: false });
    const res = await app.inject({ url: "/api/hello" });
    assert.equal(res.statusCode, 200);
    assert.equal(res.json().version, "abc123");
  });

  it("GET /api/secret-check reports missing secret", async () => {
    const app = buildApp({ version: "t", secretsDir: join(dir, "nope") }, { logger: false });
    const res = await app.inject({ url: "/api/secret-check" });
    assert.deepEqual(res.json(), { secretMounted: false, length: 0 });
  });

  it("GET /api/secret-check never returns the value", async () => {
    const secret = "s3cr3t-value-that-must-not-leak";
    await writeFile(join(dir, "demo-secret"), secret);
    const app = buildApp({ version: "t", secretsDir: dir }, { logger: false });
    const res = await app.inject({ url: "/api/secret-check" });
    assert.deepEqual(res.json(), { secretMounted: true, length: secret.length });
    assert.ok(!res.body.includes(secret));
  });
});
