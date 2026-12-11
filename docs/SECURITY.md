# Security Notes

## Advisory: postgres-meta exposed through Kong (fixed in migration 0012)

### Affected deployments

Self-hosted Docker deployments (`make prod-docker`, `make prod-docker-no-caddy`)
built from a version of this repo that has a `/pg/` route in `docker/kong.yml`.

`docker/kong.yml` routed `/pg/` to postgres-meta with no authentication.
Caddy forwards `/supabase/*` to Kong. As a result,
`https://<your-domain>/supabase/pg/query` accepted arbitrary SQL from anyone
and ran it as a database superuser. With superuser SQL an attacker can read
`auth.users` (emails and password hashes) and every secret in the database. An
attacker can also run OS commands inside the `db` container (`COPY ... FROM PROGRAM`).

A second, related issue: `0001_foundation.sql` granted `supabase_admin` and
`supabase_auth_admin` to `authenticator`. A JWT signed with your `JWT_SECRET`
that has `"role": "supabase_admin"` would run as a superuser through `/rest/v1`.

### The fix

- `docker/kong.yml` no longer routes to postgres-meta.
- The `meta` service only runs in development (`docker-compose.dev.yml`).
- Migration `0012_security_hardening.sql`:
  - revokes the extra role memberships from `authenticator`
  - restores `is_admin()` and re-enables RLS on all app tables
  - revokes access to the backdoor objects that are known from one incident.
    The objects are kept, not dropped, so you can do forensics.

### Check if you were compromised

Run these on the server:

```bash
# Kong logs: any request to /pg/ from outside is an attack
docker compose logs kong | grep -E '"(GET|POST) /pg/'

# SQL-exec backdoor functions and unknown tables in public
docker compose exec -T db psql -U postgres -d postgres -c \
  "SELECT p.proname, pg_get_userbyid(p.proowner) AS owner, p.prosecdef
   FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
   WHERE n.nspname = 'public' AND pg_get_functiondef(p.oid) ILIKE '%EXECUTE%';"

# is_admin() must query admin_users, not "RETURN true"
docker compose exec -T db psql -U postgres -d postgres -c \
  "SELECT pg_get_functiondef('public.is_admin()'::regprocedure);"

# Tables in public with RLS off
docker compose exec -T db psql -U postgres -d postgres -c \
  "SELECT relname FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
   WHERE n.nspname = 'public' AND c.relkind = 'r' AND NOT c.relrowsecurity;"
```

When migration 0012 runs, it logs `WARNING: SECURITY: ...` for each item it
had to repair. A warning means that the database was tampered with.

### If you were compromised

Migration 0012 closes the known entry points. It does not clean a
compromised database. A superuser can persist in many ways, such as
functions, triggers, event triggers, roles, `ALTER SYSTEM` and files in the
data directory. Do these steps in this order:

1. Block `/supabase/pg/` at your reverse proxy immediately, or take the site offline.
2. Keep evidence: `docker compose logs > incident-logs.txt`, a `pg_dump` of the
   full database, and `docker export atlasp2p-db > db-container.tar`.
3. Rotate every secret: `POSTGRES_PASSWORD`, `JWT_SECRET`, then generate new
   `SUPABASE_ANON_KEY` and `SUPABASE_SERVICE_ROLE_KEY` from it. Rotate SMTP
   credentials, API keys and anything else in `.env` or in `admin_settings`.
4. Rebuild the database on a new volume. Restore only application data
   (for example `nodes`, `node_profiles` and `verified_nodes`) from a dump
   that you have reviewed. Do not restore functions, roles or unknown tables
   from the compromised database.
5. Remove the old `meta` container: `docker rm -f atlasp2p-meta`.
6. Check the host itself. Look for unknown processes, cron jobs and SSH keys,
   and for outbound connections from containers.
7. Tell your users that their emails and password hashes were exposed, and
   force a password reset.

## Hardening in migration 0013 and the web app

- Database functions that change data or do heavy work (`update_admin_setting`,
  `calculate_*node_metrics`, `save_network_snapshot`) are executable by
  `service_role` only.
- RLS write policies no longer let a user skip the API's checks:
  - tip configs require a verified owner
  - profiles and API keys are written by the server only
  - the anonymous insert on `tips` is gone
  - new verifications must start as `pending`
- `rateLimit()` now really limits: it uses the service-role client, because
  `rate_limits` is service-role only.
- Client IP comes from `getClientIP()`. Caddy drops `CF-Connecting-IP` unless
  the request comes from a Cloudflare range, so a client cannot spoof its IP
  during node verification.
- The server never connects to private, loopback or link-local addresses
  during node registration or `http_file` verification.
- `/api/alerts/process` and `/api/cron/snapshots` fail closed. They accept
  `ALERTS_PROCESS_KEY` / `CRON_SECRET` or the service role key.
- Avatar file extensions come from the image's magic bytes, not from the file name.
- API responses no longer include raw database error messages.

### Report a vulnerability

Open a private security advisory on the GitHub repository. Do not open a public issue.
