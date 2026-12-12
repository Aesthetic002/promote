---
tags: [deployment, render, docker, oauth, production]
date: 2026-08-13
parent: "[[README]]"
---

# Deployment

Step-by-step production deploy on **Render.com** with the right OAuth + cron +
email setup. Render runs the repo's Dockerfile as a **persistent** web service, so
the ~1-minute cron, YouTube resumable upload, and Drive streaming import all work.

> [!info] Why not Vercel
> Vercel's serverless model breaks two things this app depends on: the sub-minute
> publish cron, and long-running upload flows (function timeouts). Render (or any
> persistent-container host) is required. `RENDER_DEPLOY.md` at the repo root is the
> canonical checklist; this note explains the reasoning behind each step.

---

## Table of Contents

- [[#Prerequisites|Prerequisites]]
- [[#Deploy Steps|Deploy Steps]]
- [[#Env Var Mapping|Env Var Mapping]]
- [[#Run database migrations|Run database migrations]]
- [[#OAuth redirect URIs|OAuth redirect URIs]]
- [[#Custom domain|Custom domain]]
- [[#Crons|Crons]]
- [[#Email|Email]]
- [[#Smoke Test|Smoke Test]]
- [[#Free-tier gotchas|Free-tier gotchas]]
- [[#Rollback|Rollback]]

---

## Prerequisites

- GitHub account with the repo pushed
- Render account (free tier works for a demo)
- All `.env` values working locally (use [[Environment Variables]] as the checklist)
- Cloudinary, Gemini, Meta, Google, LinkedIn, Dropbox — provisioned during local dev

---

## Deploy Steps

```mermaid
flowchart LR
    A[Push to GitHub] --> B[New -> Blueprint on Render]
    B --> C[Render reads render.yaml: web service + Postgres]
    C --> D[Fill secret env vars]
    D --> E[Get Render URL]
    E --> F[Set AUTH_URL / NEXTAUTH_URL]
    F --> G[Run prisma migrate deploy against Render DB]
    G --> H[Update OAuth redirect URIs]
    H --> I[Point cron-job.org at Render]
    I --> J[Smoke test]
```

### 1. Push to GitHub

`render.yaml` is committed at the repo root. Render reads it as a **Blueprint**.

### 2. Create the Blueprint

- https://dashboard.render.com → **New → Blueprint**
- Connect the repo → Render detects `render.yaml` and proposes a **web service**
  (`promote`) + a **Postgres** (`promote-db`)
- Click **Apply**. Render creates the DB and starts the first Docker build (~5–8 min).
  It will fail its first health check until env vars are set — expected; continue.

### 3. Fill the secret env vars

In the `promote` service → **Environment**, set every var marked `sync: false` in
the blueprint. See [[#Env Var Mapping]]. Render injects `DATABASE_URL` from the
managed Postgres automatically — **do not set it yourself.**

### 4. Set the app URL

Render assigns a URL like `https://promote-xxxx.onrender.com` (the suffix is random
if the base name is taken). Once you have it, set both:

```
AUTH_URL=https://promote-xxxx.onrender.com
NEXTAUTH_URL=https://promote-xxxx.onrender.com
```

No trailing slash. Save → the service redeploys. Until this is right, every OAuth
`redirect_uri` is wrong — see [[Authentication and Authorization#Common Failure Modes]].

---

## Env Var Mapping

| Var | Set by | Notes |
|---|---|---|
| `DATABASE_URL` | **blueprint** (`fromDatabase`) | never set manually |
| `PORT` / `HOSTNAME` / `NODE_ENV` | blueprint | fixed values |
| `AUTH_URL` / `NEXTAUTH_URL` | **you** | the live Render (or custom-domain) URL |
| `AUTH_TRUST_HOST` | blueprint | `true` — required behind Render's proxy |
| `NEXTAUTH_SECRET` | you | random 32-byte base64 |
| `GOOGLE_CLIENT_ID` / `GOOGLE_CLIENT_SECRET` | you | login + Drive + YouTube |
| `META_APP_ID` / `META_APP_SECRET` | you | IG + FB |
| `META_GRAPH_VERSION` | blueprint | `v23.0` |
| `LINKEDIN_CLIENT_ID` / `LINKEDIN_CLIENT_SECRET` | you | LinkedIn |
| `DROPBOX_APP_KEY` / `DROPBOX_APP_SECRET` | you | Dropbox import |
| `GEMINI_API_KEY` | you | captions |
| `CLOUDINARY_*` | you | media |
| `SMTP_HOST` / `SMTP_PORT` | blueprint | `smtp.gmail.com` / `587` |
| `SMTP_USER` / `SMTP_PASS` / `SMTP_FROM` | you | Gmail + app password; From must match User |
| `RESEND_API_KEY` / `RESEND_FROM_EMAIL` | you | fallback only |
| `CRON_SECRET` / `APPROVAL_TOKEN_SECRET` / `ENCRYPTION_KEY` | you | app secrets |

> [!danger] ENCRYPTION_KEY parity
> If you migrate data from another DB, the key must be identical or stored tokens
> become unreadable. With a fresh DB, any value works — but users must reconnect
> their social accounts. See [[Instagram Publishing#Token security]].

---

## Run database migrations

Render does **not** run migrations automatically — the slim runtime image ships no
Prisma CLI. From your machine, against the Render Postgres (copy its **External
Connection String** from the DB page):

```powershell
$env:DATABASE_URL="postgresql://…render-external…/promote"
npx prisma migrate deploy
```

This creates all tables + enums. Re-run it after any future schema change. A fresh
Render DB with no tables makes every DB-backed route return **500** — running the
migrations is what fixes it.

---

## OAuth redirect URIs

Each provider must allow the Render callback URLs. Replace `<host>` with your live
host (Render URL or custom domain):

**Google Cloud Console** (Credentials → OAuth client → Authorized redirect URIs):
```
https://<host>/api/auth/callback/google
https://<host>/api/drive/callback
https://<host>/api/youtube/callback
```

**Meta** (Facebook Login → Valid OAuth Redirect URIs):
```
https://<host>/api/instagram/callback
https://<host>/api/facebook/callback
```

**LinkedIn** (Auth → Authorized redirect URLs):
```
https://<host>/api/linkedin/callback
```

**Dropbox** (App console → Settings → OAuth 2 → Redirect URIs):
```
https://<host>/api/dropbox/callback
```

> [!tip] YouTube test users
> While the Google app is unverified, `youtube.upload` (a sensitive scope) only
> works for accounts added under **OAuth consent screen → Audience → Test users**.
> Add yourself there or YouTube connect is blocked.

---

## Custom domain

Render → the service → **Settings → Custom Domains → Add Custom Domain**. Render
shows a **CNAME** to create at your registrar (e.g. `promote` →
`promote-xxxx.onrender.com`). Add it, click **Verify**, and Render auto-issues a
free TLS certificate.

**After the domain verifies and loads**, update `AUTH_URL` / `NEXTAUTH_URL` to the
custom domain and add the custom-domain callback URLs to every provider above.
Keep the `onrender.com` entries until the domain is proven, then remove them.

> [!warning] Cloudflare DNS
> Set the record to **DNS only** (grey cloud). The orange proxy blocks Render's
> certificate challenge.

---

## Crons

Both cron jobs run on **cron-job.org** (Render's built-in cron can't run
sub-minute). Point them at the live host, keeping the auth header:

```
https://<host>/api/cron/publish          (publish loop; every few minutes)
https://<host>/api/cron/refresh-tokens   (token refresh; daily)
Header: Authorization: Bearer <CRON_SECRET>
```

See [[Scheduling and Cron]] for the queue-claim and interval reasoning.

---

## Email

Primary transport is **Gmail SMTP** (nodemailer): set `SMTP_HOST=smtp.gmail.com`,
`SMTP_PORT=587`, `SMTP_USER=<gmail>`, `SMTP_PASS=<16-char app password>`,
`SMTP_FROM=Promote <same gmail>`. The From **must** match the authenticated Gmail.

If `SMTP_HOST` is unset, the app falls back to **Resend** — whose sandbox sender
only delivers to the Resend account owner until you verify a domain. See
[[Approval Flow#Resend domain]].

---

## Smoke Test

On the live URL after deploy:

1. **Sign-in** — visit `/`, sign in with Google → lands on `/onboarding`.
2. **Onboarding** — pick Creator → `/dashboard`.
3. **Connect** — Settings → connect a social account → redirect returns cleanly.
4. **Add media** — `/posts/new`, upload or import from Dropbox/Drive.
5. **Caption** — generate with Gemini.
6. **Targets + schedule** — pick account(s), schedule ~3 min out, approve if EMAIL mode.
7. **Cron publishes** — status flips to `POSTED`; the published-post email arrives.
8. **Refresh cron** — `curl -H "Authorization: Bearer <CRON_SECRET>" https://<host>/api/cron/refresh-tokens`.

If a step fails, check **Render → Logs** for `[ig-callback]`, `[cron/publish]`,
`[publish]`, `[generate-caption]` prefixes.

---

## Free-tier gotchas

- **Web service spins down** after ~15 min idle (~30–50s cold start). The cron ping
  keeps it awake.
- **Free Postgres is deleted after 90 days** and its data is unrecoverable. To
  resume: create a new free Postgres, repoint `DATABASE_URL`, re-run
  `prisma migrate deploy`, and reconnect social accounts. For a permanent free DB,
  move to Neon (`DATABASE_URL` swap only — the domain and code are unchanged).
- **750 instance-hours/month.** A 1-minute cron keeps the service awake 24/7 (~744h)
  — right at the limit. Use a longer interval (e.g. 10 min) to stay comfortably under.

---

## Rollback

Render keeps deploy history: the service's **Events** → pick a previous successful
deploy → **Rollback**. Database migrations are **not** reverted by this — the schema
is additive, so a rollback is safe against a newer DB. Avoid rolling back across a
destructive migration.

---

## Cross-references

- `RENDER_DEPLOY.md` — the canonical step-by-step checklist at the repo root
- [[Environment Variables]] — full env var reference
- [[Scheduling and Cron]] — cron-job.org setup
- [[Instagram Publishing#App Review]] — Meta review process
- [[Authentication and Authorization]] — OAuth wiring + proxy origin handling
