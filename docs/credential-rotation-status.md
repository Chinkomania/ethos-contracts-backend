# Credential Rotation Status (gitleaks allowlisted commits)

This record tracks credentials referenced by historical commit allowlist entries in `.gitleaks.toml`.

## Local-dev Postgres credential pair (#688)

- Credential pair: local-dev Postgres credentials previously committed in `docker-compose.yml` (historical commits only; not present in current tree).
- Allowlisted commits:
  - `d4dfd88a587f8b49a83161a1959e536fda083771`
  - `8373192cc47075de678550f7aff6ef88eccc0c98`
- Rotation status: **NOT CONFIRMED** (no evidence of external/non-laptop usage rotation recorded in this repo).
- Owner: **Security/Platform maintainers (TBD assignee)** — responsible for confirming whether any non-local environment used the exposed pair and rotating if needed.
- Expiry for allowlist exception: **2026-06-30** (or earlier once rotation is confirmed).
- Required action:
  1. Confirm whether the credential pair was ever used outside a local laptop/dev environment.
  2. If used outside local dev, rotate credentials in all affected environments and record date/evidence here.
  3. Once rotation is confirmed (or confirmed never used outside local dev and accepted), remove the SHA allowlist entries from `.gitleaks.toml` and update this record.

Status last reviewed: 2026-12-23
