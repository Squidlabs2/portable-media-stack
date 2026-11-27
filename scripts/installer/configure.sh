#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
ENV_FILE="${ROOT_DIR}/.env"
ENV_TEMPLATE="${ROOT_DIR}/.env.example"
NON_INTERACTIVE=false
FIRST_RUN=false
SETUP_PRESET=custom

while [ $# -gt 0 ]; do
  case "$1" in
    --non-interactive) NON_INTERACTIVE=true ;;
  esac
  shift
done

[ -f "$ENV_TEMPLATE" ] || { echo "Missing template: $ENV_TEMPLATE" >&2; exit 1; }

if [ ! -f "$ENV_FILE" ]; then
  cp "$ENV_TEMPLATE" "$ENV_FILE"
  FIRST_RUN=true
fi

python3 - "$ENV_FILE" "$ENV_TEMPLATE" <<'PY'
from pathlib import Path
import sys

env_path = Path(sys.argv[1])
template_path = Path(sys.argv[2])
env_lines = env_path.read_text().splitlines()
known = {line.split("=", 1)[0] for line in env_lines if line and not line.lstrip().startswith("#") and "=" in line}

missing = []
for line in template_path.read_text().splitlines():
    if not line or line.lstrip().startswith("#") or "=" not in line:
        continue
    key = line.split("=", 1)[0]
    if key not in known:
        missing.append(line)
        known.add(key)

if missing:
    env_path.write_text("\n".join(env_lines + missing) + "\n")
PY

legacy_or_empty() {
  local value="$1"
  shift
  [ -z "$value" ] && return 0
  local candidate
  for candidate in "$@"; do
    [ "$value" = "$candidate" ] && return 0
  done
  return 1
}

normalize_funnel_path() {
  local value="$1"
  [ -n "$value" ] || value="/"
  case "$value" in
    /*) ;;
    *) value="/$value" ;;
  esac
  value="${value%/}"
  [ -n "$value" ] || value="/"
  printf '%s\n' "$value"
}

set_kv() {
  local key="$1"
  local value="$2"
  python3 - "$ENV_FILE" "$key" "$value" <<'PY'
from pathlib import Path
import sys
path = Path(sys.argv[1])
key = sys.argv[2]
value = sys.argv[3]
lines = path.read_text().splitlines()
out = []
found = False
for line in lines:
    if line.startswith(f"{key}="):
        out.append(f"{key}={value}")
        found = True
    else:
        out.append(line)
if not found:
    out.append(f"{key}={value}")
path.write_text("\n".join(out) + "\n")
PY
}

get_value() {
  local key="$1"
  grep -E "^${key}=" "$ENV_FILE" | head -n1 | cut -d= -f2-
}

apply_path_defaults() {
  local home_dir config_default downloads_default media_default movies_default tv_default
  home_dir="${HOME:-$ROOT_DIR}"
  config_default="$ROOT_DIR/config"
  downloads_default="$home_dir/downloads"
  media_default="$home_dir/media"
  movies_default="$home_dir/media/movies"
  tv_default="$home_dir/media/tv"

  if legacy_or_empty "$(get_value CONFIG_ROOT)" "./config"; then
    set_kv CONFIG_ROOT "$config_default"
  fi
  if legacy_or_empty "$(get_value DOWNLOADS_PATH)" "/srv/downloads"; then
    set_kv DOWNLOADS_PATH "$downloads_default"
  fi
  if legacy_or_empty "$(get_value MEDIA_PATH)" "/srv/media"; then
    set_kv MEDIA_PATH "$media_default"
  fi
  if legacy_or_empty "$(get_value MOVIES_PATH)" "/srv/media/movies"; then
    set_kv MOVIES_PATH "$movies_default"
  fi
  if legacy_or_empty "$(get_value TV_PATH)" "/srv/media/tv"; then
    set_kv TV_PATH "$tv_default"
  fi
}

apply_bootstrap_defaults() {
  local home_dir library_dir latest_file
  home_dir="${HOME:-$ROOT_DIR}"
  library_dir="$home_dir/.local/share/portable-media-stack/bootstrap-data"
  latest_file="$library_dir/latest-bootstrap-data.json"

  if legacy_or_empty "$(get_value BOOTSTRAP_DATA_FILE)" "./bootstrap-data/local/bootstrap-data.json"; then
    set_kv BOOTSTRAP_DATA_FILE "$latest_file"
  fi

  if legacy_or_empty "$(get_value BOOTSTRAP_LIBRARY_DIR)"; then
    set_kv BOOTSTRAP_LIBRARY_DIR "$library_dir"
  fi
}

generated_public_host() {
  local suffix="$1"
  printf '%s-%s.%s\n' "$(get_value DEVICE_NAME)" "$suffix" "$(get_value PUBLIC_DOMAIN)"
}

apply_public_dns_host_defaults() {
  [ -n "$(get_value PUBLIC_DOMAIN)" ] || return 0
  [ -n "$(get_value DEVICE_NAME)" ] || return 0

  if legacy_or_empty "$(get_value JELLYFIN_HOST)" "jellyfin.tailnet.example"; then
    set_kv JELLYFIN_HOST "$(generated_public_host jellyfin)"
  fi
  if legacy_or_empty "$(get_value RADARR_HOST)" "radarr.tailnet.example"; then
    set_kv RADARR_HOST "$(generated_public_host movie)"
  fi
  if legacy_or_empty "$(get_value SONARR_HOST)" "sonarr.tailnet.example"; then
    set_kv SONARR_HOST "$(generated_public_host tv)"
  fi
  if legacy_or_empty "$(get_value PROWLARR_HOST)" "prowlarr.tailnet.example"; then
    set_kv PROWLARR_HOST "$(generated_public_host prowlarr)"
  fi
  if legacy_or_empty "$(get_value SABNZBD_HOST)" "sabnzbd.tailnet.example"; then
    set_kv SABNZBD_HOST "$(generated_public_host sabnzbd)"
  fi
  if legacy_or_empty "$(get_value NZBDAV_HOST)" "nzbdav.tailnet.example"; then
    set_kv NZBDAV_HOST "$(generated_public_host nzbdav)"
  fi
  if legacy_or_empty "$(get_value SEERR_HOST)" "seerr.tailnet.example"; then
    set_kv SEERR_HOST "$(generated_public_host seerr)"
  fi
  if legacy_or_empty "$(get_value TRAEFIK_DASHBOARD_HOST)" "traefik.tailnet.example"; then
    set_kv TRAEFIK_DASHBOARD_HOST "$(generated_public_host traefik)"
  fi
}

prompt_value() {
  local key="$1"
  local prompt="$2"
  local current
  local answer
  current="$(get_value "$key")"

  if [ "$NON_INTERACTIVE" = true ]; then
    answer="${!key:-$current}"
  else
    read -r -p "$prompt [$current]: " answer
    answer="${answer:-$current}"
  fi

  set_kv "$key" "$answer"
}

mode_from_selection() {
  case "$1" in
    1|tailnet-only) printf '%s\n' tailnet-only ;;
    2|tailscale-funnel) printf '%s\n' tailscale-funnel ;;
    3|cloudflare-tunnel) printf '%s\n' cloudflare-tunnel ;;
    4|traefik-private-dns) printf '%s\n' traefik-private-dns ;;
    5|traefik-public-dns) printf '%s\n' traefik-public-dns ;;
    *) return 1 ;;
  esac
}

prompt_mode() {
  local current answer selected
  current="$(get_value MODE)"
  selected=""

  if [ "$NON_INTERACTIVE" = true ]; then
    answer="${MODE:-$current}"
    if ! selected="$(mode_from_selection "$answer")"; then
      echo "ERROR: invalid MODE: $answer" >&2
      echo "Valid modes: tailnet-only, tailscale-funnel, cloudflare-tunnel, traefik-private-dns, traefik-public-dns" >&2
      exit 1
    fi
    set_kv MODE "$selected"
    return 0
  fi

  while true; do
    echo "Deployment mode:"
    echo "  1) Tailnet only (private Tailscale/local access)"
    echo "  2) Tailscale Funnel (public *.ts.net access)"
    echo "  3) Cloudflare Tunnel (public custom domain, no inbound ports)"
    echo "  4) Traefik private DNS"
    echo "  5) Traefik public DNS"
    read -r -p "Select deployment mode [current: $current]: " answer
    answer="${answer:-$current}"
    if selected="$(mode_from_selection "$answer")"; then
      set_kv MODE "$selected"
      return 0
    fi
    echo "Invalid selection: $answer. Enter a number from 1 to 5."
    echo
  done
}

prompt_first_run_preset() {
  local answer

  [ "$NON_INTERACTIVE" = false ] || return 0
  [ "$FIRST_RUN" = true ] || return 0

  while true; do
    echo
    echo "Welcome to Squid Media Stack. Choose a starting setup:"
    echo "  1) Private media box (Tailscale/LAN, NZBDAV, Seerr)"
    echo "  2) Family request box (recommended: public Seerr-only Tailscale Funnel)"
    echo "  3) Portable custom-domain box (Cloudflare Tunnel)"
    echo "  4) Custom setup (answer every deployment/service question)"
    read -r -p "Select a starting setup [2]: " answer
    answer="${answer:-2}"

    case "$answer" in
      1)
        SETUP_PRESET=private
        set_kv MODE tailnet-only
        ;;
      2)
        SETUP_PRESET=funnel
        set_kv MODE tailscale-funnel
        ;;
      3)
        SETUP_PRESET=cloudflare
        set_kv MODE cloudflare-tunnel
        ;;
      4)
        SETUP_PRESET=custom
        return 0
        ;;
      *)
        echo "Invalid selection: $answer. Enter a number from 1 to 4."
        continue
        ;;
    esac

    set_kv ENABLE_SABNZBD false
    set_kv ENABLE_NZBDAV true
    set_kv ENABLE_SEERR true
    set_kv ENABLE_JELLYFIN_INTEL_GPU false
    set_kv AUTO_APPLY_BOOTSTRAP_DATA false
    return 0
  done
}

prompt_funnel_path() {
  local key="$1"
  local prompt="$2"
  local current
  local answer
  current="$(normalize_funnel_path "$(get_value "$key")")"

  if [ "$NON_INTERACTIVE" = true ]; then
    answer="${!key:-$current}"
  else
    read -r -p "$prompt [$current]: " answer
    answer="${answer:-$current}"
  fi

  set_kv "$key" "$(normalize_funnel_path "$answer")"
}

apply_mode_defaults() {
  local mode config_root
  mode="$(get_value MODE)"
  config_root="$(get_value CONFIG_ROOT)"

  case "$mode" in
    tailscale-funnel)
      set_kv INSTALL_TRAEFIK false
      set_kv ENABLE_PUBLIC_HOSTNAMES false
      set_kv TAILSCALE_REQUIRED true
      set_kv AUTO_CONFIGURE_FUNNEL true
      set_kv FUNNEL_USE_PATHS false
      set_kv FUNNEL_RADARR false
      set_kv FUNNEL_SONARR false
      set_kv FUNNEL_JELLYFIN false
      set_kv FUNNEL_SEERR true
      set_kv FUNNEL_RADARR_PUBLIC_PORT 443
      set_kv FUNNEL_SONARR_PUBLIC_PORT 443
      set_kv FUNNEL_JELLYFIN_PUBLIC_PORT 10000
      set_kv FUNNEL_SEERR_PUBLIC_PORT 443
      set_kv FUNNEL_RADARR_PATH /radarr
      set_kv FUNNEL_SONARR_PATH /sonarr
      set_kv FUNNEL_JELLYFIN_PATH /jellyfin
      set_kv FUNNEL_SEERR_PATH /
      set_kv FUNNEL_SEERR_FALLBACK false
      ;;
    cloudflare-tunnel)
      set_kv INSTALL_TRAEFIK false
      set_kv ENABLE_PUBLIC_HOSTNAMES true
      set_kv AUTO_CONFIGURE_FUNNEL false
      set_kv TAILSCALE_REQUIRED true
      set_kv TRAEFIK_EXPOSE_ADMIN_APPS false
      ;;
    traefik-private-dns|traefik-public-dns)
      set_kv INSTALL_TRAEFIK true
      set_kv AUTO_CONFIGURE_FUNNEL false
      if [ "$mode" = "traefik-public-dns" ]; then
        set_kv ENABLE_PUBLIC_HOSTNAMES true
        set_kv TAILSCALE_REQUIRED true
        set_kv TRAEFIK_ACME_CHALLENGE cloudflare-dns
        set_kv TRAEFIK_EXPOSE_ADMIN_APPS false
      else
        set_kv ENABLE_PUBLIC_HOSTNAMES false
        set_kv TAILSCALE_REQUIRED true
        set_kv TRAEFIK_EXPOSE_ADMIN_APPS true
      fi
      ;;
    tailnet-only)
      set_kv INSTALL_TRAEFIK false
      set_kv ENABLE_PUBLIC_HOSTNAMES false
      set_kv TAILSCALE_REQUIRED true
      set_kv AUTO_CONFIGURE_FUNNEL false
      ;;
  esac
}

refresh_derived_config_paths() {
  if [ "$(get_value MODE)" = "tailscale-funnel" ]; then
    set_kv TRAEFIK_FUNNEL_CONFIG_DIR "$(get_value CONFIG_ROOT)/traefik-funnel"
  fi
}

apply_path_defaults
apply_bootstrap_defaults

prompt_first_run_preset
if [ "$SETUP_PRESET" = custom ]; then
  prompt_mode
fi
apply_mode_defaults

if [ "$NON_INTERACTIVE" = false ]; then
  case "$(get_value MODE)" in
    tailscale-funnel)
      echo "Recommended Funnel defaults loaded: Seerr only at the root of one public HTTPS 443 Funnel URL. Radarr, Sonarr, Jellyfin, NZBDAV, and administration remain private."
      ;;
    cloudflare-tunnel)
      echo "Recommended Cloudflare Tunnel defaults loaded: custom public hostnames, no inbound ports, no Tailscale Funnel, no bundled Traefik. Tailscale remains enabled for remote administration."
      ;;
    traefik-private-dns|traefik-public-dns)
      echo "Recommended Traefik defaults loaded: bundled Traefik on, Funnel auto-config off."
      ;;
  esac
fi

prompt_value STACK_NAME "Stack name"
prompt_value TZ "Timezone"
prompt_value PUID "PUID"
prompt_value PGID "PGID"
if [ "$(get_value MODE)" = "traefik-public-dns" ] || [ "$(get_value MODE)" = "cloudflare-tunnel" ]; then
  prompt_value PUBLIC_DOMAIN "Public base domain"
  prompt_value DEVICE_NAME "Device name used in public hostnames"
  apply_public_dns_host_defaults
fi
prompt_value DOWNLOADS_PATH "Downloads path"
prompt_value MOVIES_PATH "Movies path"
prompt_value TV_PATH "TV path"
prompt_value CONFIG_ROOT "Local config root"
refresh_derived_config_paths
prompt_value AUTO_APPLY_BOOTSTRAP_DATA "Auto-apply bootstrap data after install (true|false)"
if [ "$(get_value AUTO_APPLY_BOOTSTRAP_DATA)" = "true" ]; then
  prompt_value BOOTSTRAP_DATA_FILE "Bootstrap data file path"
  prompt_value BOOTSTRAP_SOURCE_HOST "Optional private Tailscale/SSH bootstrap source (user@host; blank uses local file)"
  if [ -n "$(get_value BOOTSTRAP_SOURCE_HOST)" ]; then
    prompt_value BOOTSTRAP_SOURCE_PATH "Bootstrap source file path on the source host"
  fi
  prompt_value BOOTSTRAP_WAIT_SECONDS "Bootstrap apply wait timeout (seconds)"
fi
if [ "$SETUP_PRESET" = custom ]; then
  prompt_value ENABLE_SABNZBD "Enable SABnzbd (true|false)"
  prompt_value ENABLE_NZBDAV "Enable NZBDAV (true|false)"
  prompt_value ENABLE_SEERR "Enable Seerr request portal (true|false)"
  prompt_value ENABLE_JELLYFIN_INTEL_GPU "Enable Jellyfin Intel iGPU hardware transcoding (/dev/dri) (true|false)"
fi

if [ "$(get_value MODE)" = "traefik-private-dns" ] || [ "$(get_value MODE)" = "traefik-public-dns" ] || { [ "$(get_value MODE)" = "cloudflare-tunnel" ] && [ "$SETUP_PRESET" != cloudflare ]; }; then
  prompt_value JELLYFIN_HOST "Jellyfin hostname"
  prompt_value RADARR_HOST "Radarr hostname"
  prompt_value SONARR_HOST "Sonarr hostname"
  prompt_value PROWLARR_HOST "Prowlarr hostname"
  prompt_value SABNZBD_HOST "SABnzbd hostname"
  prompt_value NZBDAV_HOST "NZBDAV hostname"
  prompt_value SEERR_HOST "Seerr hostname"
fi

MODE_VALUE="$(get_value MODE)"
if [ "$MODE_VALUE" = "cloudflare-tunnel" ]; then
  prompt_value CLOUDFLARE_TUNNEL_TOKEN_FILE "Cloudflare Tunnel token file path"
  prompt_value CLOUDFLARE_TUNNEL_TOKEN "Cloudflare Tunnel token to write locally if the token file does not exist (leave blank to skip)"
elif [ "$MODE_VALUE" = "tailscale-funnel" ]; then
  echo "Host Tailscale remains the SSH/admin path. Enter a separate reusable auth key for the dedicated media-stack Tailscale identity."
  prompt_value TAILSCALE_STACK_AUTHKEY "Reusable Tailscale auth key for the media stack"
  prompt_value TAILSCALE_STACK_HOSTNAME "Dedicated media-stack Tailscale hostname"
  if [ "$SETUP_PRESET" = funnel ]; then
    echo "Funnel preset: Seerr only at the root of the public HTTPS 443 URL. Radarr, Sonarr, Jellyfin, NZBDAV, and administration remain private. Use ./squid-media configure later to customize this."
  else
    prompt_value INSTALL_TRAEFIK "Install bundled Traefik in front of Funnel path routes (recommended: false for Seerr-only)"
    prompt_value AUTO_CONFIGURE_FUNNEL "Auto-configure Tailscale Funnel during install (recommended: true)"
    prompt_value FUNNEL_USE_PATHS "Use one hostname with path-based Funnel URLs (recommended: false for Seerr-only)"
    prompt_value FUNNEL_RADARR "Expose Radarr through Funnel (recommended: false)"
    prompt_value FUNNEL_SONARR "Expose Sonarr through Funnel (recommended: false)"
    prompt_value FUNNEL_JELLYFIN "Expose Jellyfin through Funnel (recommended: false)"
    prompt_value FUNNEL_SEERR "Expose Seerr through Funnel (recommended: true)"
    if [ "$(get_value FUNNEL_USE_PATHS)" = "true" ]; then
      if [ "$(get_value INSTALL_TRAEFIK)" = "true" ]; then
        prompt_value TRAEFIK_FUNNEL_PORT "Local Traefik port used behind Funnel (recommended: 8088)"
      fi
      set_kv FUNNEL_RADARR_PUBLIC_PORT 443
      set_kv FUNNEL_SONARR_PUBLIC_PORT 443
      set_kv FUNNEL_SEERR_PUBLIC_PORT 443
      if [ "$(get_value FUNNEL_RADARR)" = "true" ]; then
        prompt_funnel_path FUNNEL_RADARR_PATH "Public Funnel path for Radarr (recommended: /radarr)"
      fi
      if [ "$(get_value FUNNEL_SONARR)" = "true" ]; then
        prompt_funnel_path FUNNEL_SONARR_PATH "Public Funnel path for Sonarr (recommended: /sonarr)"
      fi
      if [ "$(get_value FUNNEL_SEERR)" = "true" ]; then
        prompt_funnel_path FUNNEL_SEERR_PATH "Public Funnel path for Seerr (recommended: /)"
      fi
      if [ "$(get_value FUNNEL_JELLYFIN)" = "true" ]; then
        prompt_value FUNNEL_JELLYFIN_PUBLIC_PORT "Public Funnel port for Jellyfin (recommended: 10000)"
      fi
    else
      set_kv FUNNEL_SEERR_PATH /
      if [ "$(get_value FUNNEL_RADARR)" = "true" ]; then
        prompt_value FUNNEL_RADARR_PUBLIC_PORT "Public Funnel port for Radarr (recommended: 8443)"
      fi
      if [ "$(get_value FUNNEL_SONARR)" = "true" ]; then
        prompt_value FUNNEL_SONARR_PUBLIC_PORT "Public Funnel port for Sonarr (recommended: 10000)"
      fi
      if [ "$(get_value FUNNEL_JELLYFIN)" = "true" ]; then
        prompt_value FUNNEL_JELLYFIN_PUBLIC_PORT "Public Funnel port for Jellyfin (recommended: 10000)"
      fi
      if [ "$(get_value FUNNEL_SEERR)" = "true" ]; then
        prompt_value FUNNEL_SEERR_PUBLIC_PORT "Public Funnel port for Seerr (recommended: 443)"
      fi
    fi
  fi
elif [ "$MODE_VALUE" = "traefik-private-dns" ] || [ "$MODE_VALUE" = "traefik-public-dns" ]; then
  prompt_value INSTALL_TRAEFIK "Install bundled Traefik (recommended: true)"
  prompt_value TRAEFIK_HTTP_PORT "Traefik HTTP port"
  prompt_value TRAEFIK_HTTPS_PORT "Traefik HTTPS port"
  prompt_value TRAEFIK_CERTRESOLVER "Traefik certificate resolver name"
  prompt_value TRAEFIK_ACME_EMAIL "Traefik ACME email"
  if [ "$MODE_VALUE" = "traefik-public-dns" ]; then
    prompt_value TRAEFIK_ACME_CHALLENGE "Traefik ACME challenge (recommended: cloudflare-dns)"
    if [ "$(get_value TRAEFIK_ACME_CHALLENGE)" = "cloudflare-dns" ]; then
      prompt_value CLOUDFLARE_DNS_API_TOKEN "Cloudflare DNS API token with Zone:DNS:Edit for the domain"
    fi
    prompt_value TRAEFIK_EXPOSE_ADMIN_APPS "Expose Prowlarr/SABnzbd/NZBDAV hostnames too (recommended: false)"
  fi
  prompt_value TRAEFIK_DASHBOARD_HOST "Traefik dashboard hostname"
  prompt_value PROXY_NETWORK "Traefik proxy network"
else
  set_kv INSTALL_TRAEFIK false
  set_kv AUTO_CONFIGURE_FUNNEL false
fi

echo "Wrote configuration to $ENV_FILE"
