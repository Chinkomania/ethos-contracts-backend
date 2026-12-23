import { test } from "node:test";
import assert from "node:assert/strict";
import { EthosApiClient } from "./client.js";

test("keeps the bearer token and content type when callers pass headers (#906)", async () => {
  const seen: Headers[] = [];
  const original = globalThis.fetch;
  globalThis.fetch = (async (_url: unknown, init?: RequestInit) => {
    seen.push(new Headers(init?.headers));
    return new Response("{}");
  }) as typeof fetch;

  try {
    const client = new EthosApiClient({ baseUrl: "http://localhost:3000", token: "tok" });
    await client.getHealth({ headers: { "x-trace-id": "abc" } });
  } finally {
    globalThis.fetch = original;
  }

  assert.equal(seen[0].get("authorization"), "Bearer tok");
  assert.equal(seen[0].get("content-type"), "application/json");
  assert.equal(seen[0].get("x-trace-id"), "abc");
});

test("aborts a stalled request after the default timeout (#1166)", async () => {
  const original = globalThis.fetch;
  globalThis.fetch = ((_url: unknown, init?: RequestInit) =>
    new Promise((_resolve, reject) => {
      const signal = init?.signal;
      if (signal?.aborted) {
        reject(signal.reason);
        return;
      }
      signal?.addEventListener("abort", () => reject(signal.reason), { once: true });
    })) as typeof fetch;

  try {
    const client = new EthosApiClient({ baseUrl: "http://localhost:3000", timeoutMs: 20 });
    await assert.rejects(client.getHealth(), (err: unknown) => {
      assert.equal((err as Error).name, "TimeoutError");
      return true;
    });
  } finally {
    globalThis.fetch = original;
  }
});

test("forwards caller AbortSignal cancellation to fetch (#1166)", async () => {
  const original = globalThis.fetch;
  let capturedSignal: AbortSignal | undefined;
  globalThis.fetch = ((_url: unknown, init?: RequestInit) =>
    new Promise((_resolve, reject) => {
      capturedSignal = init?.signal ?? undefined;
      const signal = init?.signal;
      if (signal?.aborted) {
        reject(signal.reason);
        return;
      }
      signal?.addEventListener("abort", () => reject(signal.reason), { once: true });
    })) as typeof fetch;

  try {
    const client = new EthosApiClient({ baseUrl: "http://localhost:3000", timeoutMs: 60_000 });
    const controller = new AbortController();
    const pending = client.getHealth({ signal: controller.signal });
    controller.abort(new DOMException("caller cancelled", "AbortError"));
    await assert.rejects(pending, (err: unknown) => {
      assert.equal((err as Error).name, "AbortError");
      return true;
    });
    assert.equal(capturedSignal?.aborted, true);
  } finally {
    globalThis.fetch = original;
  }
});
