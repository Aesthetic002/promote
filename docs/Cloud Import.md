---
tags: [dropbox, google-drive, import, cloudinary, oauth]
date: 2026-08-13
parent: "[[README]]"
---

# Cloud Import

How a user imports a video/photo they already have in **Dropbox** or **Google
Drive** into a post, instead of uploading from device. The imported media lands in
Cloudinary just like a device upload, so the rest of the pipeline is unchanged.

Code: `lib/dropbox/*`, `lib/drive/*`, `app/api/{dropbox,drive}/*`,
`components/cloud-import-picker.tsx`.

---

## Table of Contents

- [[#Model|Model]]
- [[#Connect flow|Connect flow]]
- [[#Listing files|Listing files]]
- [[#Import — two strategies|Import — two strategies]]
- [[#The picker component|The picker component]]
- [[#Scopes and gotchas|Scopes and gotchas]]

---

## Model

An import source is a **`StorageConnection`** (`provider = DROPBOX | GOOGLE_DRIVE`),
kept deliberately separate from `SocialAccount` so a source you import *from* never
leaks into the list of accounts you publish *to*. Tokens are AES-encrypted at rest;
`getValid*Token()` helpers refresh and re-persist them. Unique on `(userId, provider)`.

---

## Connect flow

Standard OAuth per provider:

```mermaid
flowchart LR
    Settings -->|/api/{provider}/connect| Provider[Dropbox / Google]
    Provider -->|callback with code| CB[/api/{provider}/callback]
    CB --> Store[(StorageConnection: encrypted tokens)]
```

- **Dropbox** — app-folder scope, `token_access_type=offline` (so a refresh token is
  issued). Reuses `DROPBOX_APP_KEY` / `DROPBOX_APP_SECRET`.
- **Google Drive** — `drive.readonly`, `access_type=offline`, `prompt=consent`.
  Reuses `GOOGLE_CLIENT_ID` / `GOOGLE_CLIENT_SECRET` (same Google app as login/YouTube).

---

## Listing files

`/api/{provider}/files` returns the user's media files:

- **Dropbox** — `files/list_folder` on the app folder; filters to video/image types.
- **Drive** — `files.list` with a `q` filter for `mimeType contains 'video/'` or
  `'image/'`, `trashed = false`.

---

## Import — two strategies

The two providers import differently, on purpose, to keep server memory low:

### Dropbox — Cloudinary remote-fetch (bytes never touch the server)

`/api/dropbox/import`:

1. `getTemporaryLink(token, path)` → a short-lived direct URL from Dropbox.
2. `uploadRemoteUrl({ url })` → **Cloudinary fetches the file itself** from that URL.

The file's bytes stream Dropbox → Cloudinary directly; the app server only passes a
URL. Cheapest possible path.

### Google Drive — stream through with a size cap

`/api/drive/import`:

1. `downloadFile(token, fileId)` → an `ArrayBuffer` of the file.
2. Guard: reject anything over **200 MB** (`MAX_BYTES`) to protect container memory —
   matches the device-upload cap.
3. `uploadBuffer({ data })` → upload the buffer to Cloudinary.

Drive has no equivalent of Dropbox's public temporary link for arbitrary files, so
the bytes pass through the server; the 200 MB cap bounds the memory hit.

Both routes return the same shape the uploader expects:

```json
{ "mediaUrl": "...", "thumbnailUrl": "...", "mediaType": "VIDEO" | "PHOTO" }
```

---

## The picker component

`components/cloud-import-picker.tsx` is provider-agnostic:

```ts
export type CloudProvider = "dropbox" | "drive";
```

It renders a modal that lists files from the chosen provider, imports the selected
one, and returns `{ mediaUrl, thumbnailUrl, mediaType }` to the post editor — the
same result a device upload produces, so downstream code doesn't care where media
came from.

---

## Scopes and gotchas

> [!warning] Dropbox scopes are baked into the token at connect time
> If you enable `files.metadata.read` / `files.content.read` in the Dropbox app
> **after** a user connected, they must **disconnect and reconnect** — the old token
> doesn't carry the new scopes. Also: those permissions must be **Submitted** on the
> Dropbox Permissions tab, not just checked.

> [!warning] Drive readonly is a sensitive scope
> `drive.readonly` is sensitive; while the Google app is unverified, only Google
> Cloud **test users** can authorize it (same constraint as YouTube).

> [!note] Redirect URIs
> Both providers need their callback URL registered per environment:
> `/api/dropbox/callback` (Dropbox Settings → OAuth 2) and `/api/drive/callback`
> (Google Cloud → Authorized redirect URIs). See [[Deployment#OAuth redirect URIs]].

---

## Cross-references

- [[Cloudinary Upload]] — `uploadRemoteUrl` / `uploadBuffer` internals
- [[Database Schema#StorageConnection]] — the model
- [[Deployment#OAuth redirect URIs]] — callback registration
