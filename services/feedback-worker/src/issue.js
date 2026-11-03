// Pure helpers: validate an in-app feedback submission and shape it into a
// GitHub issue. No I/O here, so everything is covered by `npm test`.

export const LIMITS = Object.freeze({
  title: 120,        // characters, after trimming
  description: 10000,
  meta: 100,         // each environment field (version, os, ...)
  requestBytes: 32 * 1024,
});

const META_FIELDS = [
  ["version", "Version"],
  ["edition", "Edition"],
  ["os", "macOS"],
  ["arch", "Architecture"],
];

/** Character count by code point, so emoji count as one. */
const length = (s) => [...s].length;

/** Drop control characters except newline and tab; normalise CRLF. */
function clean(s) {
  return s.replace(/\r\n?/g, "\n").replace(/[\u0000-\u0008\u000B-\u001F\u007F]/g, "");
}

/** One-line, length-capped value for the environment table. */
function cleanMeta(value) {
  if (typeof value !== "string") return "";
  return [...clean(value).replace(/\s+/g, " ").trim()].slice(0, LIMITS.meta).join("");
}

/**
 * Anonymous text must not ping real GitHub users or teams: break every
 * `@handle` with a zero-width space so GitHub renders it but never notifies.
 */
export function neutralizeMentions(s) {
  return s.replace(/@(?=[A-Za-z0-9_-])/g, "@​");
}

/** Markdown table cells cannot contain a raw pipe or newline. */
const cell = (s) => s.replace(/\|/g, "\\|");

/**
 * Validate the JSON body sent by the app.
 * @returns {{ok: true, value: object} | {ok: false, error: string}}
 */
export function validateSubmission(input) {
  if (input === null || typeof input !== "object" || Array.isArray(input)) {
    return { ok: false, error: "Expected a JSON object." };
  }
  if (typeof input.title !== "string") {
    return { ok: false, error: "A title is required." };
  }
  const title = clean(input.title).replace(/\s+/g, " ").trim();
  if (title.length === 0) return { ok: false, error: "A title is required." };
  if (length(title) > LIMITS.title) {
    return { ok: false, error: `The title is longer than ${LIMITS.title} characters.` };
  }

  const rawDescription = input.description ?? "";
  if (typeof rawDescription !== "string") {
    return { ok: false, error: "The description must be text." };
  }
  const description = clean(rawDescription).trim();
  if (length(description) > LIMITS.description) {
    return {
      ok: false,
      error: `The description is longer than ${LIMITS.description} characters.`,
    };
  }

  const meta = {};
  for (const [key] of META_FIELDS) meta[key] = cleanMeta(input[key]);
  return { ok: true, value: { title, description, ...meta } };
}

/** Build the GitHub "create an issue" request body from a validated submission. */
export function buildIssue(submission, labels = []) {
  const description = submission.description
    ? neutralizeMentions(submission.description)
    : "_No description given._";

  const rows = META_FIELDS
    .filter(([key]) => submission[key])
    .map(([key, name]) => `| ${name} | ${cell(neutralizeMentions(submission[key]))} |`);
  const environment = rows.length
    ? ["", "---", "", "| | |", "|---|---|", ...rows].join("\n")
    : "";

  const body = [
    description,
    environment,
    "",
    "<sub>Submitted anonymously from the Sealshot app.</sub>",
  ].join("\n");

  return {
    title: `[Feedback] ${neutralizeMentions(submission.title)}`,
    body,
    labels,
  };
}

/** "feedback, from-app" → ["feedback", "from-app"]; blanks dropped. */
export function parseLabels(s) {
  return (s ?? "")
    .split(",")
    .map((l) => l.trim())
    .filter(Boolean);
}
