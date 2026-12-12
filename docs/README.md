---
tags: [project, promote, nextjs, social-automation, saas, documentation]
date: 2026-08-13
project: insta_automation
status: deployed-on-render
stack: [next.js-16, react-19, prisma-6, postgres, render, tailwind-v4]
---

# Promote — Project Documentation

A multi-tenant social media automation SaaS. Users connect their social accounts,
upload or import a video/photo, generate an AI caption, schedule it on a calendar,
optionally gate it behind email approval, and let the app **auto-publish to
Instagram, Facebook, LinkedIn, and YouTube** at the scheduled time — with a
per-platform "posted/failed" email sent afterward.

> [!info] Started life as an n8n workflow
> The original single-user design lives in `reference/Instagram Reels Automation.json`.
> This app is a SaaS port that adds multi-tenant auth, multi-platform publishing,
> approval flows, calendar scheduling, editor collaboration, cloud-storage import,
> and a polished UI — none of which the n8n free tier could deliver.

> [!note] Naming
> The product is branded **Promote** in the UI. Some older code comments and the
> `schema.prisma` header still say "Anvaya" / "Reels Bot" from earlier iterations —
> those are cosmetic and being phased out. The user-facing name is Promote.

---

## Table of Contents

- [[#Overview|Overview]]
- [[#Stack|Stack]]
- [[#Quick Start|Quick Start]]
- [[#Core Concepts|Core Concepts]]
- [[#Feature Map|Feature Map (deep dives)]]
- [[#Architecture at a Glance|Architecture at a Glance]]
- [[#Post Lifecycle|Post Lifecycle]]
- [[#Environment Variables|Environment Variables]]
- [[#Common Operations|Common Operations]]
- [[#Known Issues and Trade-offs|Known Issues and Trade-offs]]
- [[#Maintenance Cheat Sheet|Maintenance Cheat Sheet]]

---

## Overview

The product solves a sharp pain point for solo creators, small teams, and small
businesses: keeping a consistent posting cadence across several social platforms
without doing it by hand every time. The flow is:

1. **Sign in** with Google.
2. **Connect** one or more social accounts (Instagram, Facebook, LinkedIn, YouTube)
   via each platform's OAuth.
3. **Add media** — upload a video/photo directly to Cloudinary, or import one from
   **Dropbox** or **Google Drive**.
4. **Generate** a caption with Gemini in your configured tone (or write your own).
5. **Pick target accounts** — one post can fan out to several accounts at once.
6. **Schedule** on a calendar (month / week / list views).
7. **Approve** from an email link or the dashboard (or auto-publish).
8. The app **publishes** through each platform's API at the scheduled time, then
   emails a per-platform "posted / failed + permalink" summary.

Editors can collaborate: a creator invites editors into their workspace; editors
prepare drafts but cannot schedule, approve, or publish.

See [[Architecture]] for the system view, [[Editor Role]] for the collaboration model.

---

## Stack

| Layer | Choice | Why |
|---|---|---|
| Framework | Next.js 16 (App Router, RSC, Route Handlers) | Server actions + API routes + auth proxy in one repo |
| UI | React 19 + Tailwind v4 + shadcn/ui (Radix base) | Lean, accessible primitives |
| ORM | Prisma 6.x | Pinned — Prisma 7 broke `new PrismaClient({log:[...]})` |
| DB | PostgreSQL (Render managed; DATABASE_URL is portable) | Standard SQL; swap hosts by changing one env var |
| Auth | NextAuth (Auth.js) v5 + Prisma adapter | Google OAuth, JWT sessions |
| AI | Google Gemini | Free tier covers caption generation comfortably |
| Media | Cloudinary | Direct browser uploads + remote-URL/buffer import bypass server body limits |
| Cloud import | Dropbox + Google Drive | Pull media the user already has in cloud storage |
| Email | Nodemailer (Gmail SMTP), Resend fallback | Approval + published-post emails |
| Hosting | Docker (multi-stage, Next standalone) on **Render** | Persistent server — cron + long uploads work (Vercel could not) |
| Cron | cron-job.org (publish loop + daily token refresh) | Sub-minute publish trigger + a keep-awake side effect on free tier |

See [[Stack and Versioning]] for exact pinned versions and pitfalls.

---

## Quick Start

```powershell
git clone <repo>
cd insta_automation
npm install
cp .env.example .env
# fill .env with your keys (see Environment Variables below)
docker compose up -d          # local Postgres
npx prisma migrate deploy
npx prisma generate
npm run dev
```

> [!warning] Port 4000, not 3000
> Hyper-V on Windows reserves the TCP range 2965–3764. The dev script is pinned to
> `:4000`. See [[Development Setup#Port-issue|the port issue note]].

Open http://localhost:4000, sign in with Google, complete onboarding, connect a
social account from settings.

For a full local setup walk-through see [[Development Setup]].

---

## Core Concepts

### Workspace

A **workspace** is a creator's data scope: their connected social accounts, posts,
preferences, schedule. Editors operate **inside** another creator's workspace.
Every server-side query about posts is scoped by the post owner's `userId`, and
access checks pass through `lib/permissions.ts`. See [[Editor Role]] and
[[Authentication and Authorization]].

### Roles

- **CREATOR** — owns workspace, connects accounts, schedules, approves, publishes.
- **EDITOR** — invited into one or more workspaces, can upload + edit captions,
  **cannot** schedule/publish/approve.

Roles are picked at first sign-in via `/onboarding` and saved on the `User` model.
See [[Editor Role]].

### Social account (any platform)

A connected account is a `SocialAccount` row with a `platform` of `INSTAGRAM`,
`FACEBOOK`, `LINKEDIN`, `PINTEREST`, or `YOUTUBE`. Tokens are AES-encrypted at rest.
A user can connect several accounts across platforms. See [[Database Schema#SocialAccount]].

### Post + targets

The `Post` is the central object. For multi-account publishing, each chosen
account gets a `PostTarget` row so success/failure is tracked **per target**. See
[[#Post Lifecycle]] and [[Database Schema#Post]].

### Cloud storage (import source, not a publish target)

`StorageConnection` (Dropbox / Google Drive) is deliberately kept separate from
`SocialAccount` so an import source never leaks into the publishing flow. See
[[Cloud Import]].

### Approval mode

Per-creator preference: `AUTO` (publish without asking), `EMAIL` (send a signed-link
approval email), `MANUAL` (queue in dashboard, no email). See [[Approval Flow]].

---

## Feature Map

Each feature has a dedicated note for deep mechanics:

- [[Architecture]] — system overview, request flow, data flow
- [[Authentication and Authorization]] — NextAuth + Prisma adapter, JWT strategy, permission helpers, route protection
- [[Database Schema]] — every Prisma model field-by-field
- [[Publishing]] — the fan-out router, per-platform adapters, PostTarget tracking, published email
- [[Instagram Publishing]] — Meta OAuth, granular_scopes fallback, container/poll/publish pipeline
- [[Cloud Import]] — Dropbox + Google Drive OAuth and media import into Cloudinary
- [[Caption Generation]] — Gemini integration, system prompt, preferences-driven tone
- [[Cloudinary Upload]] — signed direct uploads, remote/buffer import, thumbnail trick
- [[Approval Flow]] — HMAC tokens, email template, state transitions
- [[Editor Role]] — many-to-many assignments, workspace switching, permission UX
- [[Scheduling and Cron]] — cron-job.org publish loop + daily refresh, atomic queue claim
- [[Deployment]] — Render deploy, env mapping, OAuth dashboard updates, custom domain
- [[Development Setup]] — local dev quirks, Hyper-V port issue, debugging cron

---

## Architecture at a Glance

```mermaid
flowchart LR
    subgraph Browser
        UI[Next.js client]
    end
    subgraph Render
        App[Next.js app + route handlers]
        Proxy[Auth.js proxy]
    end
    subgraph External
        Cloudinary[Cloudinary]
        Meta[Meta Graph API]
        LinkedIn[LinkedIn API]
        YouTube[YouTube Data v3]
        Gemini[Gemini]
        Email[Gmail SMTP / Resend]
        Cloud[Dropbox / Google Drive]
        CJ[cron-job.org]
    end
    Postgres[(Render Postgres)]

    UI -->|sign in| App
    UI -->|signed direct upload| Cloudinary
    App -->|import media| Cloud
    App --> Postgres
    App --> Gemini
    App --> Email
    App -->|publish| Meta
    App -->|publish| LinkedIn
    App -->|publish| YouTube
    CJ -->|every ~1 min: publish loop| App
    CJ -->|daily: refresh tokens| App
```

Full request flow + data flow lives in [[Architecture]].

---

## Post Lifecycle

```mermaid
stateDiagram-v2
    [*] --> DRAFT: add media + outline
    DRAFT --> CAPTION_PENDING: generate caption (Gemini)
    CAPTION_PENDING --> DRAFT: caption saved
    DRAFT --> SCHEDULED: schedule, mode=AUTO
    DRAFT --> PENDING_APPROVAL: schedule, mode=EMAIL or MANUAL
    PENDING_APPROVAL --> SCHEDULED: approve via email or dashboard
    PENDING_APPROVAL --> REJECTED: reject
    REJECTED --> DRAFT: edit + retry
    SCHEDULED --> PUBLISHING: cron picks due post
    PUBLISHING --> POSTED: all targets succeed
    PUBLISHING --> FAILED: publish error (retryCount < MAX_RETRIES retries)
    FAILED --> SCHEDULED: retry button (creator only)
    POSTED --> [*]
```

For multi-account posts, each `PostTarget` carries its own `TargetStatus`
(`PENDING → PUBLISHING → POSTED/FAILED`); the parent `Post` is `POSTED` when its
targets resolve. See [[Database Schema#PostStatus]] and the logic in
[`/api/cron/publish`](../app/api/cron/publish/route.ts) and [`lib/publish/index.ts`](../lib/publish/index.ts).

---

## Environment Variables

Full reference: [[Environment Variables]]. Quick lookup:

| Var | Used by | Required? |
|---|---|---|
| `DATABASE_URL` | Prisma | yes (injected by Render blueprint in prod) |
| `AUTH_URL` / `NEXTAUTH_URL` | NextAuth (public origin) | yes in prod — must be the live URL |
| `AUTH_TRUST_HOST` | NextAuth behind a proxy | yes in prod (`true`) |
| `NEXTAUTH_SECRET` | NextAuth | yes |
| `GOOGLE_CLIENT_ID` / `GOOGLE_CLIENT_SECRET` | Sign-in + Drive + YouTube | yes |
| `META_APP_ID` / `META_APP_SECRET` / `META_GRAPH_VERSION` | IG + FB | yes |
| `LINKEDIN_CLIENT_ID` / `LINKEDIN_CLIENT_SECRET` | LinkedIn | for LinkedIn |
| `DROPBOX_APP_KEY` / `DROPBOX_APP_SECRET` | Dropbox import | for Dropbox |
| `GEMINI_API_KEY` | Caption | yes |
| `CLOUDINARY_CLOUD_NAME` / `_API_KEY` / `_API_SECRET` | Media | yes |
| `SMTP_HOST` / `SMTP_PORT` / `SMTP_USER` / `SMTP_PASS` / `SMTP_FROM` | Email (primary) | recommended |
| `RESEND_API_KEY` / `RESEND_FROM_EMAIL` | Email (fallback) | optional |
| `CRON_SECRET` | Cron auth | yes |
| `APPROVAL_TOKEN_SECRET` | Email approval HMAC | yes |
| `ENCRYPTION_KEY` | Tokens at rest (AES-256) | yes — must match across deploys |

> [!danger] ENCRYPTION_KEY must never change after the first token is stored
> All persisted access/refresh tokens are encrypted with this key. Rotating it
> makes every existing connection unreadable until users reconnect.

---

## Common Operations

### Run a fresh migration (local)
```powershell
npx prisma migrate dev --name <descriptive_name>
```

### Apply migrations to the production (Render) DB
```powershell
$env:DATABASE_URL="postgresql://…render-external…/promote"
npx prisma migrate deploy
```
The runtime image ships no Prisma CLI, so migrations run from your machine against
the Render DB. See [[Deployment#Run database migrations]] and `RENDER_DEPLOY.md`.

### Inspect the DB
```powershell
npx prisma studio
```

### Trigger the publish cron manually
```powershell
$secret = (Get-Content .env | ?{$_ -match '^CRON_SECRET='}) -replace '^CRON_SECRET="?([^"]+)"?.*','$1'
Invoke-RestMethod -Headers @{Authorization="Bearer $secret"} `
  https://promote.jayree.io/api/cron/publish
```
A healthy response is `{ at: ..., results: [] }` (empty = nothing due).

### Reset a stuck post
```sql
UPDATE "Post" SET status = 'SCHEDULED', "retryCount" = 0, "errorMessage" = NULL WHERE id = '...';
```

---

## Known Issues and Trade-offs

- **Free hosting caveats (Render).** The free web service spins down after ~15 min
  idle (~30–50s cold start); the free Postgres is deleted after 90 days. The
  every-few-minutes cron ping keeps the service awake as a side effect. See
  [[Deployment]] and [[Scheduling and Cron]].
- **Meta App Review** for `instagram_content_publish` is required before non-test
  users can connect IG. See [[Instagram Publishing#App Review]].
- **YouTube sensitive scope.** `youtube.upload` requires the connecting user to be
  a Google Cloud **test user** while the app is unverified. See [[Publishing]].
- **Email deliverability.** Over Gmail SMTP the `From` must match the authenticated
  account. The Resend fallback's sandbox sender only reaches the Resend account
  owner until a domain is verified. See [[Approval Flow#Resend domain]].
- **No retry backoff on FAILED cron runs** — fails to status `FAILED` with a
  counter; the manual retry button on the post detail page restarts publishing.
- **Caption length not enforced** — platforms have caption limits we don't truncate.

---

## Maintenance Cheat Sheet

| Task | Where to look |
|---|---|
| Add a new sidebar nav item | `app/(app)/layout.tsx` `NavItem` calls |
| Tweak the AI caption prompt | `lib/gemini/caption.ts` |
| Adjust cron retry behavior | `app/api/cron/publish/route.ts` `MAX_RETRIES` |
| Add a publish platform | `lib/publish/index.ts` `dispatchToAccount` switch + a `lib/publish/<platform>.ts` adapter + `Platform` enum |
| Change published/approval email design | `lib/email/templates.ts` |
| Add a new post status | `prisma/schema.prisma` `PostStatus` + UI badge maps |
| Add another cloud import source | `lib/<provider>/` + `app/api/<provider>/*` + `StorageProvider` enum |
| Bump Meta API version | env `META_GRAPH_VERSION` |
