# Stash Role — Architecture & Decisions

## Overview

Deploys Stash (media organizer) in its own namespace (`k8s_stash.namespace`, default `stash`), with the
rootless home-operations image
(`ghcr.io/home-operations/stash`). Its data directory and the libraries stay in host directories, reserved for the
namespace as local PersistentVolumes (the volumes helper, `roles/core/_helpers/k8s_volumes`).

## Decisions

- **Login:** stash has no login until you set one. On the first visit, run the setup wizard and then set a username
  and password in Settings → Security: until then, and without `sso`, stash is open to everyone the ingress reaches.
- **Behind the cluster's Authelia (`sso`, default `false`):** with `sso: true` stash is protected like the *arrs.
  - The role has no Ingress: stash's service in `k8s_provision.services` (`roles/foundation/provision/defaults/main.yaml`) must have
    `authelia: true`. With `sso: true` the role labels its Service `autobott-k8s/sso: required`, and `foundation/provision`
    refuses a service without `authelia: true`. Traefik then asks Authelia about every request, and a browser that
    isn't logged in goes to its portal. Stash answers over HTTPS, at the service's host (on the vagrant VM
    `https://stash.k3s.localhost:8446/`); over plain HTTP Authelia refuses every request (`400`). Authelia comes
    first (`run_role_k8s_authelia: true`): `foundation/provision` fails the run when its Service doesn't exist.
  - The switch changes nothing in stash itself: a login set in stash's own UI stays, and with `sso: true` it means
    logging in twice (Authelia, then stash). Leave stash without one (Settings → Security).
  - A stash without a login is safe behind Authelia because only the ingress controller reaches it (the
    NetworkPolicy, the same with or without `sso`). The role applies the NetworkPolicy first, so no pod runs before it
    is isolated. With `sso: true` it then deletes the Ingresses of the namespace that reach stash without Authelia's
    Middleware (left from a run without `sso`; the helper `k8s_sso_guard`): an Ingress comes back
    only from `foundation/provision` (phase routes), at the end of the play, behind Authelia. Until then stash has no
    address (run `foundation/provision` too when you run this role alone). Stash's Deployment is the same with or
    without `sso`, and a login set in its own UI stays.
  - Clients that can't log in at the portal stop working: stash API clients (scripts and apps that call `/graphql`
    with stash's API key) get a redirect to it. One that sends HTTP Basic auth with an Authelia user's login gets
    through where a `one_factor` rule applies (Authelia's default header authorization).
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
3. The pod only sees `data_dir` and the libraries, and the role sets the generated files, cache and blobs to
   `<data_dir>/generated`, `<data_dir>/cache` and `<data_dir>/blobs` (stash's environment overrides win over the
   config file). autobott kept them, and the scrapers, in paths of their own (`stash.paths.*`, under
   `/opt/stash/data/` by default, whatever `data_dir` was) and the plugins in `/opt/stash/plugins`. Move each into
   that place in `data_dir` first, and point `scrapers_path` and `plugins_path` in the config file at
   `<data_dir>/scrapers` and `<data_dir>/plugins`. The blobs hold the scene covers and the performer and studio
   images: left behind, stash starts without them.
4. Deploy (`make run ... TAG=role_k8s_stash`).

## Configuration Reference

| Setting (`k8s_stash.*`) | Default | Purpose |
|-------------------------|---------|---------|
| `namespace` | `stash` | the namespace it deploys into (made by `foundation/provision` or by hand) |
| `version` | `0.31.1` | image tag |
| `uid`, `gid`, `umask` | `568`, `568`, `"0002"` | user, group and umask |
| `data_dir` | `/var/lib/autobott-k8s/stash` | stash's data, at its host path |
| `config_file` | `config.yml` | config file in `data_dir` |
| `sso` | `false` | behind the cluster's Authelia, over HTTPS; a login set in stash's own UI stays |
| `volumes` | `[]` | libraries: `{name, path, read_only: false, create: false}` |
| `resources` | 50m CPU / 256Mi requested, 2Gi limit | |

The namespace is `namespace` (default `stash`), written again on its service in `k8s_provision.services`, named
`stash` (`roles/foundation/provision/defaults/main.yaml`): nothing checks that they agree. Removing the app: turn the
role off and set `state: absent` on that service (the namespace and its PVs go, the host directories stay).
