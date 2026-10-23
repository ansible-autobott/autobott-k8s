# XBVR Role — Architecture & Decisions

## Overview

Deploys XBVR (VR video organizer) in the `xbvr` namespace, with the official image (`ghcr.io/xbapps/xbvr`). Its data
directory and the libraries stay in host directories, reserved for the namespace as local PersistentVolumes
(`roles/k8s/About.md`, "Host directories: local PersistentVolumes").

## Decisions

- **Login:** XBVR has an optional basic auth for its web UI (`UI_USERNAME`/`UI_PASSWORD`). Set `ui.username` and
  `ui.password` (inventory secrets): without them the UI is open to everyone the ingress reaches (there is no SSO
  front door on the cluster). The pod reads them at start: new credentials apply after
  `kubectl -n xbvr rollout restart deploy/xbvr`.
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
   and set `k8s_xbvr.ui.username` / `password` in the inventory secrets.
3. Deploy (`make run ... TAG=role_k8s_xbvr`).

## Configuration Reference

| Setting (`k8s_xbvr.*`) | Default | Purpose |
|------------------------|---------|---------|
| `state` | `present` | `absent` deletes the namespace and its PVs (host directories stay) |
| `namespace`, `version` | `xbvr`, `0.4.40` | namespace, image tag |
| `uid`, `gid`, `umask` | `568`, `568`, `"0002"` | user, group and umask |
| `data_dir` | `/var/lib/autobott-k8s/xbvr` | XBVR's data, at its host path |
| `ui` | `{username: "", password: ""}` | basic auth of the web UI: both or neither |
| `volumes` | `[]` | libraries: `{name, path, read_only: false, create: false}` |
| `ingress.host` | `xbvr.<k8s.domain>` | |
| `resources` | 50m CPU / 256Mi requested, 2Gi limit | |
