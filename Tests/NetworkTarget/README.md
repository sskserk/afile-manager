# Network target (047)

A real network on this Mac for developing and testing the Network feature: two SMB servers in Docker and three
Bonjour computers that only this Mac can see. Test/dev only; nothing here is part of the app.

## Commands

```sh
scripts/network-target.sh up       # start (idempotent); waits until every server lists its shares
scripts/network-target.sh status   # what runs; exit 1 if anything is missing
scripts/network-target.sh down     # stop, unmount its shares
scripts/network-tests.sh [--down]  # start if needed, run the network test suite (FM_NETWORK_TESTS=1)
```

Needs Docker Desktop running. The first `up` builds the image `afm-network-target:3` from `alpine:3.24.4`.

## Computers

| Bonjour name    | Address                            | Shares                                                       |
|-----------------|------------------------------------|--------------------------------------------------------------|
| AFM Dev NAS     | `smb://afm-dev-nas.local:14450`    | `public` guest read-write · `lab` guest read-write (the app's end-to-end test only) · `media` guest read-only · `private` user `afm` / `afm-dev-pass` |
| AFM Dev Studio  | `smb://afm-dev-studio.local:14451` | `work` user `dev` / `dev-pass`; no guest access, even to the share list |
| AFM Dev Vault   | `smb://afm-dev-vault.local:14452`  | as the Studio, but no test ever signs in to it: refusals are measured here (macOS shares one SMB session per server and user) |
| AFM Dev Offline | `smb://afm-dev-offline.local:14459`| advertised, nothing listens: the unreachable case             |

The accounts are fixed development accounts for these containers only.

## How it works

- `Dockerfile` + `entrypoint.sh`: Samba 4.23 (`samba-server`, `samba-common-tools`); the profile (`nas`, `studio`)
  writes `smb.conf`, the users and seed files. Ports are published on 127.0.0.1 and ::1 only.
- `advertise.swift`: registers each computer with `kDNSServiceInterfaceIndexLocalOnly`: a host record
  `<host>.local` → 127.0.0.1 and ::1 (with IPv4 alone every lookup waits ~5 s for IPv6) and an `_smb._tcp` service. Browsers on this Mac see them; nothing goes on the LAN.
  `scripts/network-target.sh` compiles it into `.build/network-target/` and keeps it running with a pid file.
- Always address the servers by host name: macOS's share listing fails against an IP (spec 047, research R3).

## Using it by hand

Finder: Go › Connect to Server… › `smb://afm-dev-nas.local:14450`. Terminal:
`smbutil view -g //afm-dev-nas.local:14450`, `mount_smbfs -N //guest@afm-dev-nas.local:14450/public /tmp/x`.

## On another computer of the LAN

    FM_NETWORK_HOST=<ssh host> scripts/network-target.sh up
    FM_NETWORK_HOST=<ssh host> scripts/network-tests.sh

The two Samba servers run in Docker on that computer (over `ssh`, its own `docker`; nothing else there is touched:
only the `afm-net-*` containers, the `afm-network-target` image and `~/afm-network-target`). Their ports are bound
to its LAN IPv4 address only, never to its global IPv6 addresses. This Mac's local-only advertiser points the same
names there: an A record and the IPv4-mapped AAAA (`::ffff:a.b.c.d`), so lookups don't wait for IPv6. SMB then
crosses the real network (latency, Wi-Fi). `down` with the same variable stops it there. Discovery stays local-only:
publishing on the LAN from a container needs the host's Avahi over D-Bus, which Docker's AppArmor profile refuses.
Tests that mount a target share take `NetworkTarget.exclusively`: macOS mounts a share once (EEXIST, 17).
