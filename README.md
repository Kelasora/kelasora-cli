<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset=".github/assets/logo-dark.svg">
  <img src=".github/assets/logo.svg" alt="Kelasora" width="96">
</picture>

# kelasora

**One command that installs Kelasora on a server and looks after it.**

Install · update · roll back · back up · restore · live servers · daily checks

[![test](https://github.com/Kelasora/kelasora-cli/actions/workflows/test.yml/badge.svg)](https://github.com/Kelasora/kelasora-cli/actions/workflows/test.yml)
![Ubuntu 22.04 · 24.04](https://img.shields.io/badge/Ubuntu-22.04%20·%2024.04-E95420?logo=ubuntu&logoColor=white)
![Debian 12+](https://img.shields.io/badge/Debian-12%2B-A81D33?logo=debian&logoColor=white)
![Bash](https://img.shields.io/badge/bash-only-4EAA25?logo=gnubash&logoColor=white)

</div>

---

Kelasora is a learning platform for schools and institutes: a website, a management panel, video lessons and live
classes, all at one address. It ships as two private container images. This repository holds only the public part:
the `kelasora` command that puts those images on a server and keeps them running. It holds no key and names no
customer: everything else comes from the license code.

## Contents

- [Quick start](#quick-start)
- [Everyday commands](#everyday-commands)
- [Updates and rollbacks](#updates-and-rollbacks)
- [Backups and recovery](#backups-and-recovery)
- [Taking it off a server](#taking-it-off-a-server)
- [Live servers](#live-servers)
- [On the server](#on-the-server)

## Quick start

**You need**

| | |
|---|---|
| Server | Ubuntu 22.04 / 24.04 or Debian 12+, 4 cores, 8 GB RAM, 40 GB disk, a public IPv4 |
| Domain | the license's domain, with an `A` record pointing at the server |
| Ports | `80/tcp`, `443/tcp`, `443/udp` open in your provider's firewall |
| License | the license code (`LIC.…`) Kelasora gives you; nothing else |

**Run**

```bash
curl -fsSL https://raw.githubusercontent.com/Kelasora/kelasora-cli/main/get.sh | sudo bash
sudo kelasora install
```

`kelasora install` asks only for the **license code**. Kelasora (`kelasora.ir`) answers whether it may be installed on
this server, and with the domain it is for (the platform's address) and the key the images are downloaded with.
Then it:

1. checks DNS and the ports,
2. prepares the server (Docker, clock, swap, log limits),
3. creates the secrets and starts the database only if explicitly requested,
4. starts everything behind Caddy with a Let's Encrypt certificate,
5. prints a **setup link** and waits.

Open the link in your browser and finish there: database, first admin, SMS service, the four storage buckets, live servers and
the look. The link stands for the license code, so nothing is typed twice; it stops working once you are done.

Back in the terminal, the **recovery code** appears, once and whole. Keep it outside the server. If the terminal was
closed in the meantime, `sudo kelasora setup` shows the link again and goes on from there.

**Everything lives at one address**

| Address | What |
|---|---|
| `https://example.com` | the website |
| `https://example.com/panel` | the panel (the path is yours to choose: `--panel-path admin`) |
| `https://example.com/api` | the API |
| `https://example.com/s/…` | lasting links: forms and certificate checks (printed QR codes keep working) |

<details>
<summary><b>Install options</b></summary>

```text
--license CODE       the license code (asked for when left out)
--panel-path PATH    where the panel opens (default: panel)
--version V          a version other than the newest
--database URL       connect now to a separate database (postgres://…)
--local-database     explicitly create PostgreSQL on this server
--tls MODE           auto (Let's Encrypt) | internal (a test server) | own (/opt/kelasora/certs)
--restore            restore into --local-database or --database URL
--skip-dns-check     go on although the domain does not point here (behind a CDN)
--ip ADDRESS         public IPv4 of this server (found by itself otherwise)
--yes                ask nothing that has an answer already
```

</details>

**Later:** `sudo kelasora update` brings a new version, `sudo kelasora status` shows what runs, `sudo kelasora doctor`
checks everything. The license is checked with Kelasora on install and every few minutes after; if it ends, the
system shows only that, under its own name and logo, until it is renewed.

**One server per license.** The first server a code is installed on is approved by itself. On another server the
install stops until Kelasora approves it; a system moved to a new server keeps running for 7 days while it waits.

## Everyday commands

| Command | What it does |
|---|---|
| `kelasora setup` | the link to finish an installation in the browser, then the recovery code |
| `kelasora status` | what runs, and where |
| `kelasora update [VERSION]` | shows the release notes, backs up, updates; reverts compatible updates on failure (`--no-backup` when the backup bucket is out of reach) |
| `kelasora versions` | the versions there are, and which one runs |
| `kelasora rollback [VERSION]` | back to an earlier version (`--restore-backup` also brings its data back) |
| `kelasora logs [SERVICE]` | logs of `api`, `worker`, `app`, `mail`, `caddy`, `postgres` or `redis` |
| `kelasora restart [SERVICE]` | starts them again |
| `kelasora scale api=3 worker=2 app=1` | how many copies of each part run |
| `kelasora scale mail=1` | takes email for the addresses made in the panel, at port 25 (`mail=0` stops it) |
| `kelasora backup` | a backup now, into the backup bucket |
| `kelasora restore [NAME]` | lists the backups; with a name, restores one |
| `kelasora doctor` | checks the download key, DNS and everything the daily check looks at |
| `kelasora config domain NEW` | moves the platform to a new address |
| `kelasora config panel-path NEW` | moves the panel; links under `/s` stay as they are |
| `kelasora config tls auto\|internal\|own` | where the certificate comes from |
| `kelasora admin MOBILE "NAME"` | a new system admin, when the only one lost their number |
| `kelasora reset-two-factor MOBILE` | takes the second factor off a sign-in, when an admin lost their phone |
| `kelasora sms < sms.json` | another SMS service, when the one in use stopped working |
| `kelasora recovery-code` | the code that rebuilds this platform on another server |
| `kelasora uninstall [--purge]` | stops the platform; `--purge` takes all of it off this server ([more](#taking-it-off-a-server)) |
| `kelasora self-update` | the newest `kelasora` |

All of them run as root (`sudo`). `kelasora help` lists them on the server.

## Updates and rollbacks

```text
kelasora update
  ├─ download the new version and show what it brings
  ├─ back up the database                       (after you confirm; when it fails, nothing is updated)
  ├─ show a maintenance page
  ├─ migrate the tables, start the new version
  └─ check health and return to the previous version only if it can read the data
```

An update that did not work ends with a code other than 0, so a script that runs it knows.

Run `sudo kelasora self-update` before upgrading to platform 1.0.6 or later. CLI 1.2.1 checks
whether the previous version can read sealed identity fields. Keep a verified backup and the recovery code.
If the new API fails after sealing, maintenance stays on. Check `kelasora logs`, correct the cause,
then run `kelasora update VERSION` for the same version to repeat the health check.
An older reader requires `kelasora rollback --restore-backup` with its matching pre-upgrade backup.
Restoring loses every change made after the backup. Without that backup, repair the newer release in place.

The panel's **About** page shows the running version, and a newer one once the daily check has seen it.

## Backups and recovery

- The platform backs up its database every 6 hours into the backup bucket, with a checksum beside each dump.
  The last 14 days and one backup a month for a year are kept.
- `kelasora restore NAME` checks the checksum and restores in one transaction: a restore that stops halfway changes
  nothing.
- **A lost server:** on a new one, the recovery code is all it takes; it holds the license code too (Kelasora approves the new server).
- `kelasora doctor` says whether the code you kept is still the right one: another backup bucket, domain or panel path makes a new one.

  ```bash
  curl -fsSL https://raw.githubusercontent.com/Kelasora/kelasora-cli/main/get.sh | sudo bash
  sudo kelasora install --restore --local-database
  ```

- On platform 1.0.6 or later, `kelasora verify-backup` checks the latest database dump and restores it
  into an isolated, temporary PostgreSQL container. Cron runs this at 03:23 on the first of each month.
  Check the result in the installation history and /var/log/kelasora.log.
- The files of the buckets are copied to the backup bucket every night, each version once. That bucket must be private
  and separate from the others. `kelasora restore-files` puts back the files that are missing in their buckets; the
  monthly drill is of the database only.
- `kelasora watch` looks at the services every five minutes and texts the system admin when one does not answer, at most
  once an hour. It keeps quiet during an update or a restore, unless that takes more than half an hour.
  Updating the platform with this CLI refreshes the existing cron file. For an installation already
  running 1.0.6, `kelasora restart` also refreshes it and restarts services.

Every morning at 08:17 `kelasora check` looks at the disk, the services, the age of the last backup, the
certificate and the clock, and texts the system admin when something needs a hand. Work the platform gave up after several
attempts is counted there too (platform 1.0.9 or later); `kelasora retry` tries it again once its cause is gone.

## Taking it off a server

| Command | What it does |
|---|---|
| `kelasora uninstall` | stops the platform; the database and settings stay, `kelasora restart` starts it again |
| `kelasora uninstall --purge` | takes everything of Kelasora off this server |

`--purge` lists what goes and asks you to type the domain. Then it takes a last backup into the backup bucket, shows the
recovery code if you have not kept it yet, and deletes the containers, database, live server on the same machine, images,
settings, certificates, logs and the `kelasora` command. If the last backup fails, nothing is deleted;
`--no-backup` goes on without one. It also clears an installation that stopped halfway.

What stays: the files and backups in your buckets, Docker, swap, firewall rules, and anything else on the server.

## Live servers

Live classes run on live servers of their own: LiveKit, its recorder (Egress), Redis and Caddy. Add as many as you
need; the platform spreads classes across them and moves classes off one that fails.

| | |
|---|---|
| Server | 2 cores, 4 GB RAM, 20 GB disk, a public IPv4 |
| Domain | an `A` record such as `live.example.com` |
| Ports | `80/tcp`, `443/tcp`, `7881/tcp`, `7882/udp` |

```bash
curl -fsSL https://raw.githubusercontent.com/Kelasora/kelasora-cli/main/get.sh | sudo bash -s -- \
  liveserver install --domain live.example.com --platform https://example.com
```

The panel shows this exact command under **Settings → Connections → Add live server**. It ends with a connection
code starting with `LIVE1.`; paste it into the same form.

```bash
sudo kelasora liveserver code      # the connection code again
sudo kelasora liveserver status
sudo kelasora liveserver logs      # livekit or egress
sudo kelasora liveserver install   # updates it; its keys and code stay the same
sudo kelasora liveserver remove    # turn it off in the panel first, so its classes move
```

A live server on the platform's own machine needs the same command: it joins the platform's network, and the
platform's Caddy serves its address. Only `7881/tcp` and `7882/udp` are opened in addition.

## On the server

| Path | What |
|---|---|
| `/usr/local/bin/kelasora` | this command |
| `/opt/kelasora` | the platform: `.env` (root only), the files of each version, certificates |
| `/opt/kelasora-live` | a live server |
| `/etc/cron.d/kelasora` | the daily check; its log is `/var/log/kelasora.log` |

- No file of a user is kept on the server. Files, videos, class recordings and backups live in the buckets.
- The base images (Postgres, Redis, Caddy, LiveKit) come from the public mirror `ghcr.io/kelasora/mirror`, since
  Docker Hub is not reachable everywhere. A live server takes another one with `--mirror`.
- The recovery code and the connection code carry the platform's keys. Keep them somewhere safe and give them to no
  one.

### Choosing services during setup

With no database option, choose an existing PostgreSQL server or request a local one in the browser.
LiveKit is optional. For local LiveKit, point a separate domain at this host and open TCP 7881 and UDP 7882.
Use matching platform and CLI builds with the setup host helper. The CLI starts a temporary systemd unit
for up to two hours. Run `sudo kelasora setup` to resume, or `sudo kelasora setup-host` in another
terminal without systemd. See `journalctl -u kelasora-setup-host` for progress. Docker remains on the host.
