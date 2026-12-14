# autodarts-setup

Enkelt **one-liner**-skript för att förbereda en headless **Autodarts**-box på Raspberry Pi 4B (64-bit Raspberry Pi OS Lite) med **Tailscale**, OS-säkerhetsuppdateringar och veckovis uppdatering av Autodarts.

> **v0.1** — medvetet enkel. Testa alltid på riktig hårdvara innan kundleverans.

## Vad skriptet gör

| Steg | Beskrivning |
|------|-------------|
| Kontroller | Kräver root, `aarch64`, varnar om det inte ser ut som Raspberry Pi |
| Värdnamn | Sätter `autodarts-<CUSTOMER>` om `CUSTOMER` är satt |
| Tidszon | `Europe/Stockholm` (kan överskridas med `TZ`) |
| Nätverk | Oändliga återanslutningsförsök, WiFi-strömspar av, WiFi-land `SE` (`WIFI_COUNTRY`) |
| OS-uppdateringar | `unattended-upgrades` för säkerhetspatchar |
| Tailscale | Officiellt install-skript + `tailscale set --auto-update` |
| Autodarts | Officiell headless-install (`curl autodarts.sh/sh/install.sh`) som användaren `pi` (eller `BOARD_USER`) |
| Linger | `loginctl enable-linger` så användarens systemd-tjänster kan köra vid boot |
| Autodarts-uppdatering | Systemd-timer söndag ~03:30 med `Persistent=true` (tar igen en missad körning efter uppstart, efter NTP-synk) |
| (Valfritt) | `INSTALL_UVC_HACK=1` installerar [UVC-hack](https://autodarts.diy/getting-started/installation/) för flera USB-kameror |

**Autodarts-tjänsten** (systemd user unit) skapas *inte* automatiskt — det gör du i Autodarts eget terminalgränssnitt under **Service**, enligt [officiell dokumentation](https://autodarts.diy/getting-started/installation/).

## Förkrav

1. Flasha **Raspberry Pi OS Lite (64-bit)** med [Raspberry Pi Imager](https://www.raspberrypi.com/software/).
2. Aktivera **SSH** och sätt användare/lösenord (standard ofta `pi` om du skapar den).
3. Anslut **3 USB-kameror** och nätverk; boota Pi:n.
4. SSH:a in och kör one-linern.

## One-liner

```bash
curl -fsSL https://raw.githubusercontent.com/WilliamLundqvist/autodarts-setup/main/install.sh | sudo bash
```

Med kundnamn och Tailscale auth key (rekommenderat i produktion):

```bash
export CUSTOMER="lundqvist"
export TS_AUTHKEY="tskey-auth-..."
curl -fsSL https://raw.githubusercontent.com/WilliamLundqvist/autodarts-setup/main/install.sh | sudo -E bash
```

Alternativ: klona repot och kör lokalt:

```bash
git clone https://github.com/WilliamLundqvist/autodarts-setup.git
cd autodarts-setup
sudo CUSTOMER=lundqvist TS_AUTHKEY='tskey-auth-...' ./install.sh
```

Skriptet är **idempotent** — säkert att köra om.

## Miljövariabler

| Variabel | Standard | Beskrivning |
|----------|----------|-------------|
| `CUSTOMER` | *(tom)* | Kund-ID → värdnamn `autodarts-<CUSTOMER>` och Tailscale-hostname |
| `TS_AUTHKEY` | *(tom)* | Tailscale auth key; utan den skriver `tailscale up` ut en login-URL |
| `BOARD_USER` | `pi` | Linux-användare som kör Autodarts (officiell install utan sudo) |
| `TZ` | `Europe/Stockholm` | Systemtidszon |
| `WIFI_COUNTRY` | `SE` | WiFi-land, ISO 3166-1 alpha-2. Sparas som `cfg80211.ieee80211_regdom` |
| `AUTODARTS_BETA` | `0` | Sätt till `1` för beta-spår (`--beta` till officiellt install) |
| `INSTALL_UVC_HACK` | `0` | Sätt till `1` för att köra Autodarts UVC-hack (3 kameror / USB-bandbredd) |

Inga hemligheter hårdkodas i repot.

## Nätverk

Raspberry Pi OS Bookworm använder NetworkManager. Standard är fyra autoconnect-försök. Därefter ger NetworkManager upp, och WiFi-strömspar gör en svag länk ännu ostadigare. Skriptet gör därför följande till standard. Steget är idempotent.

`/etc/NetworkManager/conf.d/99-autodarts.conf`:

- `autoconnect-retries-default=0` under `[main]`. Profiler som har `connection.autoconnect-retries=-1` (NetworkManagers eget standardvärde) försöker då igen utan gräns. Värdet 0 betyder för alltid. Den globala gränsen läses från `[main]`. `connection.autoconnect-retries` ingår inte i de connection-defaults som Bookworm tillämpar, så den nyckeln skrivs inte dit.
- `wifi.powersave=2` under `[connection]`. Det är en giltig connection-default. 2 stänger av WiFi-strömspar.

Befintliga WiFi-profiler kan bära egna värden och åsidosätter då global default. De sätts med `nmcli` till `connection.autoconnect-retries 0` och `802-11-wireless.powersave 2`. På en aktiv WiFi-enhet stängs strömspar av direkt med `iw`, medan anslutningen lämnas uppe.

WiFi-land sätts till `SE`, eller till `WIFI_COUNTRY`. På Pi OS anropas `raspi-config nonint do_wifi_country`, som sparar `cfg80211.ieee80211_regdom` i `/boot/firmware/cmdline.txt` och tillämpar det med `iw reg set`. Om landet redan står i cmdline hoppas steget över.

När konfigurationsfilen ändras laddas NetworkManager om med `nmcli general reload`. Tjänsten startas inte om, så en installation över SSH eller Tailscale behåller sessionen.

Kontroll:

```bash
nmcli -g connection.autoconnect-retries,802-11-wireless.powersave connection show "PROFILNAMN"
iw reg get
```

Förväntat är `0` och `2 (disable)`, samt land `SE`.

## Efter installation — första gången

1. **Tailscale** — om du inte använde `TS_AUTHKEY`, följ länken som `tailscale up` visade (eller kör `sudo tailscale up` igen).
2. **Autodarts** — som board-användaren:

   ```bash
   sudo -u pi -H bash -lc 'autodarts'
   ```

   Logga in, koppla board, kalibrera kameror. Installera **Service** i menyn så daemonen startar vid boot.

3. **Kontrollera Tailscale** — från valfri enhet i tailnet: `tailscale status` eller admin-konsolen.

## Uppdateringar

| Komponent | Hur |
|-----------|-----|
| **Raspberry Pi OS** | `unattended-upgrades` (säkerhetsuppdateringar) |
| **Tailscale** | `tailscale set --auto-update` (satt av install-skriptet) |
| **Autodarts headless** | **Uppdateras inte automatiskt i bakgrunden** enligt [officiellt install-skript](https://autodarts.sh/sh/install.sh) — detta repo lägger till en **veckotimer** som kör `autodarts update`. Du kan även köra manuellt: `sudo -u pi -H autodarts update`. |
| **Autodarts Desktop** | Självuppdaterande via Velopack (inte relevant för headless) |

Timern `autodarts-update.timer` kör `autodarts update` söndagar runt 03:30. `Persistent=true` gör att en missad körning — Pi:n var avstängd — tas igen vid nästa uppstart. Pi:n har ingen RTC. På Bookworm startar en `OnCalendar`-timer redan efter `time-sync.target`, men det målet nås när `systemd-timesyncd` har startat och återställt senaste klockslag, innan NTP är klar. Skriptet aktiverar därför `systemd-time-wait-sync.service`. Timern drar in den tjänsten och väntar på den innan en missad körning bedöms. Uppdateringstjänsten väntar på samma synk och på `network-online.target`. Övrigt beteende är oförändrat, inklusive upp till 30 minuters `RandomizedDelaySec`.

Så här ser du att uppdateringen har körts:

```bash
systemctl list-timers autodarts-update.timer
journalctl -u autodarts-update.service
autodarts --version
```

`list-timers` visar nästa och senaste körning. `journalctl` visar om `autodarts update` lyckades. `autodarts` ligger på board-användarens PATH, så från en root-prompt:

```bash
sudo -u pi -H autodarts --version
```

Byt `pi` mot `BOARD_USER` om användaren heter något annat.

Källor:

- [Installation \| Autodarts Docs](https://autodarts.diy/getting-started/installation/) — headless, `autodarts update`, Service-menyn
- [autodarts.sh install.sh](https://autodarts.sh/sh/install.sh) — headless uppdateras via CLI, inte auto-updater som Desktop

## Nå brädan via Tailscale

När Pi:n är inloggad i ditt tailnet når du den på Tailscale-hostnamnet (t.ex. `autodarts-lundqvist`) eller dess Tailscale-IP. SSH:

```bash
ssh pi@autodarts-lundqvist
```

Autodarts webb/play sker via [play.autodarts.io](https://play.autodarts.io/) när boarden är kopplad till ditt konto — inte via en lokal webbport på Pi:n.

## Utveckling

Kör [ShellCheck](https://www.shellcheck.net/) på skriptet:

```bash
shellcheck install.sh
```

## Ej testat i denna miljö

Följande har **inte** körts på fysisk Raspberry Pi 4B i cloud-agent-miljön:

- Tailscale-inloggning och faktisk remote-åtkomst
- Autodarts headless-install, kamera-kalibrering och USB-bandbredd
- UVC-hack-kompilering på Pi
- systemd user service efter interaktiv setup i `autodarts`
- Veckotimer under verklig boot/linger, inklusive `Persistent=true` efter att Pi:n varit avstängd över en söndag
- NetworkManager-dropin, `nmcli` på en befintlig WiFi-profil, och reload utan tappad SSH- eller Tailscale-session
- WiFi-land via `raspi-config` (`WIFI_COUNTRY`)

**William bör verifiera på en riktig enhet:** full one-liner, tre kameror, ev. `INSTALL_UVC_HACK=1`, Service-menyn, omstart, Tailscale-SSH, att WiFi fortfarande är uppe efter installationen (`nmcli -g connection.autoconnect-retries,802-11-wireless.powersave connection show "PROFILNAMN"` och `iw reg get`), och att söndagstimern kör (eller testa manuellt: `sudo systemctl start autodarts-update.service`, sedan `systemctl list-timers autodarts-update.timer`, `journalctl -u autodarts-update.service` och `sudo -u pi -H autodarts --version`).
