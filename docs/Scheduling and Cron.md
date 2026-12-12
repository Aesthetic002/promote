---
tags: [cron, scheduling, queue, render, cron-job-org]
date: 2026-08-13
parent: "[[README]]"
---

# Scheduling and Cron

How scheduled posts get picked up and published, why both cron jobs run on an
external pinger, and how the queue claim works without Redis.

---

## Table of Contents

- [[#Two Cron Jobs|Two Cron Jobs]]
- [[#Publish Loop|Publish Loop]]
- [[#Token Refresh|Token Refresh]]
- [[#Atomic claim|Atomic claim]]
- [[#Auth|Auth]]
- [[#Local Testing|Local Testing]]
- [[#Failure Handling|Failure Handling]]
- [[#Interval and Free-Tier Hours|Interval and Free-Tier Hours]]

---

## Two Cron Jobs

Both run on **cron-job.org** (external). Render's built-in cron can't run
sub-minute, and running both externally keeps the setup uniform.

| Cron | Schedule | Purpose |
|---|---|---|
| `/api/cron/publish` | every few minutes | claim due posts and publish them |
| `/api/cron/refresh-tokens` | daily | extend soon-to-expire OAuth tokens |

Both endpoints take the same **bearer auth** and are safe to call repeatedly.

> [!info] Why external, not on-host
> The publish loop wants near-real-time granularity so posts go out close to their
> scheduled minute. cron-job.org delivers that for free, and on Render's free plan
> the ping doubles as a keep-awake so the service doesn't cold-start.

---

## Publish Loop

```mermaid
flowchart LR
    CJ[cron-job.org] -->|Bearer CRON_SECRET| Endpoint[/api/cron/publish]
    Endpoint --> DB[(Postgres)]
    Endpoint --> Router[lib/publish fan-out]
    Router --> Platforms[IG / FB / LinkedIn / YouTube]
```

### Setup

1. Sign up at https://cron-job.org (free, no card).
2. Create a cronjob:
   - URL: `https://<host>/api/cron/publish`
   - Schedule: every few minutes (see [[#Interval and Free-Tier Hours]])
3. Advanced → Headers → add `Authorization: Bearer <CRON_SECRET>` (the same value as
   in Render's env vars).
4. Save and enable.

Runs show up in cron-job.org's **History** tab and in **Render → Logs**
(`[cron/publish]` prefix).

### What the endpoint does

`app/api/cron/publish/route.ts`:

1. Authorize (bearer header or `?secret=`).
2. Find due posts: `status = SCHEDULED`, `scheduledAt <= now`, `retryCount < MAX_RETRIES`,
   ordered by `scheduledAt`, `take: MAX_PER_RUN`.
3. Atomically **claim** each (see [[#Atomic claim]]).
4. Publish: if the post has `PostTarget` rows → `publishPostToTargets` (multi-account
   fan-out); else the legacy single-account `publishPost`.
5. On success → `POSTED` + permalink and a published-post email; on error → `FAILED`
   with `retryCount++`.

See [[Publishing]] for the fan-out router.

---

## Token Refresh

`/api/cron/refresh-tokens`, daily. Refreshes any connected account whose
`tokenExpiresAt` is near (or null):

```ts
const due = await db.socialAccount.findMany({
  where: {
    disconnectedAt: null,
    OR: [{ tokenExpiresAt: { lte: cutoff } }, { tokenExpiresAt: null }],
  },
});
```

Each token is decrypted, refreshed via the platform's grant (Meta's
`fb_exchange_token` extends ~60 days; Google/YouTube uses the stored refresh token),
re-encrypted, and saved. Per-account try/catch — one bad token doesn't stop the rest.

See [[Instagram Publishing#Token Refresh]] for Meta protocol details.

---

## Atomic claim

The crucial bit — a **Postgres-as-queue** claim, no Redis needed:

```ts
const claimed = await db.post.updateMany({
  where: { id: post.id, status: "SCHEDULED" },  // status filter is the lock
  data: { status: "PUBLISHING", errorMessage: null },
});
if (claimed.count === 0) {
  results.push({ id: post.id, status: "skipped" });
  continue;
}
```

```mermaid
sequenceDiagram
    participant T1 as Cron run #1
    participant T2 as Cron run #2 (overlapping)
    participant DB

    T1->>DB: findMany SCHEDULED & due
    T2->>DB: findMany SCHEDULED & due
    Note over T1,T2: Both see post P
    T1->>DB: updateMany P WHERE status=SCHEDULED
    DB-->>T1: count=1 (won the race)
    T2->>DB: updateMany P WHERE status=SCHEDULED
    DB-->>T2: count=0 (already PUBLISHING)
    T2->>T2: skip P
    T1->>Router: publish
```

Standard SQL `UPDATE ... WHERE` is atomic, so two overlapping runs can't both claim
the same post. Constraints:

```ts
const MAX_PER_RUN = 5;   // cap posts published per invocation
const MAX_RETRIES = 3;   // give up on chronic failures
```

`maxDuration = 300` on the route allows long publishes (YouTube upload) — a Render
persistent server has no serverless timeout, unlike Vercel.

---

## Auth

`isAuthorized(request)` accepts:

```
Authorization: Bearer <CRON_SECRET>     // header (cron-job.org)
?secret=<CRON_SECRET>                   // query param (browser testing)
```

The query-param fallback makes manual firing from a browser easy. **Keep the secret
secret** — anyone with it can trigger publishing.

---

## Local Testing

### Fire once
```powershell
$secret = (Get-Content .env | ?{$_ -match '^CRON_SECRET='}) -replace '^CRON_SECRET="?([^"]+)"?.*','$1'
Invoke-RestMethod -Headers @{Authorization="Bearer $secret"} `
  http://localhost:4000/api/cron/publish
```

### Poll loop (approximate production cadence)
```powershell
while ($true) {
  try {
    $r = Invoke-RestMethod -Headers @{Authorization="Bearer $secret"} `
         http://localhost:4000/api/cron/publish
    if ($r.results.Count -gt 0) { Write-Host "[$(Get-Date -Format HH:mm:ss)] $($r.results | ConvertTo-Json -Compress)" }
  } catch { Write-Host "tick failed: $_" }
  Start-Sleep -Seconds 60
}
```

---

## Failure Handling

```ts
catch (err) {
  await db.post.update({
    where: { id: post.id },
    data: { status: "FAILED", retryCount: { increment: 1 }, errorMessage: message.slice(0, 1000) },
  });
}
```

- After `MAX_RETRIES` (3), the cron stops touching the post
  (`retryCount: { lt: MAX_RETRIES }` filter).
- The post detail page shows a creator-only **Retry publish** button.
- The error message is surfaced inline on the post detail page.

> [!tip] No exponential backoff yet
> Failures retry on the next tick while `retryCount < 3`. A backoff
> (`lastFailedAt + 2^retryCount * interval <= now`) is a clean future improvement.

---

## Interval and Free-Tier Hours

On Render's free plan the service spins down after ~15 min idle, and you get
**750 instance-hours/month**. A **1-minute** publish cron keeps the service awake
24/7 ≈ **744 h/month** — right at the ceiling.

**Recommended:** run the publish cron every **~10 minutes**. Posts publish within
10 minutes of schedule (fine for this use case), the service still stays warm enough
to avoid most cold starts, and you stay comfortably under 750 hours.

| Service | Plan | Use |
|---|---|---|
| cron-job.org | Free | 2 cronjobs |
| Render web | Free | 750 instance-hours/mo |
| Render Postgres | Free | expires after 90 days |

---

## Cross-references

- [[Publishing]] — the fan-out router and per-platform adapters
- [[Instagram Publishing#Publish Pipeline]] — the IG container/poll/publish steps
- [[Approval Flow]] — what gates `SCHEDULED` from publishing
- [[Deployment#Crons]] — production setup checklist
