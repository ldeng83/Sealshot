// Sealshot feedback relay: the app POSTs {title, description, ...} here and
// this Worker files it as a GitHub issue. The GitHub token lives only in the
// Worker's secrets (`wrangler secret put GITHUB_TOKEN`), never in the app.
//
//   POST /v1/issues   → 201 {ok: true, number, url}   (url = the public issue page)
//                       400 / 413 / 415 / 429 / 502 {error: "..."}

import { LIMITS, buildIssue, parseLabels, validateSubmission } from "./issue.js";

const json = (status, data, extraHeaders = {}) =>
  new Response(JSON.stringify(data), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8", ...extraHeaders },
  });

/** Body as text, or null as soon as it exceeds `limit` bytes. */
async function readCapped(request, limit) {
  if (!request.body) return "";
  const reader = request.body.getReader();
  const chunks = [];
  let total = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > limit) {
      await reader.cancel();
      return null;
    }
    chunks.push(value);
  }
  const bytes = new Uint8Array(total);
  let offset = 0;
  for (const c of chunks) { bytes.set(c, offset); offset += c.byteLength; }
  return new TextDecoder().decode(bytes);
}

async function createIssue(env, issue) {
  return fetch(`https://api.github.com/repos/${env.GITHUB_REPO}/issues`, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${env.GITHUB_TOKEN}`,
      Accept: "application/vnd.github+json",
      "X-GitHub-Api-Version": "2022-11-28",
      "User-Agent": "sealshot-feedback-worker",
      "Content-Type": "application/json",
    },
    body: JSON.stringify(issue),
  });
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname !== "/v1/issues") return json(404, { error: "Not found." });
    if (request.method !== "POST") {
      return json(405, { error: "Use POST." }, { Allow: "POST" });
    }
    if (!(request.headers.get("Content-Type") ?? "").startsWith("application/json")) {
      return json(415, { error: "Send JSON." });
    }

    // Per-IP throttle (see [[ratelimits]] in wrangler.toml). Skipped if the
    // binding is absent, e.g. in unit tests.
    if (env.RATE_LIMITER) {
      const ip = request.headers.get("CF-Connecting-IP") ?? "unknown";
      const { success } = await env.RATE_LIMITER.limit({ key: ip });
      if (!success) {
        return json(429, { error: "Too many submissions. Please try again in a minute." },
                    { "Retry-After": "60" });
      }
    }

    // Refuse oversized bodies before reading them: on the declared length
    // first, then by counting bytes as they stream in.
    const tooLarge = () => json(413, { error: "That feedback is too large." });
    if (Number(request.headers.get("Content-Length") ?? 0) > LIMITS.requestBytes) {
      return tooLarge();
    }
    const raw = await readCapped(request, LIMITS.requestBytes);
    if (raw === null) return tooLarge();
    let input;
    try {
      input = JSON.parse(raw);
    } catch {
      return json(400, { error: "Invalid JSON." });
    }
    const checked = validateSubmission(input);
    if (!checked.ok) return json(400, { error: checked.error });

    if (!env.GITHUB_TOKEN || !env.GITHUB_REPO) {
      console.error("GITHUB_TOKEN or GITHUB_REPO is not configured");
      return json(502, { error: "Feedback is not available right now." });
    }

    const labels = parseLabels(env.ISSUE_LABELS);
    let res = await createIssue(env, buildIssue(checked.value, labels));
    // 422 usually means a configured label is unusable; file it unlabelled
    // rather than lose the feedback.
    if (res.status === 422 && labels.length) {
      console.warn("GitHub rejected labels; retrying without", await res.text());
      res = await createIssue(env, buildIssue(checked.value, []));
    }
    if (!res.ok) {
      console.error("GitHub issue create failed", res.status, await res.text());
      return json(502, { error: "Feedback could not be filed right now." });
    }
    // Hand back the issue's page so the app can link to it. Only a
    // github.com URL is passed through; anything else is dropped.
    const created = await res.json().catch(() => ({}));
    const issueUrl = typeof created.html_url === "string" &&
      created.html_url.startsWith("https://github.com/") ? created.html_url : undefined;
    return json(201, { ok: true, number: created.number, url: issueUrl });
  },
};
