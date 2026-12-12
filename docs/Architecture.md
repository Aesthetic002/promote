---
tags: [architecture, system-design, promote]
date: 2026-08-13
parent: "[[README]]"
---

# Architecture

How Promote is composed: services, data flow, request paths.

---

## Table of Contents

- [[#High-Level Diagram|High-Level Diagram]]
- [[#Request Path - Sign-in|Request Path: Sign-in]]
- [[#Request Path - Upload|Request Path: Upload]]
- [[#Request Path - Schedule + Auto-publish|Request Path: Schedule + Auto-publish]]
- [[#Where Data Lives|Where Data Lives]]
- [[#Edge vs Node Boundary|Edge vs Node Boundary]]
- [[#Why These Choices|Why These Choices]]

---

## High-Level Diagram

```mermaid
flowchart TB
    subgraph Client["Browser"]
        UI[React UI]
    end

    subgraph Render["Render (Next.js 16, persistent Node server)"]
        Proxy[Auth.js proxy / auth check]
        SSR[Server Components & Route Handlers]
    end

    subgraph DB["Render Postgres"]
        Users[(User, Account, Session)]
        Posts[(Post, PostTarget, SocialAccount, Preferences)]
        Storage[(StorageConnection)]
        Assignments[(EditorAssignment)]
    end

    subgraph Ext["External services"]
        CL[Cloudinary]
        MG[Meta Graph API]
        LI[LinkedIn API]
        YT[YouTube Data v3]
        GM[Google Gemini]
        EM[Gmail SMTP / Resend]
        Cloud[Dropbox / Google Drive]
        CJ[cron-job.org]
    end

    UI -->|HTTP| Proxy
    Proxy --> SSR
    SSR <--> DB
    UI -->|signed direct upload| CL
    SSR -->|import media| Cloud
    SSR --> MG
    SSR --> LI
    SSR --> YT
    SSR --> GM
    SSR --> EM
    CJ -->|publish loop + daily refresh, bearer auth| SSR
```

---

## Request Path - Sign-in

```mermaid
sequenceDiagram
    actor User
    participant Browser
    participant Vercel as Next.js Server
    participant Google
    participant DB as Neon Postgres
    participant Edge as Edge Proxy

    User->>Browser: visit /
    Browser->>Vercel: GET / (RSC)
    Vercel-->>Browser: landing page
    User->>Browser: click "Continue with Google"
    Browser->>Vercel: POST / (form action)
    Vercel->>Vercel: signInWithGoogle() server action
    Vercel-->>Browser: 302 → Google OAuth
    Browser->>Google: authorize
    Google-->>Browser: 302 → /api/auth/callback/google
    Browser->>Vercel: GET /api/auth/callback/google
    Vercel->>Google: exchange code → tokens
    Vercel->>DB: upsert User + Account (Prisma adapter)
    Vercel-->>Browser: set JWT cookie, 302 → /dashboard
    Browser->>Vercel: GET /dashboard
    Vercel->>Edge: middleware check JWT
    Edge-->>Vercel: ok
    Vercel->>DB: load user role + onboarding state
    alt onboarded == false
        Vercel-->>Browser: 302 → /onboarding
    else
        Vercel-->>Browser: dashboard HTML
    end
```

The proxy uses a **separate lightweight config** (`auth.config.ts`) without the Prisma adapter — kept split for compatibility with Auth.js's proxy/middleware execution. The full server-side `auth()` function uses the database-backed config from `auth.ts`. On Render everything runs in one persistent Node server (no Vercel edge network), but the config split is retained. See [[Authentication and Authorization#Edge vs Node split]].

---

## Request Path - Upload

```mermaid
sequenceDiagram
    actor User
    participant UI as Browser
    participant API as Next.js API
    participant CL as Cloudinary
    participant DB as Postgres

    User->>UI: drag video + outline → submit
    UI->>API: POST /api/upload/sign
    API->>API: auth() check, generate publicId
    API->>API: SHA-1 sign(folder, public_id, timestamp)
    API-->>UI: { uploadUrl, signature, apiKey, ... }
    UI->>CL: POST FormData(file + signed params) directly
    Note over UI,CL: XHR with progress events
    CL-->>UI: secure_url
    UI->>API: POST /api/posts {videoUrl, thumbnailUrl, outline}
    API->>API: resolveActiveCreator() (cookie or self)
    API->>API: canEditCreatorWorkspace() check
    API->>DB: insert Post(status=DRAFT)
    API-->>UI: 200
    UI->>UI: router.push(/posts)
```

The video bytes never touch our server on device uploads. (Cloud imports from Dropbox/Drive follow a different path — see [[Cloud Import]].) Direct-to-Cloudinary keeps large media off the app server regardless of host.

Thumbnail is derived purely from a Cloudinary URL transform — no extra request, no extra storage. See [[Cloudinary Upload#Thumbnail trick]].

---

## Request Path - Schedule + Auto-publish

```mermaid
sequenceDiagram
    actor User
    participant UI
    participant API
    participant DB
    participant RS as Resend
    participant Inbox as User's Email
    actor Recipient
    participant CJ as cron-job.org
    participant Meta

    User->>UI: pick datetime + click Schedule
    UI->>API: POST /api/posts/[id]/schedule
    API->>DB: load Preferences.approvalMode
    alt mode == AUTO
        API->>DB: status=SCHEDULED, scheduledAt=T
    else mode == EMAIL
        API->>DB: status=PENDING_APPROVAL, scheduledAt=T
        API->>API: signApprovalToken() x3 (approve/reject/edit)
        API->>RS: send email
        RS->>Inbox: deliver
    else mode == MANUAL
        API->>DB: status=PENDING_APPROVAL
    end

    Recipient->>Inbox: open email, click "Approve"
    Inbox->>API: GET /approve/<token>
    API->>API: verifyApprovalToken() (HMAC + expiry)
    API->>DB: status=SCHEDULED

    loop every minute
        CJ->>API: GET /api/cron/publish (Bearer CRON_SECRET)
        API->>DB: claim due posts (atomic updateMany)
        loop each due post
            API->>API: decrypt page token
            API->>Meta: POST /{ig}/media (container)
            loop poll
                API->>Meta: GET /{container}?fields=status_code
            end
            API->>Meta: POST /{ig}/media_publish
            Meta-->>API: media_id
            API->>Meta: GET /{media_id}?fields=permalink
            API->>DB: status=POSTED, igPermalink=...
        end
    end
```

> [!note] The diagram shows the Instagram path
> The publish step is now a **fan-out router**: for a multi-account post the cron
> calls `publishPostToTargets`, which walks each `PostTarget` and dispatches to the
> right platform adapter (IG / FB / LinkedIn / YouTube). The IG container/poll/publish
> shown here is one adapter. See [[Publishing]].

See [[Approval Flow]] for token mechanics, [[Scheduling and Cron]] for the queue claim pattern, [[Publishing]] for the fan-out router, and [[Instagram Publishing]] for Meta Graph specifics.

---

## Where Data Lives

| Entity | Where | Why |
|---|---|---|
| User identity, sessions | Postgres (NextAuth Prisma adapter) | Session JWT-encoded but User+Account rows persisted for audit & multi-provider readiness |
| Posts, targets, social accounts, preferences | Postgres | Core state |
| Access/refresh tokens (social + storage) | Postgres, **encrypted with AES-256-GCM** | Token theft → posting on user's behalf, treated as secret at rest |
| Approval tokens | Stateless — HMAC-signed | No DB lookup; token IS the auth |
| Videos/photos | Cloudinary | Heavy bytes; their CDN delivers to each platform during publish |
| Email templates | In-source HTML strings | Simple, versioned with code |

---

## Edge vs Node Boundary

Next.js supports two runtimes, and the Auth.js config is split accordingly. On
Render the whole app runs in one persistent **Node** server (no separate edge
network), but the split is kept because the Auth.js proxy config must stay free of
the Prisma adapter:

```mermaid
flowchart LR
    subgraph EdgeRuntime["Edge Runtime"]
        proxy[proxy.ts]
        authcfg[auth.config.ts]
    end
    subgraph NodeRuntime["Node Runtime"]
        routes[All API routes]
        layouts[All RSC pages/layouts]
        authfull[auth.ts + Prisma adapter]
        cron[Cron handlers]
    end

    proxy -.uses.-> authcfg
    routes -.uses.-> authfull
    layouts -.uses.-> authfull
```

**Why split:** the Auth.js proxy runs on every request and must not pull in the
Prisma adapter (which can't run in the edge/proxy context). So `auth.config.ts`
exports a lightweight config (providers + JWT callbacks); `auth.ts` extends it with
the Prisma adapter for full DB-backed sign-in. See
[[Authentication and Authorization#Edge vs Node split]].

---

## Why These Choices

| Decision | Alternative | Why we picked this |
|---|---|---|
| **Postgres-as-queue** for scheduling | Redis + BullMQ | Avoid extra infra. Atomic `updateMany` with status filter prevents double-claim. Scales to thousands of users before becoming a bottleneck. |
| **JWT sessions** with Prisma adapter | Database sessions | The Auth.js proxy can't talk to Prisma; JWT is verifiable without a DB hit. User + Account rows still persist via the adapter. |
| **Direct browser → Cloudinary** | Through the app server | Keeps large media off the app process (and off any host's request-body/timeout limits). |
| **HMAC-signed approval tokens** | DB rows for tokens | Stateless; recipients act without sign-in; no token-cleanup job. |
| **Meta long-lived (60d) tokens** | Short-lived re-auth flow | Single OAuth flow per user; daily refresh cron extends in place. |
| **Cron via cron-job.org** | On-host cron | Render's built-in cron can't run sub-minute; the external pinger is free, reliable, and doubles as a keep-awake on the free plan. See [[Scheduling and Cron]]. |
| **Persistent server (Render)** | Serverless (Vercel) | Serverless breaks the sub-minute cron and long uploads (YouTube/Drive). A persistent Node server keeps both working. |
| **Granular_scopes fallback** | Block sign-in flow | Meta's new Business Login Flow returns no Pages from `/me/accounts`; we discover them from `debug_token`. See [[Instagram Publishing#granular_scopes fallback]]. |

---

## Cross-references

- [[README]] — top-level overview
- [[Authentication and Authorization]] — full auth + permissions detail
- [[Database Schema]] — model definitions
- [[Instagram Publishing]] — Meta Graph mechanics
- [[Scheduling and Cron]] — cron-job.org wiring
