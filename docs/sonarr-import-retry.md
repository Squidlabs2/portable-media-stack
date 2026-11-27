# Experimental Sonarr import-retry companion

`sonarr-import-retry` is an opt-in companion for a narrow InfiniDysk/NZBDAV failure mode: a completed Sonarr download remains a queue warning even though its completed-output directory later becomes eligible for Sonarr's normal manual import flow.

It is disabled by default:

```text
ENABLE_SONARR_IMPORT_RETRY=false
```

## Safety model

The companion only considers Sonarr queue records that are both `completed` and `trackedDownloadStatus=warning`. It then:

1. verifies that the reported output path remains below `/downloads`;
2. waits for the output directory's file count, size, and latest modification time to remain stable for the configured settle interval;
3. requests Sonarr's normal manual-import preview;
4. considers only preview candidates with no rejection reasons.

The default configuration is observe-only. It logs eligible candidates but does not create imports or remove queue rows:

```text
SONARR_IMPORT_RETRY_AUTO_IMPORT=false
SONARR_IMPORT_RETRY_CLEAR_VERIFIED_QUEUE=false
```

Enable automatic imports only after observing expected candidates in the worker logs. Queue removal is a separate, stricter opt-in and occurs only after Sonarr reports that the intended episode has an episode file.

## Enablement

Set the following in the deployment's uncommitted `.env`:

```text
ENABLE_SONARR_IMPORT_RETRY=true
```

The service uses Sonarr's existing `config.xml` API key through a read-only mount. It has no published port. In Tailscale Funnel mode it shares the stack Tailscale network namespace and reaches Sonarr through `127.0.0.1:8989`; in other modes it reaches Sonarr through Docker DNS.

Useful conservative tuning values:

```text
SONARR_IMPORT_RETRY_INTERVAL_SECONDS=180
SONARR_IMPORT_RETRY_SETTLE_SECONDS=180
SONARR_IMPORT_RETRY_MAX_DOWNLOADS_PER_RUN=3
SONARR_IMPORT_RETRY_COMMAND_TIMEOUT_SECONDS=180
```

## Limitations

- This does not repair rejected, failed, incomplete, or non-Sonarr downloads.
- It does not modify Radarr.
- It does not delete downloaded files or ask the download client to remove anything.
- It deliberately omits Sonarr's stale tracked `downloadId` from the manual-import command.
- It is experimental: validate with one controlled warning before enabling `AUTO_IMPORT`, and retain backups/normal monitoring.
