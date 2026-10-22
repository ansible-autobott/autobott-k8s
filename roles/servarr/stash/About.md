# Stash Role — Architecture & Decisions

## Overview

Deploys Stash (media organizer) in the `stash` namespace, with the rootless home-operations image
(`ghcr.io/home-operations/stash`). Its data directory and the libraries stay in host directories, reserved for the
namespace as local PersistentVolumes (`roles/k8s/About.md`, "Host directories: local PersistentVolumes").

## Decisions

- **Login:** stash has no login until you set one. On the first visit, run the setup wizard and then set a username
  and password in Settings → Security: until then stash is open to everyone the ingress reaches (there is no SSO front
  door on the cluster).
- **Data directory at its host path:** `data_dir` holds the config file (`config_file`), the database, metadata,
  generated files, cache, blobs and plugins, as in autobott. It is mounted at the same path in the pod: the config
  file and the database store absolute paths into it. Stash runs with `--config <data_dir>/<config_file>`, and
  stash's environment overrides place the generated files, cache and blobs (`STASH_GENERATED`, `STASH_CACHE`,
  `STASH_BLOBS`) in it; the database and metadata sit next to the config file by default.
- **umask wrapper:** `sh -c 'umask <umask> && exec /usr/bin/catatonit -- /entrypoint.sh "$@"'` (the image's
  entrypoint), with the arguments for stash.
- **User and group, no `fsGroup`:** the pod runs as `uid`/`gid`; `fsGroup` would chown the libraries. `HOME` is
  `/tmp`: the root filesystem is read-only.
- **Libraries at their host path:** the paths stored in the database keep working after a move.
- **Plugins:** the image installs the Python requirements of plugins and scrapers from `/config/plugins` and
  `/config/scrapers` only. Plugins under `data_dir` that need Python packages have to bring them along.
- **NetworkPolicy:** only the ingress controller reaches stash.

## Migrating from autobott

1. Stop and disable the bare-OS app: `systemctl disable --now stash` (and turn off its autobott role,
   `run_role_stash: false`).
2. Point the role at the old data directory and config file:
   ```yaml
   k8s_stash:
     data_dir: /media/DatosRaidZ_4x_WD8TB/stashapp_data
     config_file: config.yaml
     uid: 1003                    # id -u stash
     gid: 800                     # smbmedia, the group of the media directories
     volumes:                     # the libraries listed in config.yaml, as they are: no create
       - {name: library, path: /media/library/stash}
   ```
3. autobott's template set `plugins_path` to `/opt/stash/plugins`, which the pod can't see: move the plugins under
   `data_dir` (e.g. `<data_dir>/plugins`) and change `plugins_path` in the config file.
4. Deploy (`make run ... TAG=role_k8s_stash`).

## Configuration Reference

| Setting (`k8s_stash.*`) | Default | Purpose |
|-------------------------|---------|---------|
| `state` | `present` | `absent` deletes the namespace and its PVs (host directories stay) |
| `namespace`, `version` | `stash`, `0.31.1` | namespace, image tag |
| `uid`, `gid`, `umask` | `568`, `568`, `"0002"` | user, group and umask |
| `data_dir` | `/var/lib/autobott-k8s/stash` | stash's data, at its host path |
| `config_file` | `config.yml` | config file in `data_dir` |
| `volumes` | `[]` | libraries: `{name, path, read_only: false, create: false}` |
| `ingress.host` | `stash.localhost` | |
| `resources` | 50m CPU / 256Mi requested, 2Gi limit | |
