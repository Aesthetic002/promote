---
tags: [database, prisma, schema, models]
date: 2026-08-13
parent: "[[README]]"
---

# Database Schema

All Prisma models, enums, and relations. The source of truth is
`prisma/schema.prisma`; this note explains intent. Regenerate the client after any
edit (`npx prisma generate`) and create a migration (`npx prisma migrate dev`).

---

## Table of Contents

- [[#Entity Overview|Entity Overview]]
- [[#User|User]]
- [[#Account / Session|Account / Session (NextAuth)]]
- [[#SocialAccount|SocialAccount]]
- [[#StorageConnection|StorageConnection]]
- [[#Post|Post]]
- [[#PostTarget|PostTarget]]
- [[#Preferences|Preferences]]
- [[#EditorAssignment|EditorAssignment]]
- [[#ApprovalToken|ApprovalToken]]
- [[#SheetConnection|SheetConnection (deferred)]]
- [[#Enums|Enums]]
- [[#Migrations|Migrations]]

---

## Entity Overview

```mermaid
erDiagram
    User ||--o{ SocialAccount : owns
    User ||--o{ StorageConnection : owns
    User ||--o{ Post : owns
    User ||--|| Preferences : has
    User ||--o{ EditorAssignment : "creator/editor"
    SocialAccount ||--o{ Post : "legacy single-account"
    SocialAccount ||--o{ PostTarget : "multi-account target"
    Post ||--o{ PostTarget : "fans out to"
    Post ||--o{ ApprovalToken : "email approval"
```

Two publishing paths coexist:
- **Legacy single-account** — `Post.socialAccountId` points at one account.
- **Multi-account (current)** — the post has one **`PostTarget`** per chosen
  account, each tracked independently.

The cron worker uses `PostTarget` rows when present and falls back to the legacy
single-account path otherwise.

---

## User

Identity + role. `role` is `null` until the user completes `/onboarding`; `onboarded`
gates access to the app. Relations fan out to social accounts, storage connections,
posts, preferences, and both sides of the editor relationship.

Key fields: `email` (unique), `role` (`CREATOR | EDITOR | null`), `onboarded`.

---

## Account / Session (NextAuth)

Standard Auth.js Prisma-adapter tables (`Account`, `Session`, `VerificationToken`).
`Account` holds the Google OAuth linkage. Sessions use the **JWT** strategy, so the
`Session` table is present for adapter compatibility but not the primary session
store. See [[Authentication and Authorization]].

---

## SocialAccount

A connected account on **any** publish platform (replaces the old IG-only
`IgAccount`).

| Field | Purpose |
|---|---|
| `platform` | `INSTAGRAM \| FACEBOOK \| LINKEDIN \| PINTEREST \| YOUTUBE` |
| `accountId` | platform-specific id (IG business id, FB page id, LinkedIn URN, channel id) |
| `accessToken` | **encrypted** access token |
| `refreshToken` | **encrypted** refresh token (YouTube/Google; null for Meta's long-lived tokens) |
| `pageId` | Meta: the FB Page id (IG publishing needs the page token) |
| `tokenExpiresAt` | for refresh scheduling |
| `disconnectedAt` | soft-disconnect marker |

Unique on `(userId, platform, accountId)`. See [[Publishing]] and
[[Instagram Publishing]].

---

## StorageConnection

A cloud source the user imports media **from** — deliberately separate from
`SocialAccount` so it never enters the publishing flow.

| Field | Purpose |
|---|---|
| `provider` | `DROPBOX \| GOOGLE_DRIVE` |
| `accessToken` / `refreshToken` | **encrypted**; Drive uses refresh tokens |
| `accountId` / `displayName` | connected identity, for display |

Unique on `(userId, provider)`. See [[Cloud Import]].

---

## Post

The central object. One row per planned post.

| Field group | Fields |
|---|---|
| Ownership | `userId`, `socialAccountId?` (legacy), `platform?` |
| Media | `mediaType` (`VIDEO \| PHOTO \| CAROUSEL`), `mediaUrl`, `mediaUrls[]`, `thumbnailUrl` |
| Content | `source` (`UPLOAD \| SHEET`), `outline`, `caption?` |
| State | `status` (see [[#Enums]]), `scheduledAt?`, `postedAt?` |
| Publish artifacts | `platformPostId?`, `platformUrl?` |
| Legacy IG | `igContainerId?`, `igMediaId?`, `igPermalink?` (kept for old rows) |
| Failure | `retryCount`, `errorMessage?` |

Indexed on `(userId, status)` and `(status, scheduledAt)` — the latter is what the
cron query filters on. `socialAccountId` is `null` until the creator picks target
accounts at scheduling time.

---

## PostTarget

One row per social account a post publishes to — the mechanism for multi-account
fan-out and **per-target** success/failure.

| Field | Purpose |
|---|---|
| `postId` / `socialAccountId` | the pairing (unique together) |
| `status` | `TargetStatus`: `PENDING \| PUBLISHING \| POSTED \| FAILED` |
| `platformPostId` / `platformUrl` | per-platform result |
| `errorMessage` | per-target failure detail |

See [[Publishing]] for how the router walks these.

---

## Preferences

Per-user settings (one row per user). `captionTone`, `hashtagCount`, `approvalMode`
(`AUTO \| EMAIL \| MANUAL`), `defaultSlots` (JSON schedule slots), `systemPrompt`
(caption-prompt override). Drives [[Caption Generation]] and [[Approval Flow]].

---

## EditorAssignment

Many-to-many creator↔editor link. `status` (`PENDING \| ACCEPTED \| DECLINED`),
`initiatedBy` (`CREATOR \| EDITOR`). Unique on `(creatorId, editorId)`. See
[[Editor Role]].

---

## ApprovalToken

Backs the email-approval action links. Rows carry `action` (`APPROVE \| REJECT \|
EDIT`), a unique `token`, `expiresAt`, and `usedAt`. Note the actual email links use
**HMAC-signed stateless tokens** ([[Approval Flow#HMAC Tokens]]); this table exists
for auditability / one-time-use enforcement.

---

## SheetConnection (deferred)

Google Sheet ingestion source (`sheetId`, column mappings). Modeled and migrated but
the sheet-sync feature is not wired into the current UI. `PostSource.SHEET` and the
`sheetRow*` fields on `Post` exist for it.

---

## Enums

| Enum | Values |
|---|---|
| `UserRole` | CREATOR, EDITOR |
| `Platform` | INSTAGRAM, FACEBOOK, LINKEDIN, PINTEREST, YOUTUBE |
| `StorageProvider` | DROPBOX, GOOGLE_DRIVE |
| `MediaType` | VIDEO, PHOTO, CAROUSEL |
| `PostSource` | UPLOAD, SHEET |
| `PostStatus` | DRAFT, CAPTION_PENDING, PENDING_APPROVAL, SCHEDULED, PUBLISHING, POSTED, REJECTED, FAILED |
| `TargetStatus` | PENDING, PUBLISHING, POSTED, FAILED |
| `ApprovalMode` | AUTO, EMAIL, MANUAL |
| `ApprovalAction` | APPROVE, REJECT, EDIT |
| `AssignmentStatus` | PENDING, ACCEPTED, DECLINED |
| `AssignmentInitiator` | CREATOR, EDITOR |

---

## Migrations

Nine migrations in `prisma/migrations/`, notable ones:

- `20260509113032_init` — original schema
- `20260510003649_editor_role_and_assignments` — editor collaboration
- `20260609130048_add_business_profile_and_media_library` — (template-era)
- `20260615120000_remove_template_feature` — **drops** the Remotion render tables/enums
- `20260623120000_add_storage_connection` — Dropbox/Drive import
- `20260623150000_add_youtube_platform` — YouTube on the `Platform` enum

> [!note] Reversible feature history
> A Remotion video-render "studio" was added, shipped, then cleanly removed —
> including dropping its tables/enums in `remove_template_feature`. A fresh DB
> creates then drops those tables in milliseconds while replaying history.

> [!important] Binary targets
> The generator sets `binaryTargets = ["native", "debian-openssl-3.0.x"]` so the
> Prisma query engine binary resolves both on Windows dev and in the Linux
> (OpenSSL 3) production container. Missing the second target throws
> `PrismaClientInitializationError` in prod.
