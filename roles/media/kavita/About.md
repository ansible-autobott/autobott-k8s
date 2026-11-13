# Kavita Role — Architecture & Decisions

## Overview

Deploys Kavita (books, comics and manga reader) in the `kavita` namespace, with the official image
(`docker.io/jvmilazz0/kavita`). Its config directory and the libraries stay in host directories, reserved for the
namespace as local PersistentVolumes (`roles/_helpers/k8s_namespaces/About.md`, "Host directories: local
PersistentVolumes").

## Decisions

- **Config directory on `/kavita/config`:** settings (`appsettings.json`), the SQLite database, covers and logs. The
  claim hides the image's own `/kavita/config`, and the pod's `/tmp` emptyDir hides `/tmp/config`, where the image
  keeps its default `appsettings.json`. So an init container (`seed-config`, without the `/tmp` emptyDir) copies the
  default settings on the first start. Kavita then replaces the default `TokenKey` with a random key of its own.
- **umask wrapper:** `sh -c 'umask <umask> && exec /bin/bash /entrypoint.sh'` (the image's entrypoint).
- **User and group, no `fsGroup`:** the pod runs as `uid`/`gid`; `fsGroup` would chown the libraries.
- **Libraries at their host path:** the paths of the libraries stored in the database keep working after a move.
- **NetworkPolicy:** only the ingress controller reaches Kavita.

## Migrating from autobott

autobott's bare-OS role kept Kavita's data inside its install directory (`/opt/kavita/install/<version>/Kavita/config`,
reached through the `latest` link), which it deletes when the version changes.

1. Stop and disable the bare-OS app: `systemctl disable --now kavita` (and turn off its autobott role,
   `run_role_kavita: false`).
2. Copy `/opt/kavita/install/latest/Kavita/config/` into `config_dir`, owned by the new `uid:gid`. Its
   `appsettings.json` holds the old `secrets.token_key`, so logins stay valid.
3. Set the role to the old owner and libraries:
   ```yaml
   k8s_kavita:
     uid: 1002                    # id -u kavita
     gid: 800                     # smbmedia, the group of the media directories
     volumes:                     # the libraries, as they are: no create
       - {name: books, path: /media/library/books}
   ```
4. Deploy (`make run ... TAG=role_k8s_kavita`).

## Configuration Reference

| Setting (`k8s_kavita.*`) | Default | Purpose |
|--------------------------|---------|---------|
| `state` | `present` | `absent` deletes the namespace and its PVs (host directories stay) |
| `namespace`, `version` | `kavita`, `"0.9.1"` | namespace, image tag |
| `uid`, `gid`, `umask` | `568`, `568`, `"0002"` | user, group and umask |
| `config_dir` | `/var/lib/autobott-k8s/kavita` | `/kavita/config` |
| `volumes` | `[]` | libraries: `{name, path, read_only: false, create: false}` |
| `ingress.host` | `kavita.<k8s.domain>` | |
| `resources` | 10m CPU / 128Mi requested, 1Gi limit | |
