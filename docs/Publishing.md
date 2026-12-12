---
tags: [publishing, multi-platform, fan-out, adapters, email]
date: 2026-08-13
parent: "[[README]]"
---

# Publishing

How one post fans out to several social accounts across platforms, how each
platform adapter works, and how the per-platform result email is sent.

Code: `lib/publish/index.ts` (router) + `lib/publish/<platform>.ts` (adapters).

---

## Table of Contents

- [[#Two publish paths|Two publish paths]]
- [[#The fan-out router|The fan-out router]]
- [[#Per-platform adapters|Per-platform adapters]]
- [[#Post-level status roll-up|Post-level status roll-up]]
- [[#Published email|Published email]]
- [[#Adding a platform|Adding a platform]]

---

## Two publish paths

| Path | Function | When |
|---|---|---|
| **Multi-account (current)** | `publishPostToTargets(postId)` | the post has `PostTarget` rows (creator picked one or more accounts) |
| **Legacy single-account** | `publishPost(postId)` | old posts / a post with only `socialAccountId` set |

The cron worker prefers targets when present and falls back to the legacy path
([[Scheduling and Cron#Publish Loop]]).

---

## The fan-out router

`publishPostToTargets` walks every `PostTarget` for the post:

```mermaid
flowchart TD
    Start[publishPostToTargets] --> Load[load post + targets]
    Load --> Loop{for each target}
    Loop --> Claim[claim target: PENDING/FAILED -> PUBLISHING]
    Claim -->|count=0| Skip[already in flight — skip]
    Claim -->|count=1| Dispatch[dispatchToAccount by platform]
    Dispatch -->|ok| MarkPosted[target POSTED + permalink]
    Dispatch -->|throw| MarkFailed[target FAILED + errorMessage]
    MarkPosted --> Loop
    MarkFailed --> Loop
    Loop --> Rollup[roll up post status]
    Rollup --> Email[send published email best-effort]
```

Key properties:

- **Per-target claim.** Each target is claimed with an atomic
  `updateMany(status in [PENDING, FAILED] -> PUBLISHING)`, the same
  Postgres-as-queue lock used for posts. Two overlapping runs can't double-publish.
- **Isolation.** A single target's error is caught and recorded on that target
  (`TargetStatus.FAILED` + `errorMessage`); it never aborts the other targets.
- **Best-effort email.** Emailing is fire-and-forget (`void sendPublishedEmail(...)`)
  so an email problem never fails a publish.

---

## Per-platform adapters

`dispatchToAccount` switches on `SocialAccount.platform` and hands each adapter a
normalized payload (`mediaUrls`, `mediaType`, `caption`).

| Platform | Adapter | Notes |
|---|---|---|
| `INSTAGRAM` | `publishToInstagram` | needs the IG business id + page token; container/poll/publish. See [[Instagram Publishing]] |
| `FACEBOOK` | `publishToFacebook` | uses `pageId` (falls back to `accountId`) |
| `LINKEDIN` | `publishToLinkedIn` | posts as the author URN stored in `accountId` |
| `PINTEREST` | `publishToPinterest` | resolves a board id (`displayName` "board:" prefix, else first board) |
| `YOUTUBE` | `publishToYouTube` | resumable upload; Shorts auto-detected. Refreshes the Google token via the stored refresh token |

All tokens are stored **encrypted**; adapters decrypt at call time. See
[[Instagram Publishing#Token security]].

> [!note] YouTube specifics
> Title = first line of the caption (capped ~100 chars); description = caption; the
> upload is tagged `#Shorts` unless the caption contains `#long`. `youtube.upload` is
> a sensitive Google scope — while the app is unverified, only Google Cloud **test
> users** can connect.

---

## Post-level status roll-up

After the loop, the parent `Post` is updated:

```ts
const anyPosted = results.some((r) => r.status === "posted");
await db.post.update({
  where: { id: postId },
  data: { status: anyPosted ? "POSTED" : "FAILED", postedAt: anyPosted ? new Date() : undefined },
});
```

So a post is `POSTED` if **at least one** target succeeded; individual failures
remain visible on their `PostTarget` rows and in the email.

---

## Published email

On success the creator gets a per-platform summary (best-effort). Built in
`sendPublishedEmail` + `publishedEmailHtml` (`lib/email/templates.ts`), it includes:

- the post outline + caption + thumbnail
- one row per target: platform, account name, **posted / failed**, and the permalink

Because there's no request context in the cron worker, the email's app-URL comes from
`AUTH_URL` / `NEXTAUTH_URL` (env), not from the request. **Keep `AUTH_URL` set** or
email links point at the fallback host. Transport is Gmail SMTP (or Resend fallback)
— see [[Approval Flow#Email Template]] and [[Deployment#Email]].

---

## Adding a platform

1. Write `lib/publish/<platform>.ts` exporting a `publishTo<Platform>(...)` that
   returns `{ platformPostId, platformUrl }`.
2. Add a `case` in `dispatchToAccount` (`lib/publish/index.ts`).
3. Add the value to the `Platform` enum in `prisma/schema.prisma` + migrate.
4. Add the platform to the hand-typed `Platform` unions in
   `components/social-account-picker.tsx`, `app/(app)/settings/page.tsx`, and
   `components/platform-preview.tsx` (label/color/icon maps).
5. Add the OAuth connect/callback routes under `app/api/<platform>/`.

> [!warning] The enum lives in two worlds
> `Platform` is both a Prisma enum **and** hand-typed string unions in several
> components. Adding a platform to only the schema causes type errors until the
> unions are updated too.

---

## Cross-references

- [[Instagram Publishing]] — the deepest adapter (Meta OAuth + container pipeline)
- [[Scheduling and Cron]] — what invokes the router
- [[Database Schema#PostTarget]] — the target model
- [[Approval Flow]] — what must resolve before a post reaches SCHEDULED
