# RomM Role — Architecture & Decisions

## Overview

Deploys RomM (ROM manager and player) with its MariaDB in its own namespace (`k8s_romm.namespace`, default `romm`), with the official images
(`docker.io/rommapp/romm`, `docker.io/library/mariadb`, LTS). RomM's data and the database stay in host directories,
reserved for the namespace as local PersistentVolumes (the volumes helper, `roles/core/_helpers/k8s_volumes`).

## Decisions

- **One data directory, one mount:** `data_dir` holds `library` (the ROMs), `assets`, `resources`, `config` and
  `redis`, mounted together on `/romm`: RomM hardlinks between them, which only works inside one mount. Its `redis`
  subdirectory also goes on `/redis-data`, where RomM's internal valkey saves its snapshots.
- **Read-only root filesystem:** RomM's init keeps its pids, gunicorn config and cache in `/tmp`, and its entrypoint
  renders nginx's config into `/etc/nginx/conf.d`: both are emptyDirs. `HOME` is `/tmp`.
- **MariaDB:** its own Deployment and Service (`mariadb:3306`), on `db_dir`. It runs as the role's `uid`/`gid`. The
  password (`db_pass`, letters and digits only) is set for RomM's user and for root when MariaDB initializes
  `db_dir`, as in autobott: changing `db_pass` later needs the same change in MariaDB.
- **Secrets:** `db_pass`, `app_secret` (RomM's `ROMM_AUTH_SECRET_KEY`, at least 32 characters) and the metadata
  providers' keys come from the inventory secrets and go into Kubernetes Secrets; only the providers that are set are
  passed. The pods read them at start: new values apply after `kubectl -n romm rollout restart deploy/romm`.
- **umask wrapper:** `sh -c 'umask <umask> && exec /docker-entrypoint.sh /init'` (the image's entrypoint and
  command).
- **User and group, no `fsGroup`:** the pods run as `uid`/`gid`; `fsGroup` would chown the library.
- **NetworkPolicies:** the ingress controller reaches RomM, and RomM reaches MariaDB (same namespace). Nothing else
  gets in.
- **Login:** RomM asks for an admin user on the first visit.

## Migrating from autobott

autobott ran RomM with Docker Compose: `/opt/romm/{config,library}` and `/opt/romm/data/{assets,resources,redis}` on
the host, MariaDB in the Docker volume `romm_mysql_data`.

1. Stop the bare-OS stack (`docker compose down` in its directory) and turn off its autobott role
   (`run_role_romm: false`).
2. Move `/opt/romm/data/{assets,resources,redis}` up one level, next to `config` and `library`, and set
   `data_dir: /opt/romm`.
3. Copy MariaDB's data from the Docker volume `romm_mysql_data` into `db_dir`, then `chown -R <uid>:<gid> <db_dir>`:
   the files belong to the image's `mysql` user (999), and MariaDB runs as `uid` here. Set `mariadb_version` to the
   version the old server ran (autobott used `mariadb:latest`): MariaDB doesn't start on data from a newer version.
   Or dump the database and restore it into the new server instead.
4. Set `uid`/`gid` to the old `romm` user (`id -u romm`, `id -g romm`), or chown the directories, and move the
   secrets: `db_pass`, `app_secret` and the `integration` keys. autobott's `steamgridd_api_key` (a typo) is
   `steamgriddb_api_key` here.
5. Deploy (`make run ... TAG=role_k8s_romm`).

## Configuration Reference

| Setting (`k8s_romm.*`) | Default | Purpose |
|------------------------|---------|---------|
| `namespace` | `romm` | the namespace it deploys into (made by `foundation/provision` or by hand) |
| `version`, `mariadb_version` | `5.4.0`, `11.8.9` | image tags |
| `uid`, `gid`, `umask` | `568`, `568`, `"0002"` | user, group and umask |
| `data_dir` | `/var/lib/autobott-k8s/romm/data` | `/romm`: library, assets, resources, config, redis |
| `db_dir` | `/var/lib/autobott-k8s/romm/mariadb` | MariaDB's data |
| `db_pass`, `app_secret` | `""` | required, inventory secrets |
| `integration` | all `""` | metadata providers' keys, inventory secrets |
| `resources`, `mariadb_resources` | 50m / 512Mi, 2Gi limit; 10m / 128Mi, 1Gi limit | |

The namespace is `namespace` (default `romm`), written again on its service in `k8s_provision.services`, named
`romm` (`roles/foundation/provision/defaults/main.yaml`): nothing checks that they agree. Removing the app: turn the
role off and set `state: absent` on that service (the namespace and its PVs go, the host directories stay).
