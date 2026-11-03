# Sealshot feedback relay

A Cloudflare Worker behind the app's **Send Feedback…** form. The app POSTs
`{title, description, version, edition, os, arch}` to
`https://feedback.seal-shot.com/v1/issues`. The Worker checks the submission and
files it as a GitHub issue in `GITHUB_REPO` (the public `ldeng83/Sealshot`) and
returns the issue's link, which the app shows on its confirmation screen.

The GitHub token exists only as a Worker secret. The app ships no
credentials, and people sending feedback need no GitHub account.

## Safeguards

- **Rate limit:** 5 submissions per IP per minute (`[[ratelimits]]` in `wrangler.toml`).
- **Size limits:** title ≤ 120 characters, description ≤ 10,000, request ≤ 32 KB.
- **No pings:** `@mentions` are broken with a zero-width space, so anonymous
  text can't notify GitHub users or teams.
- **No leaks:** the app never sees GitHub's error details, only a generic message.
- **Labels:** each issue gets the `ISSUE_LABELS` labels. If GitHub rejects a
  label, the issue is filed without it.

## One-time setup

1. **Create a GitHub token** (fine-grained) at
   <https://github.com/settings/personal-access-tokens/new>:
   - Resource owner: `ldeng83`. Repository access: **Only select
     repositories**, then `ldeng83/Sealshot`.
   - Repository permissions: **Issues → Read and write**. Leave everything else
     at "No access".
   - Fine-grained tokens expire (1 year at most). Set a reminder to rotate it.
2. **Create the label** (optional, but it makes issues easy to filter):
   `gh label create feedback -R ldeng83/Sealshot --color 0E8A16 --description "From the in-app form"`
3. **Deploy:**
   ```sh
   cd services/feedback-worker
   npx wrangler@4 login
   npx wrangler@4 secret put GITHUB_TOKEN   # paste the token
   npm run deploy
   ```
   The first deploy also creates `feedback.seal-shot.com`, because the zone is
   already on Cloudflare.
4. **Smoke test:**
   ```sh
   curl -i https://feedback.seal-shot.com/v1/issues \
     -H 'Content-Type: application/json' \
     -d '{"title":"Relay smoke test","description":"Please close me."}'
   ```
   A `201` response means the issue is in the repo.

## Changing where issues go

Edit `GITHUB_REPO` in `wrangler.toml`, update the token's repository access,
and run `npm run deploy`. Installed apps keep working with no update.

## Development

```sh
npm test        # unit tests (node:test, no dependencies)
npm run dev     # local Worker on http://localhost:8787
npx wrangler@4 tail   # live logs from the deployed Worker
```
