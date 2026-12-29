# Jellyfin Role — Architecture & Decisions

## Overview

Deploys Jellyfin in its own namespace (`k8s_jellyfin.namespace`, default `jellyfin`), with the official image (`docker.io/jellyfin/jellyfin`). It reads the
media libraries that the *arrs and Samba write; root reserves them, and Jellyfin's own directories, for the namespace
as local PersistentVolumes (the volumes helper, `roles/foundation/_helpers/k8s_volumes`).

## Decisions

- **Read-only media:** Jellyfin only reads the libraries, so every media volume is mounted read-only unless it sets
  `read_only: false` (e.g. to let Jellyfin save artwork or subtitles next to the media).
- **Paths:** the data directory, and the config, cache and log directories, are mounted at their host path and passed
  to Jellyfin as `JELLYFIN_*_DIR`: its database stores absolute paths into them, and into the media. Empty
  `config_dir`, `cache_dir`, `log_dir` put them inside the data directory (`<data_dir>/config`, ...), as one volume.
  `XDG_CACHE_HOME` follows the cache directory (the image points it at `/cache`).
- **umask wrapper:** `sh -c 'umask <umask> && exec /jellyfin/jellyfin'` (the image's entrypoint).
- **User and group, no `fsGroup`:** the pod runs as `uid`/`gid`; `fsGroup` would chown the media libraries. To read
  media that only the media group can read, set `gid` to it.
- **NetworkPolicies:** the ingress controller reaches port 8096, and so do the pods of the namespaces in
  `allowed_namespaces` (e.g. `[servarr]`, for the *arrs' Connect → Jellyfin at `jellyfin.jellyfin:8096`).
- **Not included:** GPU transcoding (needs the GPU device in the pod, against the `restricted` Pod Security level),
  and DLNA and client auto-discovery (they need the host network or multicast). Clients connect through the Ingress;
  set `published_url` to the URL they should use.

## Migrating from the Debian package (autobott)

1. Stop and disable the bare-OS server: `systemctl disable --now jellyfin` (and turn off its autobott role,
   `run_role_jellyfin: false`).
2. Point the role at the package's directories, so the paths in the database keep working:
   ```yaml
   k8s_jellyfin:
     data_dir: /var/lib/jellyfin
     config_dir: /etc/jellyfin
     cache_dir: /var/cache/jellyfin
     log_dir: /var/log/jellyfin
     uid: 110                     # id -u jellyfin
     gid: 800                     # smbmedia, the group of the media directories
     volumes:                     # the libraries, as they are: no create
       - {name: tv, path: /media/library/tv}
   ```
3. Deploy (`make run ... TAG=role_k8s_jellyfin`). Root keeps the four directories owned by `uid:gid`.

## Configuration Reference

| Setting (`k8s_jellyfin.*`) | Default | Purpose |
|----------------------------|---------|---------|
| `namespace` | `jellyfin` | the namespace it deploys into (made by `provisioning/namespaces` or by hand) |
| `version` | `"12.2"` | image tag |
| `uid`, `gid`, `umask` | `568`, `568`, `"0002"` | user, group and umask |
| `data_dir` | `/var/lib/autobott-k8s/jellyfin` | Jellyfin's data directory |
| `config_dir`, `cache_dir`, `log_dir` | `""` (inside `data_dir`) | directories of their own |
| `volumes` | `[]` | media: `{name, path, read_only: true, create: false}` |
| `allowed_namespaces` | `[]` | namespaces allowed to port 8096 |
| `published_url` | `""` | `JELLYFIN_PublishedServerUrl` |
| `resources` | 100m CPU / 512Mi requested, 4Gi limit | |

The namespace is `namespace` (default `jellyfin`), written again on its service in `k8s_provision.services`, named
`jellyfin` (`roles/foundation/_helpers/k8s_services/defaults/main.yaml`): nothing checks that they agree. Removing the app: turn the
role off and set `state: absent` on that service (the namespace and its PVs go, the host directories stay).
