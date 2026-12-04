# Migration Guide: Netcup VPS (`vps`) & Proxmox VM (`samdj`)

This document covers what still needs to be updated in `nixlab` (`feat/vps-and-samdj-nixos`), SOPS secrets readiness, and the step-by-step cutover from:
- **Old `vps` (IONOS)** + **Old `samdj.de` (IONOS)** → **New Netcup VPS Lite 1 G12.5s (`vps`)**
- **Old `192.168.179.102` (Debian 11 Proxmox VM)** → **New NixOS Proxmox VM (`samdj`)**

---

## 1. SOPS Secrets Readiness

### `secrets/vps.yaml` (Mostly Ready)
- **Encrypted:** Yes (`*admin_yubikey` + `*vps_host`).
- **Present keys:** `system-ssh-key`, `wg-private-key`, `admin-password-hash`, `cloudflare-api-token`.
- **Still to check / add:**
  1. Verify `cloudflare-api-token` has `Zone:DNS:Edit` permissions for **both** `dominikstahl.dev` and `samdj.de`.
  2. Add `wg-samdj-psk` (`wg genpsk`) if enabling WireGuard post-quantum `PresharedKey` for `samdj`.
  3. *(Optional)* Move `user=medn:...` out of `modules/services/network/coturn.nix` into `secrets/vps.yaml`.

### `secrets/samdj.yaml` (Not Ready Yet)
- **Encrypted:** **No** — currently contains unencrypted `PLACEHOLDER` values.
- **`.sops.yaml`:** Missing `&samdj_host` age public key and `secrets/samdj\.yaml$` creation rule.
- **Required actions before deploying `samdj`:**
  1. Generate an Ed25519 host SSH key for `samdj` (`ssh-keygen -t ed25519 -N "" -f ./extra-samdj/persist/etc/ssh/ssh_host_ed25519_key`).
  2. Derive its age public key (`nix-shell -p ssh-to-age --run 'ssh-to-age < ./extra-samdj/persist/etc/ssh/ssh_host_ed25519_key.pub'`).
  3. Add `&samdj_host` and a `secrets/samdj\.yaml$` rule to `.sops.yaml`.
  4. Populate real values in `secrets/samdj.yaml` (including `mkpasswd -m sha-512` hashes for `mail-pass-{dominik,anja,sven,judith,manuel,services}`, `wg-private-key`, `wg-vps-psk`, `cloudflare-api-token`, `vaultwarden-admin-token`, `borg-repo-passphrase`, `system-ssh-key`, `admin-password-hash`, and registry pull tokens) and encrypt with:
     ```bash
     sops -e -i secrets/samdj.yaml
     ```

---

## 2. Config Changes Still Needed Before Cutover

1. **`modules/services/network/wireguard-samdj.nix`:**
   - Change `allowedIPs` to `[ "0.0.0.0/0" "::/0" ]` so inbound DNAT return traffic and outbound port `25` mail route through `vps` (while `wg-quick` keeps `192.168.178.0/23` LAN local).
   - Update `endpoint` to `<new-netcup-ip>:51820`.
2. **`modules/services/network/wireguard-vps.nix` (on `homelab`) & `calagopus-wings`:**
   - Update the `vps` WireGuard endpoint IP to `<new-netcup-ip>:51820`.
3. **`modules/services/network/wireguard-server.nix` + `hosts/vps/secrets.nix`:**
   - Add `presharedKeyFile = config.sops.secrets."wg-samdj-psk".path;` for the `samdj` peer (matching `wg-vps-psk` on `samdj`).
4. **`modules/services/apps/mail-samdj.nix`:**
   - Add `dkim.selector = "dkim";` so the existing `samdj.de.dkim.key` matches your current `dkim._domainkey.samdj.de` DNS TXT record.
   - Add `services.postfix.settings.main.smtp_bind_address = "172.30.32.4";` so outbound SMTP binds to `wg0`.
5. **Optional CIFS NAS mount (`hosts/samdj/default.nix`):**
   - If `//192.168.179.101/Server` (`/nas/server`) is still needed on `samdj`, declare it via `fileSystems."/nas/server"` with a `sops-nix` credentials file.

---

## 3. Step-by-Step Migration Procedure

### Phase A: Deploy New Netcup VPS (`vps`)
1. Order **Netcup VPS Lite 1 G12.5s** with **IPv4 enabled**.
2. In **Netcup SCP (`servercontrolpanel.de`)**:
   - Disable the `"netcup Mail block"` firewall rule to allow outbound port `25`/`465`/`587`.
   - Boot into the Netcup rescue / initial Linux image and verify `lsblk` (`/dev/vda` vs `/dev/sda`).
3. Prepare `./extra-vps/persist/etc/ssh/ssh_host_ed25519_key` (matching `&vps_host` in `.sops.yaml`, `chmod 600`) and deploy:
   ```bash
   nix run github:nix-community/nixos-anywhere -- \
     --flake .#vps \
     --extra-files ./extra-vps \
     root@<new-netcup-ip> -p 22
   ```
4. Update `homelab` (`wireguard-vps.nix`) and `calagopus-wings` endpoints to `<new-netcup-ip>:51820` and verify `wg show` handshakes.

### Phase B: Deploy New Proxmox VM (`samdj`)
1. Create a new Proxmox VM (**UEFI/OVMF**, `virtio-scsi`, `40–50 GB` disk, `8 GB` RAM) alongside `192.168.179.102`.
2. Boot a NixOS/Ubuntu live ISO with SSH enabled, verify `lsblk` (`/dev/sda`), and run:
   ```bash
   nix run github:nix-community/nixos-anywhere -- \
     --flake .#samdj \
     --extra-files ./extra-samdj \
     root@<new-proxmox-vm-ip> -p 22
   ```

### Phase C: Migrate Data from `192.168.179.102`
1. Stop all containers on `192.168.179.102`:
   ```bash
   ssh root@192.168.179.102 "docker stop \$(docker ps -q)"
   ```
   *(Keep `192.168.179.102` powered off afterward as an instant rollback.)*
2. Export Nextcloud MariaDB dump on `192.168.179.102` (while `nextcloud-db-1` is briefly up) and `rsync` persistent data to `/persist/...` on the new `samdj` VM:
   - **Maildirs:** `/data/mailu/mail/<user>@samdj.de/` → `/persist/var/vmail/samdj.de/<user>/mail/` (fix ownership `chown -R virtualMail:virtualMail /persist/var/vmail`)
   - **DKIM key:** `/data/mailu/dkim/samdj.de.dkim.key` → `/persist/var/dkim/samdj.de.dkim.key`
   - **Vaultwarden:** `/data/bitwarden/` → `/persist/var/lib/bitwarden_rs/` (`chown -R vaultwarden:vaultwarden`)
   - **Einkaufsliste v2:** `/data/einkaufslisteV2/` → `/persist/var/lib/einkaufslisteV2/`
   - **UniFi:** `/data/unifi/config/` → `/persist/var/lib/unifi/` (`chown -R unifi:unifi`)
   - **Nextcloud:** `/data/nextcloud/app/data/` → `/persist/var/lib/nextcloud/data/`, import SQL dump into MariaDB, and run `nextcloud-occ maintenance:data-fingerprint` + configure `user_oidc` for `https://sso.dominikstahl.dev`.

### Phase D: DNS & Netcup rDNS Cutover
1. Update Cloudflare `A`/`AAAA` records for `*.dominikstahl.dev` and `*.samdj.de` (`mail`, `bitwarden`, `nextcloud`, `einkaufen`) to `<new-netcup-ip>`.
2. Update `samdj.de` **SPF** TXT record to `<new-netcup-ip>`.
3. In **Netcup SCP → Network**, set **rDNS/PTR** for the new IPv4 and IPv6 to `mail.samdj.de`.
4. Verify all services, mail send/receive, Nextcloud OIDC login, and `homelab` Prometheus scraping (`172.30.32.4:9100`), then cancel both €2/mo IONOS VPSes.
