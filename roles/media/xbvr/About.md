# XBVR Role — Architecture & Decisions

## Overview

Deploys XBVR (VR video organizer) in its own namespace (`k8s_xbvr.namespace`, default `xbvr`), with the
official image (`ghcr.io/xbapps/xbvr`). Its data directory and the libraries stay in host directories, reserved for the namespace as local PersistentVolumes (the volumes helper, `roles/core/_helpers/k8s_volumes`).

## Decisions

- **Login:** XBVR has an optional basic auth for its web UI (`UI_USERNAME`/`UI_PASSWORD`). Set `ui.username` and
  `ui.password` (inventory secrets): without them, and without `sso`, the UI is open to everyone the ingress
  reaches. The pod reads them at start: new credentials apply after `kubectl -n xbvr rollout restart deploy/xbvr`.
- **Behind the cluster's Authelia (`sso`, default `false`):** with `sso: true` XBVR is protected like the *arrs, and
  its own login is off.
  - The role has no Ingress: XBVR's service in `k8s_provision.services` (`roles/foundation/provision/defaults/main.yaml`) must have
    `authelia: true`. With `sso: true` the role labels its Service `autobott-k8s/sso: required`, and `foundation/provision`
    refuses a service without `authelia: true`. Traefik then asks Authelia about every request, and a browser that
    isn't logged in goes to its portal. XBVR answers over HTTPS, at the service's host (on the vagrant VM
    `https://xbvr.k3s.localhost:8446/`); over plain HTTP Authelia refuses every request (`400`). Authelia comes
    first (`run_role_k8s_authelia: true`): `foundation/provision` fails the run when its Service doesn't exist.
  - SSO replaces the UI login: XBVR gets no `UI_USERNAME`/`UI_PASSWORD`, and the role refuses `ui` credentials
    together with `sso: true` (the run fails, saying to remove `k8s_xbvr.ui`). Moving a host from `ui` to `sso`: drop
    `ui` and set `sso: true`. The role still applies the Secret `xbvr`, without data, so the old login leaves the
    cluster (this repo doesn't prune: a Secret dropped from the templates would keep it).
  - This is safe because only the ingress controller reaches XBVR (the NetworkPolicy, the same with or without
    `sso`). The role applies the NetworkPolicy first, so no pod runs without its login before it is isolated. Before
    the Deployment it deletes the Ingresses of the namespace that reach XBVR without Authelia's Middleware (left from
    a run without `sso`; the helper `k8s_sso_guard`): an Ingress comes back only from
    `foundation/provision` (phase routes), at the end of the play, behind Authelia. Until then XBVR has no address (run `foundation/provision` too when
    you run this role alone). Turning `sso` off applies the Deployment, which brings the UI login back (when `ui` is
    set); take `authelia: true` off the service after that run.
  - Clients that can't log in at the portal stop working: the VR players on xbvr's `/deovr` and `/heresphere`
    endpoints (DeoVR, HereSphere) get a redirect to it. One that sends HTTP Basic auth with an Authelia user's login
    gets through where a `one_factor` rule applies (Authelia's default header authorization).
- **Data directory at its host path:** passed as `-app_dir` and mounted at the same path in the pod: the database
  stores absolute paths into it.
- **ffmpeg:** XBVR downloads ffmpeg and ffprobe 4.2.1 from ffbinaries into `<data_dir>/bin` on start, when they are
  missing, and extracts them executable: nothing to add (autobott's role chmods them, which 0.4.40 no longer needs).
- **Websocket:** XBVR listens for its websocket on `127.0.0.1:9998` (`-ws_addr`) and proxies it through the web port
  at `/ws/`, so the Ingress and the Service only need port 9999.
- **umask wrapper:** `sh -c 'umask <umask> && exec /usr/bin/xbvr "$@"'` (the image's command), with the arguments
  for xbvr. `HOME` is `/tmp`: the root filesystem is read-only.
- **User and group, no `fsGroup`:** the pod runs as `uid`/`gid`; `fsGroup` would chown the libraries.
- **NetworkPolicy:** only the ingress controller reaches xbvr. DLNA (multicast discovery) is not included.

## Migrating from autobott

1. Stop and disable the bare-OS app: `systemctl disable --now xbvr` (and turn off its autobott role,
   `run_role_xbvr: false`).
2. Point the role at the old data directory and owner:
   ```yaml
   k8s_xbvr:
     data_dir: /media/DatosRaidZ_4x_WD8TB/xbvr_data
     uid: 1004                    # id -u xbvr
     gid: 800                     # smbmedia, the group of the media directories
     volumes:                     # the libraries, as they are: no create
       - {name: vr, path: /media/library/vr}
   ```
   and set `k8s_xbvr.ui.username` / `password` in the inventory secrets (or `sso: true` instead).
3. Deploy (`make run ... TAG=role_k8s_xbvr`).

## Configuration Reference

| Setting (`k8s_xbvr.*`) | Default | Purpose |
|------------------------|---------|---------|
| `namespace` | `xbvr` | the namespace it deploys into (made by `foundation/provision` or by hand) |
| `version` | `0.4.40` | image tag |
| `uid`, `gid`, `umask` | `568`, `568`, `"0002"` | user, group and umask |
| `data_dir` | `/var/lib/autobott-k8s/xbvr` | XBVR's data, at its host path |
| `sso` | `false` | behind the cluster's Authelia, over HTTPS; replaces `ui` |
| `ui` | `{username: "", password: ""}` | basic auth of the web UI: both or neither, neither with `sso` |
| `volumes` | `[]` | libraries: `{name, path, read_only: false, create: false}` |
| `resources` | 50m CPU / 256Mi requested, 2Gi limit | |

The namespace is `namespace` (default `xbvr`), written again on its service in `k8s_provision.services`, named
`xbvr` (`roles/foundation/provision/defaults/main.yaml`): nothing checks that they agree. Removing the app: turn the
role off and set `state: absent` on that service (the namespace and its PVs go, the host directories stay).
