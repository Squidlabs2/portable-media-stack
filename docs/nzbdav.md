# InfiniDysk Notes

InfiniDysk is the preferred downloader-style component for this stack. It is the maintained drop-in successor to NZBDAV and speaks a SAB-compatible API, so Radarr and Sonarr may still show the download-client implementation/name as `SABnzbd`. That is expected: the endpoint should point at InfiniDysk, not the real SABnzbd container.

## Migration compatibility

The Compose service name, `ENABLE_NZBDAV`/`NZBDAV_*` setting names, `/config` directory, internal port `3000`, and existing mounts intentionally remain unchanged. InfiniDysk migrates the existing `/config` database on first startup. Back up the host directory mapped to `/config` before updating an existing deployment; schema migrations can be irreversible. After the first start, verify providers, WebDAV, the SAB-compatible API key, queue/history, and one known-good playback before relying on the migrated library.

For the full existing-stack upgrade and verification checklist, see [InfiniDysk migration](infinidysk-migration.md).

## Recommended target settings

For an InfiniDysk-based install (legacy setting names retained):

```text
ENABLE_NZBDAV=true
ENABLE_SABNZBD=false
TARGET_INTERNAL_NZBDAV_HOST=nzbdav
TARGET_INTERNAL_NZBDAV_PORT=3000
TARGET_NZBDAV_COMPLETED_DOWNLOADS_DIR=/downloads/nzbdav-completed
NZBDAV_COMPLETED_CATEGORIES=movies,tv,audio,software
```

InfiniDysk stays private. In the recommended Funnel setup, only Seerr is publicly routed at the root HTTPS URL; Radarr, Sonarr, Jellyfin, Prowlarr, and InfiniDysk are not public.

## Volumes and paths

All download-related containers mount the same host downloads directory at `/downloads`:

- Radarr: `/downloads`
- Sonarr: `/downloads`
- InfiniDysk: `/downloads`

InfiniDysk completed paths are category subdirectories under `/downloads/nzbdav-completed`, for example:

```text
/downloads/nzbdav-completed/movies
/downloads/nzbdav-completed/tv
```

The host-side path is `${DOWNLOADS_PATH}/nzbdav-completed/<category>`.

`scripts/services/configure-nzbdav-paths.sh` creates these category directories during install/update when `ENABLE_NZBDAV=true`. It refuses completed-download paths outside `/downloads`, because Radarr, Sonarr, and InfiniDysk must all see the same mounted path.

## Sonarr and Radarr library root folders

Inside the containers, use these root folders:

```text
Sonarr TV root folder: /tv
Radarr movies root folder: /movies
```

Downloads are separate and should remain under `/downloads`.

## Verification checklist

After install/update, verify:

```bash
# InfiniDysk container is running (legacy service name retained)
docker ps --format 'table {{.Names}}\t{{.Status}}' | grep nzbdav

# Completed paths exist inside the app containers
docker exec portable-media-stack_sonarr test -d /downloads/nzbdav-completed/tv
docker exec portable-media-stack_radarr test -d /downloads/nzbdav-completed/movies

# Arr health should not contain Docker remote-path warnings for nzbdav-completed
```

If Arr still shows the path warning after the directories exist and are writable, restart the affected Arr container once so it refreshes its cached health check.
