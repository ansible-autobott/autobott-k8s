# Transmission Role — Architecture & Decisions

## Overview

Deploys transmission in its own namespace (`k8s_transmission.namespace`, default `transmission`), with the
flood-for-transmission web UI and the daily cleanup of old torrents of autobott's bare-OS `roles/services/transmission`. The download directory is shared with the *arrs
(servarr role) and Samba through Unix permissions: root reserves it, and the config directory, for the namespace as
local PersistentVolumes (the volumes helper, `roles/foundation/_helpers/k8s_volumes`).

## Decisions

- **Settings rendered from the environment:** the home-operations image (`ghcr.io/home-operations/transmission`)
  renders `/config/settings.json` from `TRANSMISSION__<KEY>` variables at every start, with a default for every key it
  knows. So a setting changed in the web UI is reset at the next restart: set it in `settings` instead (e.g.
  `{"speed-limit-up": 100, "speed-limit-up-enabled": true}`). Limits of the image's template
  (`/defaults/settings.json.j2`): keys it doesn't list are ignored, numbers are whole numbers, and booleans are read
  as "non-empty string": the role passes `false` as an empty string. The role sets the download dir, the incomplete
  dir (off, Debian's default, as in autobott), the umask, the peer port and the RPC login; `settings` overrides them.
- **umask:** transmission's own `umask` setting (`umask`, an octal string, passed as the decimal number transmission
  reads), not a wrapper: downloads stay group-writable for the *arrs, which run as another user of the same group.
- **flood web UI:** an init container downloads the pinned flood-for-transmission release into
  `/config/web/flood-<version>` (once per version, checked against `web_ui.sha256`) and deletes older versions;
  `TRANSMISSION_WEB_HOME` points at it. `web_ui.flood: false` keeps the image's stock web UI.
- **Cleanup CronJob:** autobott's `transmission-cleanup.sh` ran from `cron.daily`. Here a CronJob runs the same script
  (`autoclean_schedule`, daily at 04:00 by default) against the RPC Service: one config file per `autoclean` target,
  in a Secret, as in autobott. The job mounts the download directory read-only, to check that a torrent is under its
  target; transmission deletes the files. The CronJob is suspended while `autoclean` is empty.
- **`rpc_clients`:** the namespaces whose pods may reach the RPC port (default `servarr`: the *arrs' download client
  is `transmission.transmission:9091`, URL base `/transmission/`). The ingress controller reaches the web UI, the
  cleanup job the RPC port; nothing else gets in.
- **Peer port:** without `expose_peer_port`, transmission only makes outgoing peer connections. With it, the
  `transmission-peers` Service turns into a LoadBalancer that k3s's ServiceLB publishes on the host's address (TCP and
  UDP), and a NetworkPolicy lets peers in from anywhere. Add the port to autobott's `k3s.servicelb_ports`, so the k3s
  role checks no host program uses it, and open it in the host firewall.
- **No VPN:** out of scope. The namespace of its own leaves room for one (a VPN sidecar needs `NET_ADMIN`, an
  exception to the `restricted` Pod Security level).
- **RPC login:** `rpc.username` and `rpc.password`, the password from the inventory secrets (required, unless `sso`
  is on) and kept in a Secret. The pod reads it at start: a new password applies after
  `kubectl -n transmission rollout restart deploy/transmission`.
- **Behind the cluster's Authelia (`sso`, default `false`):** with `sso: true` transmission is protected like the
  *arrs, and its own login is off.
  - The role has no Ingress: its service in `k8s_provision.services` (`roles/foundation/_helpers/k8s_services/defaults/main.yaml`) must have
    `authelia: true`. With `sso: true` the role labels its Service `autobott-k8s/sso: required`, and `provisioning/routes`
    refuses a service without `authelia: true`. Traefik then asks Authelia about every request, and a browser that
    isn't logged in goes to its portal. The web UI answers over HTTPS, at the service's host and
    `/transmission/web/` (on the vagrant VM `https://transmission.k3s.localhost:8446/transmission/web/`; set
    `link_path: /transmission/web/` in the service for the front page's link); over plain HTTP Authelia refuses every
    request (`400`). Authelia comes first (`run_role_k8s_authelia: true`): `provisioning/routes` fails the run when its
    Service doesn't exist.
  - The RPC login is off (`RPC_AUTHENTICATION_REQUIRED` false): `rpc.username` has no effect, `rpc.password` is not
    required and not passed to the pod, and the Secret `transmission` has no `rpc-password` key (one from an earlier
    run without `sso` is removed). The *arrs add transmission as a download client without credentials,
    `transmission.transmission:9091`; the image has its RPC whitelists off, so nothing else turns them away. The
    cleanup files carry no `USER` and `PASS`, and the script then calls `transmission-remote` without `-n` (it unsets
    both before it reads each file, so no file inherits the login of another).
  - This is safe because only the ingress controller, the namespace's own pods and the `rpc_clients` namespaces
    reach transmission (the NetworkPolicies, the same with or without `sso`): from `rpc_clients` the RPC needs no
    login, as the *arrs need it. The role applies the NetworkPolicies first, so no pod runs without its login before it
    is isolated. Before the Deployment it deletes the Ingresses of the namespace that reach transmission without
    Authelia's Middleware (left from a run without `sso`; the helper `k8s_sso_guard`): an Ingress
    comes back only from `provisioning/routes`, at the end of the play, behind Authelia. Until then
    transmission has no address (run `provisioning/routes` too when you run this role alone). Turning `sso` off (the
    Deployment brings the RPC login back) and then taking `authelia: true` off the service keeps that order, as long as you run the role first;
    with the label gone, `provisioning/routes` no longer insists on Authelia.
  - Clients that can't log in at the portal stop working through the Ingress: transmission remote GUIs and mobile
    apps on the RPC get a redirect to it. One that sends HTTP Basic auth with an Authelia user's login gets through
    where a `one_factor` rule applies (Authelia's default header authorization).

## Migrating from autobott

1. Stop and disable the bare-OS daemon: `systemctl disable --now transmission-daemon` (and turn off its autobott role,
   `run_role_transmission: false`).
2. Copy `resume/` and `torrents/` from `/var/lib/transmission-daemon/.config/transmission-daemon/` into `config_dir`,
   owned by the new `uid:gid`. Their download paths stay valid: the download directory is mounted at its host path.
3. Set the role to the old owner and paths:
   ```yaml
   k8s_transmission:
     uid: 105                     # id -u debian-transmission
     gid: 800                     # smbmedia, the group of the media directories
     umask: "0007"                # autobott's umask was a decimal number: 7 = "0007", 2 = "0002", 18 = "0022"
     downloads: {path: /media/downloads}  # the old transmission.download.path
     rpc: {username: torrent}     # the old remote_user
     autoclean:                   # copied as is
       - {name: sonarr, target: /media/downloads/tv-sonarr, days: 16}
   ```
   and move the `remote_password` secret to `k8s_transmission.rpc.password` in the inventory secrets (or set
   `sso: true` and drop it).
4. Deploy (`make run ... TAG=role_k8s_transmission`), then point the *arrs' download client at
   `transmission.transmission:9091` (without credentials when `sso` is on).

## Configuration Reference

| Setting (`k8s_transmission.*`) | Default | Purpose |
|--------------------------------|---------|---------|
| `namespace` | `transmission` | the namespace it deploys into (made by `provisioning/namespaces` or by hand) |
| `version` | `4.1.3` | image tag |
| `uid`, `gid`, `umask` | `568`, `568`, `"0002"` | user, group, umask of the downloads |
| `config_dir` | `/var/lib/autobott-k8s/transmission` | `/config`: settings, resume and torrent files, web UI |
| `downloads` | `{path: /srv/downloads, create: false}` | shared download directory, mounted at its path |
| `sso` | `false` | behind the cluster's Authelia, over HTTPS, with the RPC login off |
| `rpc` | `{username: transmission, password: ""}` | RPC login; password required without `sso` (inventory secrets) |
| `rpc_clients` | `[servarr]` | namespaces allowed to the RPC port: with `sso`, any pod in them controls transmission |
| `peer_port`, `expose_peer_port` | `51413`, `false` | peer port; publish it on the host |
| `web_ui` | flood `v1.0.1` | `{flood, version, sha256}` |
| `settings` | `{}` | other settings.json keys |
| `autoclean`, `autoclean_schedule` | `[]`, `"0 4 * * *"` | cleanup targets `{name, target, days}` and schedule |
| `resources` | 10m CPU / 64Mi requested, 1Gi limit | |

The namespace is `namespace` (default `transmission`), written again on its service in `k8s_provision.services`, named
`transmission` (`roles/foundation/_helpers/k8s_services/defaults/main.yaml`): nothing checks that they agree. Removing the app: turn the
role off and set `state: absent` on that service (the namespace and its PVs go, the host directories stay).

| File | Purpose |
|------|---------|
| `files/transmission-cleanup.sh` | autobott's cleanup script; changes: connects to `$HOST`, `USER`/`PASS` optional |
| `templates/secret.yaml.j2` | RPC password (none with `sso`); one cleanup config per `autoclean` target |
| `templates/configmap.yaml.j2` | the cleanup script |
| `templates/deployment.yaml.j2` | transmission, with the flood init container |
| `templates/service.yaml.j2` | `transmission` (RPC, web UI) and `transmission-peers` |
| `templates/cronjob.yaml.j2` | the cleanup |
| `templates/netpol.yaml.j2` | ingress controller, same namespace, `rpc_clients`, peers |
