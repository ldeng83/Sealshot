import { test } from "node:test";
import assert from "node:assert/strict";

import {
  buildIssue, escapeUntrusted, neutralizeMentions, parseLabels, validateSubmission,
} from "../src/issue.js";
import worker from "../src/index.js";

// --- validation --------------------------------------------------------------

test("valid submission is trimmed and kept", () => {
  const r = validateSubmission({
    title: "  Crash   on\nsave ", description: "  steps\r\nhere  ",
    version: "0.8.3 (26)", edition: "Direct", os: "Version 26.1", arch: "arm64",
  });
  assert.equal(r.ok, true);
  assert.equal(r.value.title, "Crash on save");
  assert.equal(r.value.description, "steps\nhere");
  assert.equal(r.value.version, "0.8.3 (26)");
});

test("title is required", () => {
  assert.equal(validateSubmission({ title: "   " }).ok, false);
  assert.equal(validateSubmission({ description: "x" }).ok, false);
  assert.equal(validateSubmission(null).ok, false);
  assert.equal(validateSubmission([]).ok, false);
});

test("description is optional but must be text", () => {
  assert.equal(validateSubmission({ title: "t" }).ok, true);
  assert.equal(validateSubmission({ title: "t", description: 5 }).ok, false);
});

test("length limits are enforced by code point", () => {
  assert.equal(validateSubmission({ title: "😀".repeat(120) }).ok, true);
  assert.equal(validateSubmission({ title: "a".repeat(121) }).ok, false);
  assert.equal(validateSubmission({ title: "t", description: "a".repeat(10001) }).ok, false);
});

test("meta fields are single-line and capped", () => {
  const r = validateSubmission({ title: "t", os: "a\nb", arch: "x".repeat(500), edition: 7 });
  assert.equal(r.value.os, "a b");
  assert.equal(r.value.arch.length, 100);
  assert.equal(r.value.edition, "");
});

// --- issue shaping -----------------------------------------------------------

test("mentions are neutralised but emails left readable", () => {
  assert.equal(neutralizeMentions("hi @octocat and @org/team"), "hi @​octocat and @​org/team");
  assert.equal(neutralizeMentions("a @ b"), "a @ b");
});

const Z = "​";

test("untrusted text can't format, embed HTML or hide links", () => {
  assert.equal(escapeUntrusted("# Notice"), "\\# Notice");
  assert.equal(escapeUntrusted("<img src=x>"), "\\<img src\\=x\\>");
  assert.equal(escapeUntrusted("[update](https://e.example)"),
               "\\[update\\]\\(https\\:\\/\\/e\\.example\\)");
  assert.equal(escapeUntrusted("a_b *c*"), "a\\_b \\*c\\*");
  assert.equal(escapeUntrusted("line one\nline two"), "line one\nline two");
});

test("HTML entities can't smuggle a mention", () => {
  // The & is escaped, so "&#64;" shows literally instead of becoming "@".
  assert.equal(escapeUntrusted("&#64;octocat"), `\\&\\#${Z}64\\;octocat`);
});

test("untrusted text can't mention or cross-reference", () => {
  const out = escapeUntrusted("@octocat see #12, other/repo#5, https://GitHub.com/o/r/issues/1");
  assert.ok(!/@[A-Za-z]/.test(out), "every @handle is broken");
  assert.ok(!/#\d/.test(out), "every #N is broken");
  assert.ok(!/github\\?\.com/i.test(out), "github.com links are broken");
});

test("issue has prefixed title, description, environment table and labels", () => {
  const issue = buildIssue(
    { title: "Ping @x", description: "Body @y", version: "0.8.3 (26)", edition: "Direct",
      os: "A|B", arch: "" },
    ["feedback"]);
  assert.equal(issue.title, `[Feedback] Ping @${Z}x`, "titles are plain text: not escaped");
  assert.ok(issue.body.startsWith(`Body \\@${Z}y`));
  assert.ok(issue.body.includes("| Version | 0\\.8\\.3 \\(26\\) |"));
  assert.ok(issue.body.includes("| macOS | A\\|B |"));
  assert.ok(!issue.body.includes("Architecture"), "empty fields are omitted");
  assert.deepEqual(issue.labels, ["feedback"]);
});

test("empty description gets a placeholder", () => {
  assert.ok(buildIssue({ title: "t", description: "" }).body.startsWith("_No description given._"));
});

test("labels parse from a comma list", () => {
  assert.deepEqual(parseLabels(" feedback, from-app ,,"), ["feedback", "from-app"]);
  assert.deepEqual(parseLabels(undefined), []);
});

// --- HTTP handler ------------------------------------------------------------

const env = { GITHUB_TOKEN: "tok", GITHUB_REPO: "owner/repo", ISSUE_LABELS: "feedback" };

function post(body, headers = { "Content-Type": "application/json" }) {
  return new Request("https://feedback.example/v1/issues", {
    method: "POST", headers, body: typeof body === "string" ? body : JSON.stringify(body),
  });
}

function mockFetch(...responses) {
  const calls = [];
  globalThis.fetch = async (url, init) => {
    calls.push({ url, init, body: JSON.parse(init.body) });
    return responses.shift() ?? new Response("{}", { status: 201 });
  };
  return calls;
}

const created = (number = 7) => new Response(JSON.stringify({
  number, html_url: `https://github.com/owner/repo/issues/${number}`,
}), { status: 201 });

test("files an issue and returns 201 with its link", async () => {
  const calls = mockFetch(created(7));
  const res = await worker.fetch(post({ title: "Hello", description: "World" }), env);
  assert.equal(res.status, 201);
  assert.deepEqual(await res.json(),
                   { ok: true, number: 7, url: "https://github.com/owner/repo/issues/7" });
  assert.equal(calls.length, 1);
  assert.equal(calls[0].url, "https://api.github.com/repos/owner/repo/issues");
  assert.equal(calls[0].init.headers.Authorization, "Bearer tok");
  assert.equal(calls[0].body.title, "[Feedback] Hello");
  assert.deepEqual(calls[0].body.labels, ["feedback"]);
});

test("non-GitHub link from upstream is not passed on", async () => {
  mockFetch(new Response(JSON.stringify({ number: 1, html_url: "https://evil.example/x" }),
                         { status: 201 }));
  const res = await worker.fetch(post({ title: "Hello" }), env);
  assert.equal(res.status, 201);
  assert.equal((await res.json()).url, undefined);
});

test("retries without labels on 422", async () => {
  const calls = mockFetch(new Response("bad label", { status: 422 }), created(8));
  const res = await worker.fetch(post({ title: "Hello" }), env);
  assert.equal(res.status, 201);
  assert.equal((await res.json()).number, 8);
  assert.deepEqual(calls[1].body.labels, []);
});

test("GitHub failure becomes 502 without leaking details", async () => {
  mockFetch(new Response("boom", { status: 500 }));
  const res = await worker.fetch(post({ title: "Hello" }), env);
  assert.equal(res.status, 502);
  assert.ok(!(await res.text()).includes("boom"));
});

test("rejects bad requests before calling GitHub", async () => {
  const calls = mockFetch();
  assert.equal((await worker.fetch(new Request("https://f/v1/issues"), env)).status, 405);
  assert.equal((await worker.fetch(new Request("https://f/other", { method: "POST" }), env)).status, 404);
  assert.equal((await worker.fetch(post("{}", { "Content-Type": "text/plain" }), env)).status, 415);
  assert.equal((await worker.fetch(post("not json"), env)).status, 400);
  assert.equal((await worker.fetch(post({ title: "" }), env)).status, 400);
  assert.equal((await worker.fetch(post({ title: "t", description: "x".repeat(40000) }), env)).status, 413);
  // A declared length over the cap is refused without reading the body.
  assert.equal((await worker.fetch(post("{}", { "Content-Type": "application/json",
                                                "Content-Length": "999999" }), env)).status, 413);
  assert.equal(calls.length, 0);
});

test("rate limit returns 429", async () => {
  const calls = mockFetch();
  const limited = { ...env, RATE_LIMITER: { limit: async () => ({ success: false }) } };
  const res = await worker.fetch(post({ title: "t" }), limited);
  assert.equal(res.status, 429);
  assert.equal(calls.length, 0);
});

test("missing configuration is a 502, not a crash", async () => {
  mockFetch();
  const res = await worker.fetch(post({ title: "t" }), { GITHUB_REPO: "o/r" });
  assert.equal(res.status, 502);
});
