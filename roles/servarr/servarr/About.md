# Servarr Role — Architecture & Decisions

## Overview

Deploys the *arr apps — sonarr, radarr, lidarr, whisparr and prowlarr — together in the `servarr` namespace. Same apps
as autobott's bare-OS `roles/servarr/*`: their config stays in host directories, and they share the media and download
directories with transmission, jellyfin and Samba through Unix permissions. Root reserves these directories for the
namespace as local PersistentVolumes (`roles/_helpers/k8s_namespaces/About.md`, "Host directories: local
PersistentVolumes"). The apps sit behind the cluster's Authelia, without a login of their own.

## Decisions

- **One namespace, one `state` per app:** the *arrs talk to each other all the time (prowlarr pushes indexers to the
  others, they search through it), so they share a namespace, where a NetworkPolicy lets them in. Each app has its
  own `state` (default `absent`): `absent` deletes its Deployment, Service, Ingresses (`<app>` and `<app>-bypass`)
  and config claim, and root deletes the claim's PersistentVolume; the config directory stays on the host. The
  role's own `state: absent` deletes the namespace with every app in it.
- **Images:** the rootless builds of home-operations (`ghcr.io/home-operations/<app>`): they run as any uid, keep
  their state in `/config`, and work with a read-only root filesystem. LinuxServer images are not used: their umask
  setting doesn't work without root, and they have no whisparr. Pinned versions:

  | App | Version | Channel |
  |-----|---------|---------|
  | sonarr | `4.0.20.3012` | the last v4 build: v5 is a pre-release whose database upgrade is one way |
  | radarr | `6.4.4.10685` | upstream stable |
  | lidarr | `3.1.6.5078` | develop: the image has no stable builds |
  | whisparr | `2.0.0.2151` | nightly, as in autobott |
  | prowlarr | `2.6.5.5623` | upstream stable |

- **Behind the cluster's Authelia:** as on autobott's bare-OS hosts, one Authelia login opens every app, and the apps
  have no login of their own.
  - Every app's Ingress carries the annotation of the cluster's forwardAuth Middleware (`k8s_sso_middleware_ref`,
    `roles/base/k8s_access/About.md`, "Single sign-on"): Traefik asks Authelia about every request (bypass paths aside, below),
    and a browser that isn't logged in goes to its portal. The apps answer over HTTPS, at
    `https://<app>.<k8s.domain>/` (on the vagrant VM `https://<app>.k3s.localhost:8446/`); over plain HTTP Authelia
    refuses every request (`400`).
  - The apps' own login is off: `<APP>__AUTH__METHOD=External` (an auth proxy in front of the app) and
    `<APP>__AUTH__REQUIRED=Enabled`, from the environment. Everything else is set in the app's UI and stored in its
    config directory.
  - Authelia comes first (`run_role_k8s_authelia: true`, role `web-base/authelia`): Traefik drops a route whose
    Middleware doesn't exist, and its requests go to whatever else answers the host. So root, before it creates the
    namespace, checks that the Middleware exists and fails the run otherwise (`k8s_namespaces_sso`, set when an app is
    `present`).
  - `External` is safe because only Traefik reaches the apps from outside their namespace: the NetworkPolicies let
    in the ingress controller and the namespace's own pods, nothing else. The role applies them first, and the
    Ingresses before the Deployments, so no app runs without its login before it is isolated and behind Authelia
    (a first deploy, or the Ingress of an older deploy that has no Middleware yet).
- **Bypass paths:** the tools that call an app's API (scripts, other apps) send its API key and can't log in at
  Authelia's portal. `apps.<app>.bypass` lists the paths that skip Authelia for them, like `authelia_except_paths` in
  autobott's Caddy vhosts: `bypass: [/api]`. Default none: the whole app stays behind Authelia. Caddy matches those
  entries exactly (`/rest` plus `/rest/*` for a subtree), while an entry here covers the paths below it: port
  `/rest/*` as `/rest`.
  - The role renders them as a second Ingress, `<app>-bypass`: the same host, one `Prefix` path per entry and no
    Middleware annotation. Traefik takes the route with the longer rule, so those paths go straight to the app, and
    everything else (`/`, the UI, `/initialize.json`, which gives out the API key) still goes through Authelia.
  - An entry covers the paths below it: `/api` covers `/api/v3/system/status`, but not `/api` itself nor `/apix`. The
    Ingress path ends in `/` for that: Traefik reads a `Prefix` as a plain string prefix, so `/api` would let
    `/apix` through too.
  - Only the *arrs have the setting. Their API asks for the app's API key even with `External` login (`401` without
    it): the key is all that protects a bypassed path, and it stays secret as long as the UI, which hands it out,
    stays behind Authelia. The other apps behind Authelia have no login of their own left, so a bypass would open
    them to anyone.
  - An entry is an absolute path of letters, digits and `._~/-`, without a trailing `/`, and not `/` alone: `/` would
    put the whole app outside Authelia. The run fails otherwise, naming the app and the entry.
  - Bypassed paths answer over HTTPS only (`websecure` entrypoint): over plain HTTP Authelia refuses them (`400`).
  - This repo doesn't prune, so the role deletes `<app>-bypass` itself, before it applies anything else: when
    `bypass` is emptied, and with the app when its `state` is `absent`. A shorter list is applied as it is.
- **whisparr's settings in its `config.xml`:** whisparr 2.0 reads no `WHISPARR__*` variable (its binaries have no
  support for options from the environment, unlike sonarr's), so the environment above does nothing for it. An init
  container, `config-xml` (whisparr's image, with its own `sh`, `sed` and `grep`), writes `AuthenticationMethod
  External`, `AuthenticationRequired Enabled`, `BindAddress *` and `Port <port>` into `/config/config.xml` before
  every pod start: it replaces an element that is there, adds a missing one before `</Config>`, and starts a
  missing file (fresh install) as `<Config></Config>`, which whisparr completes, API key included. It runs as the
  app's user, with its umask.
- **Listen address and port from the environment:** `<APP>__SERVER__BINDADDRESS=*` and `<APP>__SERVER__PORT=<port>`
  win over `config.xml` (whisparr's init container writes them into it). A `config.xml` from autobott's bare-OS
  install binds to `127.0.0.1` (its `bind_ip`, behind Caddy): without them the migrated app would only listen inside
  its pod and never get ready.
- **umask wrapper:** the container runs `sh -c 'umask <umask> && exec /usr/bin/catatonit -- /entrypoint.sh'` (the
  image's entrypoint), so the files the app writes stay group-writable (`0002`) for the other apps of the media
  group.
- **User and group, no `fsGroup`:** the pods run as `uid`/`gid` (`runAsUser`/`runAsGroup`), the owner of the host
  directories. `fsGroup` would make the kubelet chown the whole media library.
- **Mounts at the host path:** shared volumes are mounted at their host path (`/srv/media` in the pod is
  `/srv/media` on the host), so the paths stored in the apps' databases keep working after a move from the bare-OS
  install. The config directory is mounted on `/config`.
- **NetworkPolicies:** the ingress controller reaches the app ports, and the namespace's pods reach each other.
  Nothing else gets in. Egress is open: the apps need indexers, metadata providers and download clients.
- **In-cluster URLs:** download client `transmission.transmission:9091` (the transmission role lets the `servarr`
  namespace in), jellyfin `jellyfin.jellyfin:8096` (once the jellyfin role lists `servarr` in its
  `allowed_namespaces`), prowlarr ↔ apps `http://<app>.servarr:<port>` (e.g. `http://sonarr.servarr:8989`).
- **`Recreate` updates:** the apps keep SQLite databases in their config directory, so two pods never run on it at
  once.

## Migrating from autobott

For each app, on a host where autobott installed it:

1. Stop and disable the bare-OS app: `systemctl disable --now <app>.service` (and turn off its autobott role,
   `run_role_<app>: false`).
2. Point the app at its old state and owner:
   ```yaml
   k8s_servarr:
     gid: 800                       # smbmedia, the group of the media directories
     umask: "0007"
     volumes:                       # the media directories, as they are: no create
       - {name: tv, path: /media/library/tv}
       - {name: downloads, path: /media/downloads}
     apps:
       sonarr:
         state: present
         config_dir: /opt/sonarr/data
         uid: 1001                  # id -u sonarr
         volumes: [tv, downloads]
   ```
3. Deploy (`make run ... TAG=role_k8s_servarr`), with the cluster's Authelia already deployed or enabled in the same
   run. The app keeps its database, settings and the API key of its `config.xml`. Its login and listen address come
   from the role: the environment wins over `config.xml`, and whisparr's init container rewrites its auth and bind
   settings at every pod start. Download client and inter-app URLs change to the in-cluster ones above.

## Configuration Reference

| Setting (`k8s_servarr.*`) | Default | Purpose |
|---------------------------|---------|---------|
| `state` | `present` | `absent` deletes the namespace and its PVs (host directories stay) |
| `namespace` | `servarr` | |
| `data_dir` | `/var/lib/autobott-k8s/servarr` | parent of the apps' config directories |
| `uid`, `gid`, `umask` | `568`, `568`, `"0002"` | user, group and umask of every app |
| `volumes` | `[]` | shared host directories: `{name, path, read_only: false, create: false}` |
| `apps.<app>.state` | `absent` | `present` deploys the app |
| `apps.<app>.version` | see the table above | image tag |
| `apps.<app>.port`, `host` | app port, `<app>.<k8s.domain>` | Service port and Ingress host |
| `apps.<app>.bypass` | `[]` | paths that skip Authelia, e.g. `[/api]`: see "Bypass paths" above |
| `apps.<app>.config_dir` | `""` (`<data_dir>/<app>`) | the app's config directory |
| `apps.<app>.volumes` | `[]` | names of the shared volumes it mounts |
| `apps.<app>.uid`, `gid`, `umask` | role values | per-app override |
| `apps.<app>.resources` | 10m CPU / 128Mi requested, 1Gi limit | |

| File | Purpose |
|------|---------|
| `tasks/main.yaml` | checks, host directories, namespace, deletes absent apps and stale bypasses, applies manifests |
| `templates/pvc.yaml.j2` | a claim per shared volume and per app config |
| `templates/deployment.yaml.j2` | one per present app; whisparr's with the `config-xml` init container |
| `templates/service.yaml.j2` | one per present app |
| `templates/ingress.yaml.j2` | one per present app, behind Authelia's Middleware; `<app>-bypass` for `bypass` paths |
| `templates/netpol.yaml.j2` | ingress controller → app ports; pods of the namespace → each other |
