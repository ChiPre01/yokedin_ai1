# Discover: Firestore rules

Discover reads `ai_characters` documents whose `visibility` is `public`. Until
the rules below are published, that query is denied and the Discover feed shows
its "Discover is unavailable" state. Nothing was deployed by the coding agent;
these rules are for you to review and publish.

## What the rules must allow

| Action | Who | Condition |
| --- | --- | --- |
| Read a character | signed-in user | the character is public, or the reader owns it |
| Create a character | signed-in user | `ownerUid` equals their uid, and it starts private |
| Update a character | its owner | cannot change `ownerUid` to someone else |
| Delete a character | its owner | - |
| Anything else | nobody | denied |

An imported character is a **new document** owned by the importer
(`addFromDiscover` writes `ownerUid = my uid`, `visibility = private`, and an
empty `referenceKeys` / `portraitReferenceKeys`). That is why the original
owner deleting or privatising their character cannot affect an imported copy,
and why the original owner's private reference photographs are never copied.

## Rules block

Merge this into your existing Firestore rules. It is deliberately a single
match block so it cannot replace or weaken rules for other collections.

```
rules_version = '2';

service cloud.firestore {
  match /databases/{database}/documents {

    // ... your existing rules for users/{uid}/..., chats, calls, etc. ...

    match /ai_characters/{characterId} {
      // Public characters are readable by any signed-in creator; private ones
      // only by their owner.
      allow read: if request.auth != null
        && (resource.data.visibility == 'public'
            || resource.data.ownerUid == request.auth.uid);

      allow create: if request.auth != null
        && request.resource.data.ownerUid == request.auth.uid
        && request.resource.data.visibility == 'private'
        && request.resource.data.name is string
        && request.resource.data.name.size() > 0
        && request.resource.data.name.size() <= 120;

      allow update: if request.auth != null
        && resource.data.ownerUid == request.auth.uid
        && request.resource.data.ownerUid == request.auth.uid;

      allow delete: if request.auth != null
        && resource.data.ownerUid == request.auth.uid;
    }
  }
}
```

## How to publish them

1. Open <https://console.firebase.google.com/> and choose the **yokedin-806c2**
   project.
2. In the left menu choose **Firestore Database → Rules**.
3. Copy your current rules into a text file first (so you can restore them).
4. Paste the `match /ai_characters/{characterId} { ... }` block above inside
   the existing `match /databases/{database}/documents { ... }` block, next to
   your other collections.
5. Click **Publish**. The rules take effect within a minute.
6. Open Yoked In → AI Universe → Discover, share a character from its detail
   screen (the public/private toggle in the app bar), and confirm it appears.

You can also deploy from a terminal if you have the Firebase CLI logged in:

```powershell
cd C:\Users\USER\Desktop\yoked_in
firebase deploy --only firestore:rules
```

That last command only works after the block has been merged into a
`firestore.rules` file referenced by `firebase.json`. This repository does not
currently contain a `firestore.rules` file, which is why the console route
above is the safe default: it cannot accidentally replace rules for the rest of
the app.

## Notes

- The Discover query filters on `visibility == 'public'` only, and sorts in the
  app, so no composite index is needed.
- Documents saved before Discover existed have no `visibility` field. They are
  private (`resource.data.visibility == 'public'` is false) and never appear in
  Discover, which is the intended behaviour.
- Portrait images live in Cloudflare R2 and are public URLs. Importing a
  character reuses that URL; it does not copy or expose the owner's private
  `referenceKeys`.
