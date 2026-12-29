# Authelia Role — Architecture & Decisions

## Overview

Deploys Authelia (`ghcr.io/authelia/authelia`), the cluster's single sign-on: one login for every app behind it, like
Caddy's `forward_auth` and Authelia in front of the media apps on autobott's bare-OS hosts
(`../autobott/roles/web-base/authelia`). It only installs Authelia, in its own namespace (`k8s_authelia.namespace`,
default `authelia`): its Deployment, Service and NetworkPolicy, and the Traefik forwardAuth Middleware that the protected
apps' Ingresses name. It has no Ingress: the Ingresses come from `provisioning/routes`
(`roles/foundation/_helpers/k8s_services/defaults/main.yaml`), from the services in the inventory. Its database
stays in a host directory, reserved for the namespace as a local PersistentVolume (the volumes helper,
`roles/foundation/_helpers/k8s_volumes`). Users and sessions are its own: nothing is shared with a bare-OS Authelia.

## Decisions

- **One Authelia per cluster:** every protected app of the cluster shares it, so one login and one session cookie
  cover all the apps under the cookie's domain. On with `run_role_k8s_authelia` (default `false`). In
  `autobott-k8s.yaml` it runs after `provisioning/namespaces`, and before the apps.
- **The Middleware is this role's, the Ingresses are `provisioning/routes`':** the forwardAuth Middleware
  (`templates/middleware.yaml.j2`, named `middleware`, default `forwardauth`) sends every request of a protected route
  to Authelia's Service, `http://authelia.<namespace>.svc.cluster.local:9091/api/authz/forward-auth`. This role applies
  it last, after the Service. `provisioning/routes` makes the Ingresses that name it, and the portal's
  Ingress: the service `authelia` of `k8s_provision.services`, with `https_only: true` and no `authelia: true` (the
  portal can't sit behind itself). Differences between apps (one or two factors, groups) are Authelia rules, not more
  Middlewares.
- **Its own settings, written again on its service:** Authelia runs in `namespace` (default `authelia`), and never
  reads `provisioning/routes`. `provisioning/routes` names the Middleware in the Ingresses after the namespace of
  Authelia's service (`authelia` in `k8s_provision.services`) and `k8s_provision.authelia.middleware`
  (`<namespace>-<name>@kubernetescrd`). Write the same namespace and name in both: nothing compares them, but phase
  routes fails, before it routes anything, if the Middleware isn't in the service's namespace. To move Authelia,
  change both.
- **Users from the inventory:** `users`, with the fields of the bare-OS `authelia.users` (`username`, `password`,
  `email`, `displayname`, `groups`, `disabled`, `salt`); the passwords go in the inventory secrets. The role hashes
  them with bcrypt, as on bare-OS, but with a salt that stays the same between runs: the user's `salt` (22
  characters of `./A-Za-z0-9`, checked before anything is deployed), or, when it is empty or left out, one derived
  from the username and `secrets.session`. The bare-OS role's random salt changed every hash on every run; here the
  users file renders byte-identical, so a run restarts Authelia (and logs everyone out) only when a user changed.
  ansible-core hashes with the controller's libxcrypt when it finds it, and falls back to passlib (`libpass` and
  `bcrypt` in `requirements.txt`) otherwise: both give the same hash on every run, but not the same as each other, so
  the first run from a controller of the other kind restarts Authelia once.
- **Cookies and rules, in the bare-OS shape:**
  - `cookies` (`name`, `domain`, `authelia_url`): one session cookie per domain. The default is one cookie on
    `k3s.localhost`, with the portal at `https://auth.k3s.localhost`, which fits the vagrant VM: set your own on a real
    host. The portal's Ingress is the `authelia`
    service of `k8s_provision.services`: write the host of the `authelia_url` there too (nothing checks that they agree). A host
    whose browsers reach HTTPS on another port gives it in `authelia_url` (the vagrant VM:
    `https://auth.k3s.localhost:8446`).
  - The role refuses what Authelia refuses: an empty `cookies` or `rules` list, a cookie domain without a dot (bare
    `localhost`, hence the `k3s.localhost` default domain), and an `authelia_url` that isn't https or not on the
    cookie's domain or a host under it. Authelia's pod would never get ready, and the run would wait for it.
  - `rules` (`domain`: one pattern or a list, `policy`, optional `groups` and `resources`), like the bare-OS
    `authelia.sites`: the first rule that matches a request applies, and `default_policy: deny` refuses the rest, so
    an app that no rule covers stays closed. The default rule lets every user in on every host under the cluster
    domain with a password (`one_factor`).
- **HTTPS:** Authelia's portal must be https, and its session cookie only travels over HTTPS. Traefik serves every
  Ingress on its `websecure` entry point with its self-signed default certificate: on the vagrant VM the portal is
  `https://auth.k3s.localhost:8446/` (accept the certificate once). The portal's service has `https_only: true`
  (`websecure` only): it takes the password of every protected app, which plain HTTP would carry in clear text.
- **Authelia itself:**
  - Image pinned to the latest 4.39 release when the role was written (4.39.28; bare-OS pins 4.39.4).
  - SQLite in `data_dir` (`/data/db.sqlite3`): TOTP registrations survive restarts. Sessions live in memory: one
    replica, `Recreate`, and a restart logs everyone out, as on bare-OS (no Redis).
  - `secrets.session` and `secrets.storage_encryption_key` (same names as bare-OS) come from the inventory secrets
    and go into the Secret `authelia`. Authelia reads them from files (`AUTHELIA_SESSION_SECRET_FILE`,
    `AUTHELIA_STORAGE_ENCRYPTION_KEY_FILE`, and `AUTHELIA_NOTIFIER_SMTP_PASSWORD_FILE` with SMTP): the ConfigMap holds
    no secret. The storage key encrypts the database: Authelia doesn't start on a database encrypted with another
    key, so keep it.
  - Notifications go to `notification.txt` in `data_dir`, or to the SMTP server of `smtp` when `smtp.address` is set
    (same keys as bare-OS). Password reset and password change are off: the users come from the inventory.
  - Timeouts (inactivity 10m, expiration 1h, remember-me 1M) and the TOTP issuer as bare-OS.
  - Pod Security `restricted`: the pod runs as `uid`/`gid`, the owner of `data_dir` (as a non-root user the image's
    entrypoint runs `authelia` directly, without chown or su-exec), with a read-only root filesystem.
    `server.disable_healthcheck` keeps Authelia from writing `/app/.healthcheck.env` (for the image's Docker
    healthcheck) at start; the readiness probe asks `/api/health`.
  - Authelia reads its configuration, users and secrets at start: the pod template carries a checksum of the
    ConfigMap and the Secret, so a change rolls the pod.
  - NetworkPolicy: only the ingress controller reaches port 9091. That covers the portal and the forwardAuth calls,
    which Traefik makes itself.
- **Removing it:** turn the role off and set `state: absent` on its service: `provisioning/namespaces` deletes the namespace, with Authelia and the
  Middleware in it, and its PV (`data_dir` stays). Requests to the protected apps then never reach the app: Traefik
  drops a route whose Middleware is missing, and autobott's host-less catch-all answers. `provisioning/routes` fails while
  services still say `authelia: true`: take them out, or deploy Authelia again.

## Configuration Reference

| Setting (`k8s_authelia.*`) | Default | Purpose |
|----------------------------|---------|---------|
| `namespace` | `authelia` | the namespace it deploys into (made by `provisioning/namespaces` or by hand) |
| `middleware` | `forwardauth` | name of the forwardAuth Middleware; the same in `k8s_provision.authelia.middleware` |
| `version` | `4.39.28` | `ghcr.io/authelia/authelia` image tag |
| `uid`, `gid` | `568`, `568` | user and group Authelia runs as, owner of `data_dir` |
| `data_dir` | `/var/lib/autobott-k8s/authelia` | `/data`: the SQLite database and `notification.txt` (claim `data`) |
| `secrets.session`, `secrets.storage_encryption_key` | `""` | required, inventory secrets; storage key 20+ characters |
| `users` | `[]` | required: `{username, password, email, displayname?, groups?, disabled?, salt?}` |
| `cookies` | `authelia_session` on `k3s.localhost`, `https://auth.k3s.localhost` | `{name, domain, authelia_url}` |
| `rules` | `*.k3s.localhost`: `one_factor` | `{domain, policy, groups?, resources?}`; no match: denied |
| `timeout` | `{inactivity: 10m, expiration: 1h, remember_me: 1M}` | session lifetimes |
| `totp_issuer` | `Authelia` | issuer shown in the TOTP apps |
| `smtp` | `address: ""`: no mail, `notification.txt` | `{address, timeout, username, password, sender, identifier}` |
| `log_level` | `info` | |
| `resources` | 10m CPU / 64Mi requested, 256Mi limit | |

`smtp` keeps the bare-OS keys and defaults (`timeout: 5s`, `sender: "Authelia <admin@example.com>"`,
`identifier: localhost`); its password goes in the inventory secrets.

The namespace is `namespace` (default `authelia`), written again on its service in `k8s_provision.services`, named
`authelia`. Removing Authelia: turn the role off and set `state: absent` on that service (the namespace, the
Middleware and the PV go, `data_dir` stays). `provisioning/routes` has its own copy of the Middleware's name and of the
name of Authelia's service (`k8s_provision.authelia`, `roles/foundation/_helpers/k8s_services/defaults/main.yaml`); see also
`docs/deploy-model.md` ("Single sign-on").

| File | Purpose |
|------|---------|
| `templates/configuration.yml.j2` | Authelia's configuration, no secrets (in the ConfigMap) |
| `templates/users_database.yml.j2` | the users file, with the password hashes (in the Secret) |
| `templates/configmap.yaml.j2`, `templates/secret.yaml.j2` | the configuration; the secrets and the users file |
| `templates/deployment.yaml.j2` | Authelia, restarted by a checksum when its configuration, users or secrets change |
| `templates/pvc.yaml.j2` | the claim `data` on root's PV `<namespace>-data` |
| `templates/service.yaml.j2` | `authelia:9091` |
| `templates/netpol.yaml.j2` | only the ingress controller gets in |
| `templates/middleware.yaml.j2` | the forwardAuth Middleware of the protected apps |
