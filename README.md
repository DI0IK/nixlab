# Bare-Metal NixOS Homelab (`nixlab`), Cloud Ingress VPS & `samdj` VM

Declarative, multi-host NixOS configuration for:
1. **Homelab (`homelab`)**: Bare-metal Dell OptiPlex (Intel Core i5-8500, 96GB RAM, ~2TB NVMe) with ephemeral `tmpfs` root.
2. **Cloud Ingress VPS (`vps`)**: Public cloud gateway (Netcup VPS Lite 1 G12.5s, 2 vCore x86, 4GB RAM, 80GB SSD, UEFI, `tmpfs` `/` + Btrfs `@persist`/`@nix`, `zramSwap`) providing WireGuard VPN hub, HAProxy SNI-routing with PROXY Protocol v2, Coturn STUN/TURN, Mail/game server NAT forwarding, and independent external outage monitoring (Gatus + ntfy-sh).
3. **`samdj` Services VM (`samdj`)**: Proxmox KVM/UEFI VM (`tmpfs` `/` + Btrfs `@persist`/`@nix`, `zramSwap`) running native `nixos-mailserver` (+ Roundcube), Nextcloud, Vaultwarden, UniFi, and Einkaufsliste v2 (Podman OCI), connected to `vps` via WireGuard (`172.30.32.4`).

---

## Architecture Overview

### Homelab Host (`homelab`)
- **Storage Layout & Impermanence**:
  - `nodev."/"`: 16GB volatile `tmpfs` root (wiped on every reboot).
  - ESP: 1GB FAT32 at `/boot`.
  - Btrfs subvolumes: `@persist` mounted at `/persist` (`neededForBoot = true;`, `compress=zstd`), `@nix` at `/nix`, and a 32GB swapfile at `/.swapvol`.
  - NFS Shares: Declarative NFS mounts for media (`/data/media`) and Immich photo libraries (`/mnt/immich-library`, `/mnt/immich-external`, etc.).
- **Automated Lifecycle & Updates**:
  - **Renovate Bot**: Automatically updates flake inputs and OCI container digests in Git.
  - **System Auto-Upgrade**: `system.autoUpgrade` runs daily at 04:00 AM, pulling from `github:DI0IK/nixlab#homelab`.
- **Secrets Management**:
  - Encrypted via `sops-nix` using admin YubiKey and host Ed25519 SSH key (`/persist/etc/ssh/ssh_host_ed25519_key`).
- **Databases & Cache**:
  - Central host **PostgreSQL 16 with pgvector** (Forgejo, Authentik, Immich) and **Valkey** on `127.0.0.1:6379`.
- **Network & Ingress**:
  - WireGuard tunnel (`wg-vps`) connecting host to public VPS (`172.30.32.2`).
  - Traefik ingress with PROXY Protocol v2 and Let's Encrypt ACME certificates via Cloudflare DNS-01.
- **Automated Backups**:
  - Daily BorgBackup jobs targeting Hetzner Storage Box for persistent data and database dumps.

### Cloud Ingress VPS (`vps`)
- **Storage & Partitions (`hosts/vps/disk.nix`)**:
  - Declarative Disko layout with GPT, `512M` FAT32 `EF00` `/boot` (`systemd-boot`), `2G` random-encrypted swap, `1G` `tmpfs` `/`, and Btrfs `@persist` + `@nix` (`compress=zstd`).
- **WireGuard Hub & Dual-Port Access (`modules/services/network/wireguard-server.nix`)**:
  - Primary interface `wg0` listening on UDP `51820` (`mtu = 1350`) connecting Homelab (`.2`), Games Wing (`.3`), `samdj` (`.4`, plus `192.168.178.0/23`), Phone (`.10`), Tablet (`.11`), and Laptop (`.20`).
  - Kernel redirect forwarding OpenVPN UDP `1194` traffic to `51820` for restricted networks.
- **HAProxy Ingress & SNI Routing (`modules/services/network/haproxy.nix`)**:
  - Layer 4 SNI inspection on port `443`:
    - Homelab domains (`*.dominikstahl.dev`): Raw TCP pass-through with `send-proxy-v2` to `172.30.32.2:443`.
    - Local VPS services (`status.dominikstahl.dev`, `ntfy.dominikstahl.dev`) and `samdj.de` services (`mail.samdj.de`, `bitwarden.samdj.de`, `nextcloud.samdj.de`, `einkaufen.samdj.de`): Terminated locally on `127.0.0.1:8443` with Cloudflare DNS-01 ACME wildcard/service certs.
  - Port `22` forwarded directly to Forgejo Git SSH (`172.30.32.2:2222`); Port `853` forwarded to AdGuard DoT.
  - Admin SSH listening on port `2222`.
- **NAT Forwarding (`modules/services/network/vps-routing.nix`)**:
  - **Calagopus Wings (`172.30.32.3`):** Minecraft (`25565`), SFTP (`2022`), Valheim (`2456:2457`), Satisfactory (`7777`), Factorio (`34197`), and dynamic ports (`20000:20010`).
  - **Mail (`172.30.32.4`):** SMTP/Submission/IMAP/POP3/ManageSieve (`25`, `110`, `143`, `465`, `587`, `993`, `995`, `4190`).
- **Coturn STUN/TURN (`modules/services/network/coturn.nix`)**:
  - Listening on `3478` (TCP/UDP) with relay range `49152:49252` (UDP) for `turn.dominikstahl.dev`.
- **External Health Monitoring & Outage Alerting**:
  - **Gatus** (`status.dominikstahl.dev`) + **ntfy-sh** (`ntfy.dominikstahl.dev`).

### `samdj` Services VM (`samdj`)
- **Storage & Partitions (`hosts/samdj/disk.nix`)**:
  - Proxmox UEFI (OVMF) Disko layout: `2G` `tmpfs` `/`, `512M` FAT32 `/boot`, `4G` random-encrypted swap, and Btrfs `@persist` + `@nix` (`compress=zstd`).
- **WireGuard Tunnel (`modules/services/network/wireguard-samdj.nix`)**:
  - Connects to `vps` (`172.30.32.4/24`, `fd86:ea04:1115::4/64`) with post-quantum `PresharedKey` (`sops-nix`). All service ports are firewalled to `wg0` only (except SSH and UniFi on LAN).
- **Native NixOS Services & Containers**:
  - **Mail (`modules/services/apps/mail-samdj.nix`):** `nixos-mailserver` (`stateVersion = 5`) with Unbound DNSSEC resolver, Cloudflare DNS-01 ACME cert (`mail.samdj.de`), DKIM, PCRE regex virtual aliases, and Roundcube webmail.
  - **Nextcloud (`modules/services/apps/nextcloud-samdj.nix`):** Native `nextcloud35` + MariaDB + Redis + `user_oidc` (Authentik SSO via `sso.dominikstahl.dev`) + `smbclient`.
  - **Vaultwarden (`modules/services/apps/vaultwarden.nix`):** Native SQLite Vaultwarden (`bitwarden.samdj.de`).
  - **UniFi (`modules/services/apps/unifi.nix`):** Native `services.unifi` on LAN.
  - **Einkaufsliste (`modules/services/containers/einkaufsliste.nix`):** Podman OCI container (`einkaufen.samdj.de`).
- **Automated Backups & Monitoring**:
  - Daily BorgBackup (`hosts/samdj/backup.nix`) to Hetzner Storage Box; Prometheus `node-exporter` scraped by `homelab` at `172.30.32.4:9100`.

---

## Repository Structure

```
homelab-nix/
├── flake.nix                       <-- Multi-host flake (homelab, vps, samdj)
├── flake.lock                      <-- Lockfile maintained by Renovate
├── .sops.yaml                      <-- SOPS recipient keys (Admin YubiKey + host age keys)
├── secrets/
│   ├── secrets.yaml                <-- Homelab encrypted secrets
│   ├── vps.yaml                    <-- VPS encrypted secrets
│   └── samdj.yaml                  <-- samdj VM secrets (encrypt with sops before deploy)
├── hosts/
│   ├── homelab/                    <-- Bare-metal homelab host configuration
│   ├── vps/                        <-- Cloud Ingress VPS configuration
│   └── samdj/                      <-- Proxmox samdj services VM configuration
└── modules/
    ├── core/                       <-- Nix settings, base packages, users, impermanence
    ├── security/                   <-- Hardened SSH, firewall, SOPS, ACME, CrowdSec
    └── services/                   <-- Databases, media, apps, containers, network, monitoring
```

---

## Management & Operations

### Remote Rebuild & Deployment

```bash
# Homelab
nixos-rebuild switch --flake .#homelab --target-host dominik@homelab --use-remote-sudo

# Cloud Ingress VPS
nixos-rebuild switch --flake .#vps --target-host root@<vps-ip> --target-port 2222

# samdj Proxmox VM
nixos-rebuild switch --flake .#samdj --target-host dominik@192.168.179.102 --use-remote-sudo
```

Initial installation via `nixos-anywhere`:
```bash
nix run github:nix-community/nixos-anywhere -- --flake .#vps --extra-files ./extra root@<new-vps-ip> -p 2222
nix run github:nix-community/nixos-anywhere -- --flake .#samdj --extra-files ./extra root@<new-samdj-ip> -p 22
```

### Flake Evaluation & Formatting
```bash
nix eval .#nixosConfigurations.homelab.config.system.build.toplevel.drvPath
nix eval .#nixosConfigurations.vps.config.system.build.toplevel.drvPath
nix eval .#nixosConfigurations.samdj.config.system.build.toplevel.drvPath
nix fmt
```

### Managing Secrets
```bash
sops secrets/secrets.yaml
sops secrets/vps.yaml
sops secrets/samdj.yaml
```
