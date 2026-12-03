# Cortex backend (Supabase)

Broadcasts published questions to **all** users.

```
iOS app (no SDK, URLSession) ──► Supabase (Postgres + Auth)
```

The iOS app talks to Supabase over plain REST (no extra Swift packages). Until
you fill in `Cortex/Backend/SupabaseConfig.swift`, the app runs fully
offline/local and none of this is used.

---

## 1. Create the Supabase project

1. Create a project at supabase.com.
2. SQL Editor → run **`setup_all.sql`** (the complete schema in one file).
3. Settings → API → copy the **Project URL** and **anon** key into
   `Shared/Backend/SupabaseConfig.swift`, then rebuild the app.

## 2. Create the admin user

1. Authentication → Users → **Add user** (your email + password). This is what
   you'll type into the app's **Cloud sync** screen.
2. Copy that user's **UID**, then in SQL Editor:
   ```sql
   insert into public.admins (id) values ('<YOUR-USER-UID>');
   ```
   Only this user can publish content (enforced by RLS).

---

## How it works in the app

- **Every launch**: the app pulls any new rows from `content` (so published
  questions appear for everyone).
- **Admin → Cloud sync**: sign in with the admin user.
- **Admin → Bulk import → "Publish to all users"**: sends the pasted JSON to
  `content`.

### Notes
- The `anon` key is safe to ship. **Never** put the `service_role` key in the
  app — it lives only in Supabase secrets.
