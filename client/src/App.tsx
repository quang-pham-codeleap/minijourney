import { useEffect, useState } from "react";

type Result =
  | { state: "loading" }
  | { state: "ok"; status: number; body: unknown }
  | { state: "error"; message: string };

// Relative URLs: SPA and API share the Front Door origin, so no CORS and no
// build-time API URL.
function useApi(path: string): [Result, () => void] {
  const [result, setResult] = useState<Result>({ state: "loading" });
  const [tick, setTick] = useState(0);

  useEffect(() => {
    const ctrl = new AbortController();
    setResult({ state: "loading" });
    fetch(path, { signal: ctrl.signal, headers: { Accept: "application/json" } })
      .then(async (res) => setResult({ state: "ok", status: res.status, body: await res.json() }))
      .catch((err: unknown) => {
        if (!ctrl.signal.aborted) setResult({ state: "error", message: String(err) });
      });
    return () => ctrl.abort();
  }, [path, tick]);

  return [result, () => setTick((t) => t + 1)];
}

function Card({ title, path }: { title: string; path: string }) {
  const [result, reload] = useApi(path);
  const ok = result.state === "ok" && result.status < 400;

  return (
    <section className="card">
      <header>
        <h2>{title}</h2>
        <code>GET {path}</code>
        <span className={`badge ${result.state === "loading" ? "" : ok ? "ok" : "bad"}`}>
          {result.state === "loading" ? "…" : result.state === "ok" ? result.status : "error"}
        </span>
        <button type="button" onClick={reload}>
          Retry
        </button>
      </header>
      <pre>
        {result.state === "loading"
          ? "Loading…"
          : result.state === "ok"
            ? JSON.stringify(result.body, null, 2)
            : result.message}
      </pre>
    </section>
  );
}

export function App() {
  return (
    <main>
      <h1>minijourney</h1>
      <p className="muted">
        Front Door → Traefik (Gateway API) → AKS. Current route: <code>{window.location.pathname}</code>
      </p>
      <Card title="Hello" path="/api/hello" />
      <Card title="Key Vault secret mount" path="/api/secret-check" />
    </main>
  );
}
