#!/usr/bin/env bash
set -euo pipefail

readonly LOG_PREFIX="[autodarts-setup]"
readonly AUTODARTS_INSTALL_URL="https://autodarts.sh/sh/install.sh"
readonly TAILSCALE_INSTALL_URL="https://tailscale.com/install.sh"
readonly NM_CONF="/etc/NetworkManager/conf.d/99-autodarts.conf"

log() { printf '%s %s\n' "$LOG_PREFIX" "$*"; }
warn() { printf '%s WARNING: %s\n' "$LOG_PREFIX" "$*" >&2; }
die() { printf '%s ERROR: %s\n' "$LOG_PREFIX" "$*" >&2; exit 1; }

# --- Configuration (override via environment) ---
BOARD_USER="${BOARD_USER:-pi}"
CUSTOMER="${CUSTOMER:-}"
TS_AUTHKEY="${TS_AUTHKEY:-}"
INSTALL_UVC_HACK="${INSTALL_UVC_HACK:-0}"
AUTODARTS_BETA="${AUTODARTS_BETA:-0}"
WIFI_COUNTRY="${WIFI_COUNTRY:-SE}"

if [[ -z "${TZ:-}" ]]; then
  TZ="Europe/Stockholm"
fi
export TZ

require_root() {
  if [[ "${EUID:-}" -ne 0 ]]; then
    die "Kör som root: curl ... | sudo bash   (eller sudo ./install.sh)"
  fi
}

require_pi_arm64() {
  local arch
  arch="$(uname -m)"
  if [[ "$arch" != "aarch64" && "$arch" != "arm64" ]]; then
    die "Stödjer endast 64-bit ARM (aarch64). Detekterat: ${arch}"
  fi
  if [[ ! -f /proc/device-tree/model ]]; then
    warn "Kunde inte läsa /proc/device-tree/model — fortsätter ändå (är detta en Raspberry Pi?)"
    return
  fi
  local model
  model="$(tr -d '\0' < /proc/device-tree/model)"
  if [[ "$model" != *"Raspberry Pi"* ]]; then
    warn "Enheten verkar inte vara en Raspberry Pi (${model}). Skriptet är avsett för Pi 4B."
  fi
}

require_board_user() {
  if ! id "$BOARD_USER" &>/dev/null; then
    die "Användaren '${BOARD_USER}' finns inte. Skapa den eller sätt BOARD_USER."
  fi
}

board_home() {
  getent passwd "$BOARD_USER" | cut -d: -f6
}

apt_install_if_missing() {
  local pkgs=("$@")
  local missing=()
  local p
  for p in "${pkgs[@]}"; do
    if ! dpkg -s "$p" &>/dev/null; then
      missing+=("$p")
    fi
  done
  if ((${#missing[@]} > 0)); then
    log "Installerar paket: ${missing[*]}"
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${missing[@]}"
  fi
}

configure_hostname() {
  if [[ -z "$CUSTOMER" ]]; then
    log "CUSTOMER ej satt — behåller nuvarande värdnamn ($(hostname))"
    return
  fi
  local new_host="autodarts-${CUSTOMER}"
  if [[ "$(hostname)" == "$new_host" ]]; then
    log "Värdnamn redan ${new_host}"
    return
  fi
  log "Sätter värdnamn till ${new_host}"
  hostnamectl set-hostname "$new_host"
  if grep -q "^127.0.1.1" /etc/hosts; then
    sed -i "s/^127.0.1.1.*/127.0.1.1\t${new_host}/" /etc/hosts
  else
    echo -e "127.0.1.1\t${new_host}" >> /etc/hosts
  fi
}

configure_timezone() {
  local current
  current="$(timedatectl show -p Timezone --value 2>/dev/null || true)"
  if [[ "$current" == "$TZ" ]]; then
    log "Tidszon redan ${TZ}"
    return
  fi
  log "Sätter tidszon ${TZ}"
  timedatectl set-timezone "$TZ"
}

wifi_cmdline_path() {
  if [[ -f /boot/firmware/cmdline.txt ]]; then
    printf '%s\n' /boot/firmware/cmdline.txt
  elif [[ -f /boot/cmdline.txt ]]; then
    printf '%s\n' /boot/cmdline.txt
  fi
}

persist_wifi_country() {
  local country="$1"
  local cmdline="$2"
  if [[ -n "$cmdline" ]]; then
    log "Sparar cfg80211.ieee80211_regdom=${country} i ${cmdline}"
    sed -i \
      -e "s/[[:space:]]*cfg80211.ieee80211_regdom=[^[:space:]]*//" \
      -e "s/\$/ cfg80211.ieee80211_regdom=${country}/" \
      "$cmdline"
  else
    log "Sparar WiFi-land i /etc/modprobe.d/cfg80211.conf"
    mkdir -p /etc/modprobe.d
    printf 'options cfg80211 ieee80211_regdom=%s\n' "$country" > /etc/modprobe.d/cfg80211.conf
  fi
  if command -v iw >/dev/null 2>&1; then
    iw reg set "$country" || warn "iw reg set ${country} misslyckades — landet gäller efter omstart"
  else
    warn "iw saknas — WiFi-land ${country} gäller efter omstart"
  fi
  if command -v rfkill >/dev/null 2>&1; then
    rfkill unblock wifi || true
  fi
}

configure_wifi_country() {
  local cmdline current requested
  requested="$WIFI_COUNTRY"
  WIFI_COUNTRY="$(printf '%s' "$WIFI_COUNTRY" | tr '[:lower:]' '[:upper:]' | tr -d '[:space:]')"
  if [[ ! "$WIFI_COUNTRY" =~ ^[A-Z]{2}$ ]]; then
    die "WIFI_COUNTRY måste vara en ISO 3166-1 alpha-2-kod (t.ex. SE). Angavs: '${requested}'"
  fi
  if [[ -f /usr/share/zoneinfo/iso3166.tab ]] \
    && ! grep -q "^${WIFI_COUNTRY}[[:space:]]" /usr/share/zoneinfo/iso3166.tab; then
    die "WIFI_COUNTRY ${WIFI_COUNTRY} finns inte i /usr/share/zoneinfo/iso3166.tab"
  fi

  cmdline="$(wifi_cmdline_path)"
  current=""
  if [[ -n "$cmdline" ]]; then
    current="$(sed -n 's/.*cfg80211\.ieee80211_regdom=\([^[:space:]]*\).*/\1/p' "$cmdline")"
    current="${current%%$'\n'*}"
  fi
  if [[ "$current" == "$WIFI_COUNTRY" ]]; then
    log "WiFi-land redan ${WIFI_COUNTRY}"
    return
  fi

  log "Sätter WiFi-land till ${WIFI_COUNTRY}"
  if command -v raspi-config >/dev/null 2>&1 && [[ -n "$cmdline" ]]; then
    if raspi-config nonint do_wifi_country "$WIFI_COUNTRY"; then
      return
    fi
    warn "raspi-config do_wifi_country misslyckades — skriver regulatory domain direkt"
  fi
  persist_wifi_country "$WIFI_COUNTRY" "$cmdline"
}

disable_runtime_wifi_powersave() {
  local dev="$1"
  local state
  if ! command -v iw >/dev/null 2>&1; then
    warn "iw saknas — strömspar på ${dev} stängs av vid nästa anslutning"
    return
  fi
  state="$(iw dev "$dev" get power_save 2>/dev/null || true)"
  if [[ "$state" == *": on"* ]]; then
    log "Stänger av WiFi-strömspar på ${dev} utan att koppla ner"
    iw dev "$dev" set power_save off \
      || warn "Kunde inte stänga av strömspar på ${dev} — gäller vid nästa anslutning"
  fi
}

configure_networkmanager() {
  local tmp changed list uuid ctype retries powersave powersave_num name dev count updated
  changed=0
  count=0
  updated=0

  # Bookworm NetworkManager: connection.autoconnect-retries is not a supported
  # [connection] default (it is ignored there). The global knob is
  # [main] autoconnect-retries-default, used when a profile has
  # connection.autoconnect-retries=-1. 0 means retry forever.
  # wifi.powersave is a supported [connection] default; 2 disables power save.
  mkdir -p /etc/NetworkManager/conf.d
  tmp="$(mktemp)"
  cat > "$tmp" <<'EOF'
# Written by autodarts-setup. Re-running the installer overwrites this file.
[main]
autoconnect-retries-default=0

[connection]
wifi.powersave=2
EOF
  if [[ -f "$NM_CONF" ]] && cmp -s "$tmp" "$NM_CONF"; then
    log "NetworkManager-konfiguration redan på plats (${NM_CONF})"
    rm -f "$tmp"
  else
    log "Skriver ${NM_CONF} (autoconnect-retries-default=0, wifi.powersave=2)"
    chmod 644 "$tmp"
    mv -f "$tmp" "$NM_CONF"
    changed=1
  fi

  if ! command -v nmcli >/dev/null 2>&1; then
    warn "nmcli saknas — befintliga WiFi-profiler uppdateras inte"
    return
  fi
  if ! systemctl is-active --quiet NetworkManager; then
    warn "NetworkManager körs inte — befintliga WiFi-profiler uppdateras inte nu"
    return
  fi

  if [[ "$changed" -eq 1 ]]; then
    # Reload config only. Restarting NetworkManager can drop SSH/Tailscale.
    log "Laddar om NetworkManager-konfiguration utan att starta om tjänsten"
    if ! nmcli general reload conf && ! nmcli general reload; then
      warn "NetworkManager-reload misslyckades — filen gäller nästa gång tjänsten startar"
    fi
  fi

  list="$(nmcli -t -f UUID,TYPE connection show)"
  while IFS=: read -r uuid ctype; do
    [[ -n "$uuid" && "$ctype" == "802-11-wireless" ]] || continue
    count=$((count + 1))
    retries="$(nmcli -g connection.autoconnect-retries connection show "$uuid")"
    powersave="$(nmcli -g 802-11-wireless.powersave connection show "$uuid")"
    powersave_num="${powersave%% *}"
    case "$powersave_num" in
      disable) powersave_num=2 ;;
      enable) powersave_num=3 ;;
      ignore) powersave_num=1 ;;
      default) powersave_num=0 ;;
    esac
    if [[ "$retries" != "0" || "$powersave_num" != "2" ]]; then
      name="$(nmcli -g connection.id connection show "$uuid")"
      log "Uppdaterar WiFi-profil ${name}: autoconnect-retries=0, powersave=2"
      nmcli connection modify "$uuid" \
        connection.autoconnect-retries 0 \
        802-11-wireless.powersave 2
      updated=$((updated + 1))
    fi
    dev="$(nmcli -g GENERAL.DEVICES connection show "$uuid" || true)"
    dev="${dev%%$'\n'*}"
    dev="${dev%%,*}"
    dev="${dev// /}"
    if [[ -n "$dev" && "$dev" != "--" ]]; then
      disable_runtime_wifi_powersave "$dev"
    fi
  done <<<"$list"

  if [[ "$count" -eq 0 ]]; then
    log "Inga befintliga WiFi-profiler — nya anslutningar får global default"
  elif [[ "$updated" -eq 0 ]]; then
    log "Befintliga WiFi-profiler redan satta (autoconnect-retries=0, powersave=2)"
  fi
}

configure_unattended_upgrades() {
  apt_install_if_missing unattended-upgrades apt-listchanges
  if [[ -f /etc/apt/apt.conf.d/20auto-upgrades ]]; then
    log "unattended-upgrades redan konfigurerad"
  else
    log "Aktiverar unattended-upgrades (säkerhetsuppdateringar)"
    cat > /etc/apt/apt.conf.d/20auto-upgrades <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF
  fi
  systemctl enable unattended-upgrades.service 2>/dev/null || true
}

disable_unneeded_services() {
  local svc
  for svc in bluetooth.service avahi-daemon.service; do
    if systemctl list-unit-files "$svc" &>/dev/null; then
      if systemctl is-enabled "$svc" &>/dev/null; then
        log "Inaktiverar ${svc}"
        systemctl disable --now "$svc" 2>/dev/null || true
      fi
    fi
  done
}

install_tailscale() {
  if command -v tailscale &>/dev/null; then
    log "Tailscale redan installerat"
  else
    log "Installerar Tailscale (officiellt skript)"
    # shellcheck disable=SC1090
    bash -c "$(curl -fsSL "${TAILSCALE_INSTALL_URL}")"
  fi

  if tailscale set --help 2>/dev/null | grep -q auto-update; then
    log "Aktiverar Tailscale auto-update"
    tailscale set --auto-update 2>/dev/null || warn "tailscale set --auto-update misslyckades"
  fi

  local ts_host=""
  if [[ -n "$CUSTOMER" ]]; then
    ts_host="autodarts-${CUSTOMER}"
  fi

  if tailscale status 2>/dev/null | grep -qE '^[0-9a-f.:]+[[:space:]]+'; then
    log "Tailscale redan ansluten"
    return
  fi

  local up_args=()
  if [[ -n "$ts_host" ]]; then
    up_args+=(--hostname="$ts_host")
  fi
  if [[ -n "$TS_AUTHKEY" ]]; then
    up_args+=(--auth-key="$TS_AUTHKEY")
    log "Ansluter Tailscale (auth key från TS_AUTHKEY)..."
    tailscale up "${up_args[@]}"
  else
    log "Ingen TS_AUTHKEY — försöker visa login-URL (timeout 25s, blockerar inte resten)"
    set +e
    timeout 25s tailscale up "${up_args[@]}" 2>&1 | tee /dev/stderr
    local ts_rc=${PIPESTATUS[0]}
    set -e
    if [[ "$ts_rc" -eq 124 ]]; then
      warn "Tailscale väntar på inloggning — installationen fortsätter. Kör senare: sudo tailscale up"
    elif [[ "$ts_rc" -ne 0 ]]; then
      warn "tailscale up avslutades (kod ${ts_rc}). Logga in manuellt: sudo tailscale up"
    fi
  fi
}

install_autodarts_headless() {
  local home installer beta_arg=()
  home="$(board_home)"
  if [[ "$AUTODARTS_BETA" == "1" ]]; then
    beta_arg=(--beta)
  fi
  log "Installerar Autodarts headless (officiellt) för användare ${BOARD_USER}"
  installer="$(mktemp)"
  curl -fsSL "${AUTODARTS_INSTALL_URL}" -o "$installer"
  chown "${BOARD_USER}:${BOARD_USER}" "$installer"
  chmod u+x "$installer"
  # Official installer must run without sudo; re-run is supported.
  sudo -u "$BOARD_USER" -H env HOME="$home" USER="$BOARD_USER" LOGNAME="$BOARD_USER" \
    bash "$installer" -s -- --headless "${beta_arg[@]}"
  rm -f "$installer"
}

enable_user_linger() {
  if loginctl show-user "$BOARD_USER" -p Linger --value 2>/dev/null | grep -qx yes; then
    log "systemd linger redan aktiverat för ${BOARD_USER}"
  else
    log "Aktiverar systemd linger för ${BOARD_USER} (tjänster vid boot utan inloggning)"
    loginctl enable-linger "$BOARD_USER"
  fi
}

install_uvc_hack() {
  if [[ "$INSTALL_UVC_HACK" != "1" ]]; then
    return
  fi
  log "Installerar UVC-hack (rekommenderat vid flera USB-kameror)"
  warn "UVC-hack fungerar inte med UEFI Secure Boot aktiverat"
  apt_install_if_missing curl build-essential
  bash -c "$(curl -fsSL https://get.autodarts.com/uvc)"
}

ensure_ntp_before_calendar_timers() {
  # Bookworm: OnCalendar timers already order After=time-sync.target, but that
  # target is reached when systemd-timesyncd starts and restores the saved
  # clock. It does not wait for NTP unless systemd-time-wait-sync.service is
  # enabled (and ordered before the target). The Pi has no RTC.
  if systemctl cat systemd-timesyncd.service >/dev/null 2>&1; then
    if ! systemctl is-enabled --quiet systemd-timesyncd.service; then
      log "Aktiverar systemd-timesyncd"
      systemctl enable --now systemd-timesyncd.service \
        || warn "Kunde inte aktivera systemd-timesyncd"
    fi
  else
    warn "systemd-timesyncd saknas — väntan på NTP kan bli utan avslut"
  fi

  if ! systemctl cat systemd-time-wait-sync.service >/dev/null 2>&1; then
    warn "systemd-time-wait-sync.service saknas — missad uppdatering kan köras innan klockan synkats"
    return
  fi
  if systemctl is-enabled --quiet systemd-time-wait-sync.service; then
    log "systemd-time-wait-sync redan aktiverad"
  else
    log "Aktiverar systemd-time-wait-sync (kalendertimer väntar på NTP)"
    systemctl enable systemd-time-wait-sync.service \
      || warn "Kunde inte aktivera systemd-time-wait-sync"
  fi
}

install_autodarts_update_timer() {
  # Headless Autodarts does not auto-update; use weekly official CLI updater.
  # Persistent=true runs a missed Sunday job after the Pi was powered off.
  # The missed run is decided when the timer starts, so the timer itself must
  # wait for systemd-time-wait-sync, not only order after time-sync.target.
  local unit_path="/etc/systemd/system/autodarts-update.service"
  local timer_path="/etc/systemd/system/autodarts-update.timer"
  local home
  home="$(board_home)"

  ensure_ntp_before_calendar_timers

  log "Installerar veckovis systemd-timer för 'autodarts update'"

  cat > "$unit_path" <<EOF
[Unit]
Description=Autodarts headless update (weekly)
After=network-online.target systemd-time-wait-sync.service
Wants=network-online.target systemd-time-wait-sync.service

[Service]
Type=oneshot
User=${BOARD_USER}
Group=${BOARD_USER}
WorkingDirectory=${home}
Environment=HOME=${home}
Environment=USER=${BOARD_USER}
ExecStart=${home}/.local/bin/autodarts update
EOF

  cat > "$timer_path" <<'EOF'
[Unit]
Description=Weekly Autodarts update (night)
After=systemd-time-wait-sync.service
Wants=systemd-time-wait-sync.service

[Timer]
OnCalendar=Sun *-*-* 03:30:00
Persistent=true
RandomizedDelaySec=30m

[Install]
WantedBy=timers.target
EOF

  systemctl daemon-reload
  systemctl enable autodarts-update.timer
  # Do not block the installer on NTP. The timer still waits for
  # systemd-time-wait-sync before it is active and before Persistent= elapses.
  systemctl restart --no-block autodarts-update.timer \
    || warn "Kunde inte starta autodarts-update.timer"
  log "Timer aktiv efter NTP-synk: systemctl status autodarts-update.timer"
}

print_next_steps() {
  local ts_display ts_login_hint=""
  if [[ -n "$CUSTOMER" ]]; then
    ts_display="autodarts-${CUSTOMER}"
  else
    ts_display="(Tailscale standardnamn — sätt CUSTOMER för autodarts-<kund>)"
  fi
  if [[ -z "$TS_AUTHKEY" ]]; then
    ts_login_hint="  Ingen TS_AUTHKEY användes — logga in: sudo tailscale up"
  fi

  cat <<EOF

${LOG_PREFIX} --- Klart (v0.1) ---

Autodarts är installerat för ${BOARD_USER}. Själva board-tjänsten sätts upp i Autodarts
interaktiva gränssnitt (en gång):

  sudo -u ${BOARD_USER} -H bash -lc 'autodarts'

  • Logga in / skanna QR, kalibrera kameror
  • I menyn "Service": installera tjänsten så brädet startar vid boot

Loggar (efter tjänsten är installerad):
  sudo -u ${BOARD_USER} journalctl --user -u autodarts.service -f

Uppdateringar:
  • OS: unattended-upgrades (säkerhet)
  • Autodarts: veckovis timer (söndag ~03:30, Persistent=true) kör \`autodarts update\`
  • Missad körning tas igen vid nästa boot, efter NTP-synk
  • Kontroll: systemctl list-timers autodarts-update.timer
  • Kontroll: journalctl -u autodarts-update.service
  • Kontroll: sudo -u ${BOARD_USER} -H autodarts --version
  • Manuellt: sudo -u ${BOARD_USER} -H autodarts update
  • Docs: https://autodarts.diy/getting-started/installation/

Nätverk:
  • WiFi återansluter utan gräns, strömspar av, land ${WIFI_COUNTRY}
  • NetworkManager laddas om utan omstart (SSH/Tailscale består)

Tailscale: sudo tailscale status
  Förväntat namn i Tailscale (om CUSTOMER satt): ${ts_display}
${ts_login_hint}

Dokumentation: https://github.com/WilliamLundqvist/autodarts-setup

EOF
}

main() {
  log "Startar Autodarts Pi-installation (v0.1)"
  require_root
  require_pi_arm64
  require_board_user

  apt_install_if_missing curl ca-certificates sudo

  configure_hostname
  configure_timezone
  configure_wifi_country
  configure_networkmanager
  configure_unattended_upgrades
  disable_unneeded_services
  install_tailscale
  install_autodarts_headless
  enable_user_linger
  install_uvc_hack
  install_autodarts_update_timer

  print_next_steps
  log "Installation finished."
}

main "$@"
