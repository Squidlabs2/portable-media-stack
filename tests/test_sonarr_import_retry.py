"""Safety and Compose-contract tests for the experimental Sonarr retry companion."""
import importlib.util
from pathlib import Path
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
WORKER = ROOT / "sonarr-import-retry" / "retry_worker.py"


class SonarrImportRetryTests(unittest.TestCase):
    def test_companion_is_opt_in_and_defaults_to_observe_only(self):
        example = (ROOT / ".env.example").read_text()
        resolver = (ROOT / "scripts/installer/compose-args.sh").read_text()
        compose = (ROOT / "compose.sonarr-import-retry.yml").read_text()
        installer = (ROOT / "scripts/installer/install.sh").read_text()
        updater = (ROOT / "scripts/installer/update.sh").read_text()

        self.assertIn("ENABLE_SONARR_IMPORT_RETRY=false", example)
        self.assertIn("SONARR_IMPORT_RETRY_AUTO_IMPORT=false", example)
        self.assertIn("SONARR_IMPORT_RETRY_CLEAR_VERIFIED_QUEUE=false", example)
        self.assertIn('if [ "${ENABLE_SONARR_IMPORT_RETRY:-false}" = "true" ]; then', resolver)
        self.assertIn("COMPOSE_FILES+=(-f compose.sonarr-import-retry.yml)", resolver)
        self.assertIn('profiles: ["sonarr-import-retry"]', compose)
        self.assertNotIn("ports:", compose)
        self.assertIn('AUTO_IMPORT: ${SONARR_IMPORT_RETRY_AUTO_IMPORT:-false}', compose)
        self.assertIn('CLEAR_VERIFIED_QUEUE: ${SONARR_IMPORT_RETRY_CLEAR_VERIFIED_QUEUE:-false}', compose)
        self.assertIn('prepare_sonarr_import_retry_state', installer)
        self.assertIn('prepare_sonarr_import_retry_state', updater)

    def test_worker_rejects_paths_outside_download_root_and_omits_stale_download_id(self):
        spec = importlib.util.spec_from_file_location("sonarr_import_retry", WORKER)
        if spec is None or spec.loader is None:
            self.fail("Unable to load retry worker module")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)

        root = ROOT / "tests"
        original_root = getattr(module, "DOWNLOAD_ROOT")
        try:
            setattr(module, "DOWNLOAD_ROOT", root)
            self.assertEqual(module.queue_path_to_local("/downloads/valid"), root / "valid")
            self.assertIsNone(module.queue_path_to_local("/outside/downloads/valid"))
            self.assertIsNone(module.queue_path_to_local("/downloads/../../outside"))
        finally:
            setattr(module, "DOWNLOAD_ROOT", original_root)

        payload = module.command_file({
            "path": "/downloads/nzbdav-completed/tv/example.mkv",
            "series": {"id": 10},
            "episodes": [{"id": 20}],
            "downloadId": "stale-tracked-download",
        })
        self.assertNotIn("downloadId", payload)
        self.assertEqual(payload["seriesId"], 10)
        self.assertEqual(payload["episodeIds"], [20])

    def test_observe_only_mode_never_submits_an_import_command(self):
        spec = importlib.util.spec_from_file_location("sonarr_import_retry", WORKER)
        if spec is None or spec.loader is None:
            self.fail("Unable to load retry worker module")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)

        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            folder = root / "ready"
            folder.mkdir()
            (folder / "episode.mkv").write_bytes(b"ready")
            original_root = getattr(module, "DOWNLOAD_ROOT")
            original_preview = getattr(module, "import_preview")
            original_auto_import = getattr(module, "AUTO_IMPORT")
            original_api_request = getattr(module, "api_request")
            try:
                setattr(module, "DOWNLOAD_ROOT", root)
                setattr(module, "AUTO_IMPORT", False)
                setattr(module, "import_preview", lambda *_: [{
                    "path": "/downloads/ready/episode.mkv",
                    "series": {"id": 10},
                    "episodes": [{"id": 20}],
                }])
                setattr(module, "api_request", lambda *_args, **_kwargs: self.fail("unexpected API write"))
                state = {"folders": {"download-1": {
                    "signature": list(module.folder_signature(folder)),
                    "stable_since": 0,
                }}}
                acted = module.process_group("download-1", [{
                    "outputPath": "/downloads/ready",
                    "title": "Example",
                }], state, 999)
                self.assertTrue(acted)
            finally:
                setattr(module, "DOWNLOAD_ROOT", original_root)
                setattr(module, "import_preview", original_preview)
                setattr(module, "AUTO_IMPORT", original_auto_import)
                setattr(module, "api_request", original_api_request)


if __name__ == "__main__":
    unittest.main()
