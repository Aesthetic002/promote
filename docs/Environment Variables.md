---
tags: [environment, configuration, secrets, env-vars]
date: 2026-08-13
parent: "[[README]]"
---

# Environment Variables

Every env var the app reads, what it's for, where to get it, and what happens if
it's missing.

---

## Table of Contents

- [[#Quick Reference|Quick Reference]]
- [[#Database|Database]]
- [[#Auth / Public URL|Auth / Public URL]]
- [[#Google (login + Drive + YouTube)|Google (login + Drive + YouTube)]]
- [[#Meta / Instagram + Facebook|Meta / Instagram + Facebook]]
- [[#LinkedIn|LinkedIn]]
- [[#Dropbox|Dropbox]]
- [[#Gemini|Gemini]]
- [[#Cloudinary|Cloudinary]]
- [[#Email|Email]]
- [[#Secrets|Secrets]]
- [[#Generation Commands|Generation Commands]]

---

## Quick Reference

| Var | Required | Used in |
|---|---|---|
| `DATABASE_URL` | yes | Prisma (all DB access) — in prod injected by the Render blueprint |
| `AUTH_URL` | yes in prod | public origin for OAuth `redirect_uri` (`lib/origin.ts`) |
| `NEXTAUTH_URL` | yes in prod | same public origin (kept in sync with `AUTH_URL`) |
| `AUTH_TRUST_HOST` | yes in prod | `true` — trust the proxy host header |
| `NEXTAUTH_SECRET` | yes | NextAuth JWT signing |
| `GOOGLE_CLIENT_ID` / `GOOGLE_CLIENT_SECRET` | yes | login + Drive + YouTube |
| `META_APP_ID` / `META_APP_SECRET` | yes | IG + FB OAuth + publishing |
| `META_GRAPH_VERSION` | optional | defaults to `v23.0` |
| `LINKEDIN_CLIENT_ID` / `LINKEDIN_CLIENT_SECRET` | for LinkedIn | LinkedIn OAuth + publishing |
| `DROPBOX_APP_KEY` / `DROPBOX_APP_SECRET` | for Dropbox | Dropbox import |
| `GEMINI_API_KEY` | yes | Caption generation |
| `CLOUDINARY_CLOUD_NAME` / `_API_KEY` / `_API_SECRET` | yes | media upload + import |
| `SMTP_HOST` / `SMTP_PORT` / `SMTP_USER` / `SMTP_PASS` / `SMTP_FROM` | recommended | email (primary transport) |
| `RESEND_API_KEY` / `RESEND_FROM_EMAIL` | optional | email (fallback) |
| `CRON_SECRET` | yes | Cron endpoint auth |
| `APPROVAL_TOKEN_SECRET` | yes | HMAC signing of approval URLs |
| `ENCRYPTION_KEY` | yes | AES-256 of tokens at rest |

---

## Database

```bash
DATABASE_URL="postgresql://user:password@host/dbname?sslmode=require"
```

- **Local:** your local Postgres (see `docker-compose.yml`).
- **Prod (Render):** injected automatically from the managed Postgres by the
  blueprint (`fromDatabase`). **Do not set it manually** in Render.
- **Running migrations against Render** uses the DB's **External** connection string
  in a shell var (see [[Deployment#Run database migrations]]).

If missing → Prisma fails immediately at any DB operation.

---

## Auth / Public URL

```bash
AUTH_URL="https://promote.jayree.io"
NEXTAUTH_URL="https://promote.jayree.io"
AUTH_TRUST_HOST="true"
NEXTAUTH_SECRET="..."          # any random 32-byte base64
```

> [!danger] On Render you MUST set AUTH_URL/NEXTAUTH_URL
> Behind Render's TLS-terminating proxy, `request.url` resolves to the internal
> container address (`0.0.0.0:PORT`). `lib/origin.ts` (`getPublicOrigin`) reads
> `AUTH_URL` / `NEXTAUTH_URL` to build correct OAuth `redirect_uri`s. If unset (or an
> empty string), OAuth breaks with `redirect_uri` errors. This is the opposite of the
> old Vercel advice ("omit in prod") — Vercel auto-detected; Render does not.

- No trailing slash. Use your custom domain if you have one.
- `AUTH_TRUST_HOST=true` is required so Auth.js trusts the proxied host header.
- `NEXTAUTH_SECRET` signs the session JWT; rotating it invalidates all sessions.

---

## Google (login + Drive + YouTube)

```bash
GOOGLE_CLIENT_ID="...apps.googleusercontent.com"
GOOGLE_CLIENT_SECRET="GOCSPX-..."
```

One Google OAuth client serves **three** flows — sign-in, Google Drive import, and
YouTube publishing. Authorized redirect URIs:

```
https://<host>/api/auth/callback/google
https://<host>/api/drive/callback
https://<host>/api/youtube/callback
```

> [!warning] Sensitive scopes need test users
> `drive.readonly` and `youtube.upload` are sensitive. While the app is unverified,
> only accounts added under **OAuth consent screen → Audience → Test users** can
> authorize them. Add yourself there or Drive/YouTube connect is blocked.

---

## Meta / Instagram + Facebook

```bash
META_APP_ID="..."
META_APP_SECRET="..."
META_GRAPH_VERSION="v23.0"      # optional
```

- developers.facebook.com → your App → Settings → Basic. App type **Business**.
- Products: **Facebook Login** + **Instagram Graph API**.
- Valid OAuth Redirect URIs: `https://<host>/api/instagram/callback` and
  `https://<host>/api/facebook/callback`.

See [[Instagram Publishing#OAuth Connect Flow]].

---

## LinkedIn

```bash
LINKEDIN_CLIENT_ID="..."
LINKEDIN_CLIENT_SECRET="..."
```

- linkedin.com/developers → your app → Auth.
- Authorized redirect URL: `https://<host>/api/linkedin/callback`.

---

## Dropbox

```bash
DROPBOX_APP_KEY="..."
DROPBOX_APP_SECRET="..."
```

- dropbox.com/developers/apps → your app → **Settings** tab → OAuth 2 → Redirect URIs:
  `https://<host>/api/dropbox/callback`.
- **Permissions** tab: enable `files.metadata.read` + `files.content.read` and
  **Submit**. Scopes are baked into the token at connect time — changing them means
  reconnecting. See [[Cloud Import#Scopes and gotchas]].

---

## Gemini

```bash
GEMINI_API_KEY="..."
```

From https://aistudio.google.com/app/apikey. If missing → caption generation throws
clearly. See [[Caption Generation]].

---

## Cloudinary

```bash
CLOUDINARY_CLOUD_NAME="djgs90vay"     # public, appears in URLs
CLOUDINARY_API_KEY="..."              # sent to browser in the signing response
CLOUDINARY_API_SECRET="..."           # SECRET — server-only, never ship to client
CLOUDINARY_UPLOAD_PRESET=""           # reserved, not currently used
```

> [!danger] CLOUDINARY_API_SECRET is server-only
> The signing endpoint returns `apiKey` (safe) but never `apiSecret`. Never return
> `process.env.CLOUDINARY_API_SECRET` across a client/server boundary.

See [[Cloudinary Upload]].

---

## Email

Two transports; the app picks based on whether `SMTP_HOST` is set (`lib/email/resend.ts`).

```bash
# Primary: Gmail SMTP (recommended)
SMTP_HOST="smtp.gmail.com"
SMTP_PORT="587"
SMTP_USER="you@gmail.com"
SMTP_PASS="<16-char Gmail app password>"
SMTP_FROM="Promote <you@gmail.com>"   # From MUST match SMTP_USER

# Fallback: Resend (used only if SMTP_HOST is unset)
RESEND_API_KEY="re_..."
RESEND_FROM_EMAIL="Promote <onboarding@resend.dev>"
```

- Gmail requires the `From` to match the authenticated account, so the app prefers
  `SMTP_FROM`/`SMTP_USER` when SMTP is active.
- The Gmail app password requires 2-Step Verification and is shown **once** at
  creation (https://myaccount.google.com/apppasswords) — strip its spaces.
- Resend's sandbox sender only delivers to the Resend account owner until a domain is
  verified. See [[Approval Flow#Resend domain]].

---

## Secrets

```bash
CRON_SECRET="..."              # Bearer token for /api/cron/*
APPROVAL_TOKEN_SECRET="..."    # HMAC key for /approve/[token]
ENCRYPTION_KEY="..."           # AES-256 key for tokens at rest
```

All three are 32-byte base64 random values.

| Secret | Rotation effect |
|---|---|
| `CRON_SECRET` | safe to rotate; update the cron-job.org header |
| `APPROVAL_TOKEN_SECRET` | rotation invalidates all in-flight approval emails |
| `ENCRYPTION_KEY` | **rotation makes every stored token unreadable** — users must reconnect. See [[Instagram Publishing#Token security]] |

If missing → the respective subsystem throws clearly at first use.

---

## Generation Commands

### Random 32-byte base64 (PowerShell)
```powershell
[Convert]::ToBase64String((1..32 | %{[byte](Get-Random -Max 256)}))
```

### Random 32-byte base64 (bash)
```bash
openssl rand -base64 32
```

### Inspect what's set without exposing values (PowerShell)
```powershell
Get-Content .env | ForEach-Object {
  if ($_ -match '^([A-Z_]+)=(.*)$') {
    $key = $Matches[1]; $val = $Matches[2].Trim('"').Trim("'")
    "{0,-25} length={1}" -f $key, $val.Length
  }
}
```

---

## Cross-references

- [[Deployment#Env Var Mapping]] — what Render sets vs. what you set
- `RENDER_DEPLOY.md` — the deploy checklist at the repo root
- [[Instagram Publishing#Token security]] — why `ENCRYPTION_KEY` is special
- [[Approval Flow#Resend domain]] — email sender choices
