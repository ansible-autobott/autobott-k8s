# Servarr Role — Architecture & Decisions

## Overview

Deploys the *arr apps — sonarr, radarr, lidarr, whisparr and prowlarr — together in the `servarr` namespace. Same apps
as autobott's bare-OS `roles/servarr/*`: their config stays in host directories, and they share the media and download
directories with transmission, jellyfin and Samba through Unix permissions. Root reserves these directories for the
namespace as local PersistentVolumes (`roles/k8s/About.md`, "Host directories: local PersistentVolumes").

## Decisions

- **One namespace, one `state` per app:** the *arrs talk to each other all the time (prowlarr pushes indexers to the
  others, they search through it), so they share a namespace, where a NetworkPolicy lets them in. Each app has its
  own `state` (default `absent`): `absent` deletes its Deployment, Service, Ingress and config claim, and root deletes
  the claim's PersistentVolume; the config directory stays on the host. The role's own `state: absent` deletes the
  namespace with every app in it.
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

- **Forms login:** there is no SSO front door on the cluster (autobott puts Authelia in front of the bare-OS apps), so
  every app asks for its own login: `<APP>__AUTH__METHOD` (`auth_method`, default `Forms`) and
  `<APP>__AUTH__REQUIRED=Enabled`, which the apps read from the environment. On the first visit, the app asks for a
  user and password. Everything else is set in the app's UI and stored in its config directory.
- **Listen address and port from the environment:** `<APP>__SERVER__BINDADDRESS=*` and `<APP>__SERVER__PORT=<port>`
  win over `config.xml`. A `config.xml` from autobott's bare-OS install binds to `127.0.0.1` (its `bind_ip`, behind
  Caddy): without them the migrated app would only listen inside its pod and never get ready.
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
3. Deploy (`make run ... TAG=role_k8s_servarr`). The app keeps its database, settings and API key. Download client
   and inter-app URLs change to the in-cluster ones above.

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
| `apps.<app>.auth_method` | `Forms` | `Forms`, `Basic`, `External` or `None` |
| `apps.<app>.config_dir` | `""` (`<data_dir>/<app>`) | the app's config directory |
| `apps.<app>.volumes` | `[]` | names of the shared volumes it mounts |
| `apps.<app>.uid`, `gid`, `umask` | role values | per-app override |
| `apps.<app>.resources` | 10m CPU / 128Mi requested, 1Gi limit | |

| File | Purpose |
|------|---------|
| `tasks/main.yaml` | checks, host directories, namespace, deletes absent apps, applies the manifests |
| `templates/pvc.yaml.j2` | a claim per shared volume and per app config |
| `templates/deployment.yaml.j2`, `service.yaml.j2`, `ingress.yaml.j2` | one per present app |
| `templates/netpol.yaml.j2` | ingress controller → app ports; pods of the namespace → each other |
