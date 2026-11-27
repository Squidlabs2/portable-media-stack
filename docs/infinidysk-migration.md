# InfiniDysk migration

Recorded: September 24, 2026

## Purpose

InfiniDysk replaces NZBDAV as the production downloader component in this portable media stack. The change is intentionally image-only at the installed-stack boundary so existing deployments can retain their current configuration, Arr wiring, paths, and dedicated Tailscale topology.

Upstream migration reference: https://www.infinidysk.com/getting-started/migration/

## What changed

The `nzbdav` Compose service now uses:

```text
ghcr.io/infinidysk/infinidysk:latest
```

The service includes the InfiniDysk `/healthz` healthcheck. User-facing setup text, installer prompts, status output, and bootstrap-data documentation refer to InfiniDysk.

## What intentionally did not change

These existing identifiers and paths remain the compatibility contract for installed stacks:

- Compose service and profile: `nzbdav`
- Container name suffix: `_nzbdav`
- Enable/configuration keys: `ENABLE_NZBDAV` and `NZBDAV_*`
- Persistent configuration path: `${NZBDAV_CONFIG}` mounted at `/config`
- Internal service port: `3000`
- Arr downloader target: `nzbdav:3000` outside shared namespaces, or `127.0.0.1:3000` in the shared Tailscale namespace
- Downloads and completed-item layout: `/downloads/nzbdav-completed/<category>`
- Read-only library mount: `${MEDIA_PATH}:/media:ro`
- Existing bootstrap-data variable names and SAB-compatible Arr client configuration

Do not rename these during an InfiniDysk image migration. Renaming them together would move state locations, change Docker DNS/profile resolution, and make rollback ambiguous.

## Existing-stack upgrade procedure

1. Inspect the deployed checkout with `git status --short`; do not overwrite or discard local configuration changes.
2. Record the current image and the exact host directory mounted at `/config`.
3. Stop the downloader before creating a restorable archive of its config directory, including any SQLite `-wal` and `-shm` files. Keep the archive owner-readable only.
4. Update the repository to the InfiniDysk change and validate rendered Compose before starting containers:

   ```bash
   docker compose -f compose.yml --profile nzbdav config --quiet
   ```

   In `tailscale-funnel` mode, validate the merged files with a temporary process-only value for `TAILSCALE_STACK_AUTHKEY`; never save a placeholder in `.env`.

5. Pull and recreate the resolved stack through the normal stack command. Do not use `docker compose down -v`.
6. Wait for the downloader healthcheck to become healthy before applying or changing application configuration.

InfiniDysk migrates compatible existing state in `/config` on first startup. Treat the migration as potentially irreversible until the backup and validation steps are complete.

## Post-upgrade verification

Verify all of the following before considering the migration complete:

- The `nzbdav` service is running and healthy.
- The InfiniDysk UI loads on port `3000` through the stack's intended private access path.
- Existing Usenet providers, WebDAV settings, and the SAB-compatible API key are present.
- Radarr and Sonarr still reach the configured SAB-compatible client.
- `/downloads/nzbdav-completed/movies` and `/downloads/nzbdav-completed/tv` exist and are visible to the Arr containers.
- Queue and history behave normally for a controlled test.
- Jellyfin can play one known-good library item that exercises the existing virtual-media path, if the deployment uses one.

A successful image pull or a running container alone is not sufficient evidence that application-state migration succeeded.

## New installations

For new deployments, choose the standard InfiniDysk preset. The setup wizard and documentation use the InfiniDysk name, but the generated `.env` continues to use the legacy `ENABLE_NZBDAV` and `NZBDAV_*` key names for consistency with the Compose and automation contract.

For path details, SAB-compatible Arr configuration, and privacy boundaries, see `docs/nzbdav.md`.
