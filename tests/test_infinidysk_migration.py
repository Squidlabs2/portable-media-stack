"""Guard the compatibility-preserving InfiniDysk image migration."""
from pathlib import Path
import unittest


ROOT = Path(__file__).resolve().parents[1]


class InfiniDyskMigrationTests(unittest.TestCase):
    def test_infinidysk_replaces_nzbdav_image_without_changing_service_contract(self):
        compose = (ROOT / "compose.yml").read_text()
        funnel = (ROOT / "compose.tailscale-funnel.yml").read_text()
        resolver = (ROOT / "scripts/installer/compose-args.sh").read_text()
        configurator = (ROOT / "scripts/installer/configure.sh").read_text()

        self.assertIn('  nzbdav:\n    profiles: ["nzbdav"]', compose)
        self.assertIn("image: ghcr.io/infinidysk/infinidysk:latest", compose)
        self.assertIn("${NZBDAV_CONFIG:-./config/nzbdav}:/config", compose)
        self.assertIn("${DOWNLOADS_PATH:-/srv/downloads}:/downloads", compose)
        self.assertIn("curl -fsSL http://localhost:3000/healthz", compose)
        self.assertIn("${MEDIA_PATH:-/srv/media}:/media:ro", compose)
        self.assertIn('  nzbdav:\n    network_mode: service:tailscale', funnel)
        self.assertIn('PROFILES+=(--profile nzbdav)', resolver)
        self.assertIn('media_default="$home_dir/media"', configurator)
        self.assertIn('set_kv MEDIA_PATH "$media_default"', configurator)


if __name__ == "__main__":
    unittest.main()
