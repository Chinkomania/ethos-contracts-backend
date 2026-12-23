import { test } from "node:test";
import assert from "node:assert/strict";
import { ApiError, EthosApiClient } from "./client.js";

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

const errorResponses = [
  {
    status: 400,
    body: { code: "invalid_input", message: "Invalid input" },
    code: "invalid_input",
  },
  {
    status: 401,
    body: { code: "unauthorized", message: "Authentication required" },
    code: "unauthorized",
  },
  {
    status: 404,
    body: { error: "Resource not found", status_code: 404 },
    code: "http_404",
  },
  {
    status: 500,
    body: { code: "internal_error", message: "Internal server error" },
    code: "internal_error",
  },
];

for (const { status, body, code } of errorResponses) {
  test(`throws ApiError for HTTP ${status}`, async () => {
    const original = globalThis.fetch;
    globalThis.fetch = (async () =>
      new Response(JSON.stringify(body), {
        status,
        headers: { "content-type": "application/json" },
      })) as typeof fetch;

    try {
      const client = new EthosApiClient();
      await assert.rejects(client.getHealth(), (error: unknown) => {
        assert.ok(error instanceof ApiError);
        assert.equal(error.status, status);
        assert.equal(error.code, code);
        assert.deepEqual(error.body, body);
        return true;
      });
    } finally {
      globalThis.fetch = original;
    }
  });
}

test("preserves non-JSON error bodies", async () => {
  const original = globalThis.fetch;
  globalThis.fetch = (async () =>
    new Response("upstream unavailable", { status: 500 })) as typeof fetch;

  try {
    const client = new EthosApiClient();
    await assert.rejects(client.getHealth(), (error: unknown) => {
      assert.ok(error instanceof ApiError);
      assert.equal(error.status, 500);
      assert.equal(error.code, "http_500");
      assert.equal(error.body, "upstream unavailable");
      return true;
    });
  } finally {
    globalThis.fetch = original;
  }
});
