# AutoBott K8s — Agent Guide

Ansible playbooks that deploy self-hosted apps to Kubernetes, on the hosts and with the inventory of AutoBott.

## Project Overview

- **autobott** (sibling repo, `../autobott`) manages the Debian hosts: base system, security, bare-OS services,
  and the single-node k3s cluster (`roles/k8s/k3s`), with the host side of deploying to it.
- **autobott-k8s** (this repo) deploys apps onto that cluster. Every role generates Kubernetes manifests (Jinja
  templates) and applies them through the cluster API. It only talks to the API. The cluster must already be there,
  and what deploying needs on the host comes from autobott's k3s role: the admin kubeconfig, the deploy user
  `kubeans`, a copy of the cluster's CA and two packages. In the cluster, it adds its `autobott` account
  (`roles/base/k8s_access`). The cluster-wide software it adds is cert-manager and db-operator (`roles/core/`), which
  makes the apps' databases, and the CloudNativePG operator, behind the shared PostgreSQL (`core/postgres`).
- **Same inventory as autobott:** same hosts, `host_vars`, sops secrets and key. This repo's settings live next to
  autobott's in the inventory, so every variable here starts with `k8s_` (see [Role Conventions](#role-conventions)).

## Documentation

- Role docs: the `About.md` files in the roles. Start with `roles/base/k8s_access/About.md` (deploy model, what the
  cluster must provide, limits) and `roles/_helpers/k8s_namespaces/About.md` (what each app gets, host directories).
- The cluster side is documented in autobott: `../autobott/roles/k8s/k3s/About.md`, and the autobott docs
  (https://ansible-autobott.github.io/docs/, locally `../docs`).

## Development Setup

```bash
make prepare           # Create venv + install ansible and deps (requirements.txt)
source venv/bin/activate
```

## Common Commands

```bash
# Lint (strict) — CI (.github/workflows/lint.yml) runs `make lint` on every PR
make lint
make lint-fix          # review the diff: the fixer can reflow Jinja/long lines

# Run playbook against the real inventory (the one autobott runs with)
make run INV=../inventory/main.yaml HOST=myhost TAG=role_k8s_samplecontent
make run-verbose INV=../inventory/main.yaml TAG=role_k8s_samplecontent
make run-local         # INV/HOST/TAG from run-local.env (EXTRA_ARGS="--check --diff" for a dry run)

# Vagrant testing: autobott's k3s VM (needs the autobott repo at ../autobott, or AUTOBOTT=<path>)
make vagrant-up                                  # start the VM ('make vagrant-up' in autobott)
make vagrant-provision                           # install k3s on it ('make vagrant-run' in autobott)
make vagrant-run TAG=role_k8s_samplecontent      # deploy this repo's roles (here only the front page)
make vagrant-run EXTRA_ARGS="--check --diff"     # dry run, with the diff of every changed resource
make vagrant-destroy                             # delete the k3s VM only

# Secrets (in the shared inventory)
make edit-secrets INV=../inventory/main.yaml HOST=myhost
make view-secrets INV=../inventory/main.yaml HOST=myhost

# Release (clean git, on main branch)
# First bump autobott_k8s_version in roles/base/k8s_access/defaults/main.yaml, then tag.
# Pushing the tag triggers .github/workflows/release.yml, which publishes the
# GitHub release (with auto-generated notes).
make tag version=v0.2.0
```

## Before Opening a PR

Review whether the change should ship as a release. If it should, bump `autobott_k8s_version` in
`roles/base/k8s_access/defaults/main.yaml` **before** opening the PR, so the version bump is part of the reviewed diff. Tagging
later (`make tag`) triggers `.github/workflows/release.yml`, so the version file must already reflect the intended
release by the time the PR is merged.

## Architecture

### Playbook Structure

`autobott-k8s.yaml` has one play on `all`, `become: true`, without facts (a host with no role enabled is never
contacted; `base/k8s_access` gathers the few it needs):
1. **`base/k8s_access`** — how the roles reach the cluster's API: the settings and the two logins every role reads,
   checks the access the host provides, creates the `autobott` account (`run_role_k8s`, off by default: set it on
   every host autobott-k8s deploys to). The roles in `_helpers/` are not in the play, the roles import them:
   `_helpers/k8s_namespaces` (every app role), `_helpers/k8s_webhooks` (cert-manager, db-operator) and
   `_helpers/k8s_sso_guard` (the apps whose login is Authelia's)
2. **core** — cluster-wide software that other roles build on, in this order: `core/certmanager` (cert-manager),
   `core/db_operator` (db-operator, whose webhook gets its certificate from cert-manager), `core/postgres` (the shared
   PostgreSQL: the CloudNativePG operator and one cluster, and its entry in db-operator), before the apps that keep
   their data in it
3. **web base** — `web-base/authelia`: the cluster's single sign-on (only Authelia: its Deployment, Service and
   NetworkPolicy), before the apps that sit behind it
4. **app roles** — each deploys one app into its own namespace (`webservices/`, `servarr/`, `media/`), without an
   Ingress
5. **`web-base/vhosts`** — last: one list in the inventory (`k8s_vhosts.entries`) becomes every Ingress of the apps
   and Authelia's forwardAuth Middleware. An entry whose app is off is skipped

### Deploy model

Ansible connects over SSH like autobott and talks to the API from the host (it is not reachable from outside):
- **root** (admin kubeconfig, `k8s_admin_access`) only bootstraps. `roles/_helpers/k8s_namespaces`:
  - creates the app's namespace;
  - binds the `autobott` account (`autobott-system/autobott`) to it;
  - turns the app's host directories into local PersistentVolumes reserved for it;
  - mints a 1h token, kept in memory.
- **the app role** then applies its manifests as the unprivileged `kubeans` user with that token
  (`k8s_deploy_access`). An app that keeps its data in the shared PostgreSQL declares its database in them (a
  db-operator `Database` object): root makes no login for it.
- **`web-base/vhosts`** does both for the Ingresses. Root checks everything first, deletes the Ingresses that no entry
  renders any more and applies the Middleware (the account can't create Traefik Middlewares). Then the Ingresses are
  applied as `kubeans` with a token of the `autobott` account, which is admin in every app namespace and refused
  everywhere else. Its manifests set `metadata.namespace` themselves, unlike the app roles': one task applies Ingresses
  of many namespaces.

One exception: the `autobott` account never works in the shared PostgreSQL's namespace (admin there could read every
app's data), so `core/postgres` applies everything as root (`k8s_namespaces_deployer: false`).

autobott's k3s role provides `kubeans`, the CA copy and the packages. `base/k8s_access` checks them and creates the
`autobott` account. `_helpers/k8s_namespaces` only takes over namespaces that autobott-k8s created. See the About.md of
both.

### Role Organization

```
roles/
  base/          # k8s_access: how every other role reaches the cluster's API (settings, the two logins, the
                 # autobott account); first in the play
  _helpers/      # roles that are only imported, never in the play: k8s_namespaces (by every app role: its
                 # namespace, the account's token, its host directories), k8s_webhooks (by cert-manager and
                 # db-operator), k8s_sso_guard (by the apps whose login is Authelia's: deletes the Ingresses that
                 # reach them without it); found by bare name, ansible.cfg puts roles/_helpers on the role path
  core/          # cluster-wide software: certmanager (cert-manager), db_operator (db-operator: makes the apps'
                 # databases and logins), postgres (the shared PostgreSQL: the CloudNativePG operator and one cluster
                 # for every app)
  web-base/      # what the web apps build on, as in autobott: authelia (single sign-on: only Authelia), vhosts (the
                 # addresses: every Ingress and Authelia's forwardAuth Middleware, from one list in the inventory;
                 # last in the play)
  webservices/   # samplecontent (the cluster's front page, with links to the apps; the template for new app
                 # roles),
                 # zitadel (identity provider with its own login, OIDC and SAML for other apps)
  servarr/       # the apps that find and download media: servarr (*arrs), transmission
  media/         # the libraries people browse: jellyfin, kavita, stash, xbvr, romm
```

### Role Conventions

Every app and core role follows this layout (`base/k8s_access` has `run_role_k8s` and the tag `role_k8s`; the
`_helpers/` roles are only imported and have no switch of their own):
```
roles/<category>/<role-name>/
  defaults/main.yaml   # All variables; always includes run_role_k8s_<name>: false
  tasks/main.yaml      # All tasks wrapped in block: with when: run_role_k8s_<name> guard
  templates/           # Kubernetes manifests, one file per kind (deployment.yaml.j2, ...), and the files they embed
  About.md             # Architecture decisions (if needed)
```

Some roles include an `About.md` file with detailed architecture decisions and technical context. Always check for
this file when working on a role.

Key rules:
- **Every variable starts with `k8s_`**: autobott's roles read `run_role_<name>` / `<name>` from the same
  `host_vars`, so an unprefixed `run_role_homepage` here would also switch on autobott's bare-OS homepage
- **Role boundaries** (checked by `make lint`, `scripts/role_boundaries.py`): a role reads only the names it defines
  itself (defaults, facts, registered results, task vars), the cluster settings and logins of `base/k8s_access`
  (`k8s_config`, `k8s_admin_access`, `k8s_deploy_access`, ...) and what the `_helpers/` roles it imports define. Never
  another role's settings, and never autobott's (`k3s.*`, `linux_basic.*`, `run_role_k3s`): a value both need goes in
  the cluster settings (`k8s.*`) and the inventory sets it. The one exception, listed in the script with its reason:
  `webservices/samplecontent` reads the vhosts settings for its list of apps
- Every app role has `run_role_k8s_<name>: false` in defaults (opt-in per host)
- Tasks always use `block:` with `tags: [role_k8s_<name>]` and `when: run_role_k8s_<name> | bool`
- Use fully-qualified module names (`ansible.builtin.*`, `kubernetes.core.*`)
- Variables follow `k8s_<rolename>_<setting>`; the user dict `k8s_<rolename>` is merged into
  `k8s_<rolename>_defaults` with `combine(recursive=true)` into `k8s_<rolename>_config`
- Sensitive defaults (passwords, keys) use empty string `""` — must be overridden in the inventory secrets
- Each app gets its own namespace through `roles/_helpers/k8s_namespaces` (Pod Security `restricted` when the app
  allows it, `baseline` otherwise) and has a `state: present|absent` setting
- **One template per resource kind**, named after the kind: `configmap.yaml.j2`, `deployment.yaml.j2`,
  `service.yaml.j2`, `ingress.yaml.j2`, and the usual short name for long kinds (`netpol.yaml.j2`, `pvc.yaml.j2`).
  Never mix kinds in one file; several resources of one kind go in its file as `---` documents. The deploy task
  lists the files in apply order (`k8s_<rolename>_manifests`): a ConfigMap, Secret or PVC before the workload that
  uses it
- Manifests: no `namespace:` (the task sets it; `web-base/vhosts` is the exception); ClusterIP Services; a
  NetworkPolicy that only lets the ingress controller in; non-root pods with a read-only root filesystem and no
  ServiceAccount token
- **An app role has no Ingress**, no host setting for routing and no reference to Authelia's Middleware. Its address
  is an entry in `k8s_vhosts.entries` in the inventory (`roles/web-base/vhosts/About.md`): `name`, `namespace`,
  `hosts`, and `paths`, `authelia`, `https_only` where needed. No entry, no address. The host setting an app keeps only
  because it needs it in its own config (Zitadel's `host`, Authelia's `authelia_url`) is written again in the entry:
  nothing checks that they agree. The cluster domain `k8s.domain` is only the default of those (see "Domain" in
  `roles/base/k8s_access/About.md`)
- An app whose login is the cluster's Authelia labels its Service `autobott-k8s/sso: required`: the *arrs always,
  transmission and xbvr with `sso: true` (their own login goes off), and stash with `sso: true` (it has no login
  until one is set in its own UI, which then stays). `web-base/vhosts` refuses an entry that routes to such a Service
  without `authelia: true`: it deletes the entry's Ingresses, then fails. The app applies its NetworkPolicy before
  its workload and, before the workload, imports `_helpers/k8s_sso_guard`, which deletes the Ingresses of its
  namespace that reach it without the Middleware; vhosts creates them again, behind Authelia, at the end of the play
  (see "Single sign-on" in `roles/base/k8s_access/About.md`)
- Host directories (app data, media): pass them to `_helpers/k8s_namespaces` as `k8s_namespaces_volumes`, which turns
  each into a local PersistentVolume reserved for one claim of the app's namespace, and mount that claim
  (`volumeName: <namespace>-<claim>`). Never `hostPath`. See "Host directories: local PersistentVolumes" in
  `roles/_helpers/k8s_namespaces/About.md`
- An app that keeps its data in PostgreSQL uses the shared one, never a server of its own: it applies a `Database`
  object (`database.yaml.j2`, `instance` from its `database.instance` setting, `deletionProtected: true`) after its
  NetworkPolicy and before its workload, first checking that db-operator's type is there, then waiting until it is
  ready (the waits are in a `block` with a `rescue` that says what to look at), labels its pods
  `autobott-k8s/postgres-client: "true"`, and reads `POSTGRES_HOST`, `POSTGRES_PORT`, `POSTGRES_DB`, `POSTGRES_USER`
  and `POSTGRES_PASSWORD` from the Secret db-operator writes, asking for TLS (`sslmode=require`; the server does not
  enforce it for now). The app must support the shared server's PostgreSQL major version. See `roles/webservices/zitadel`
  and "Shared PostgreSQL" in `roles/base/k8s_access/About.md`
- Apply manifests as the deploy user, one resource per loop item, with server-side apply
  (field manager `autobott-k8s`) — copy the deploy block of `roles/webservices/samplecontent`
- Never spell out the API login. Take it from `base/k8s_access` as `module_defaults`: `group/kubernetes.core.k8s:
  "{{ k8s_deploy_access }}"` in the deploy block, `"{{ k8s_admin_access }}"` for root's work
- Change nothing on the host: what it needs belongs in autobott. The one exception is the app data folders that
  `_helpers/k8s_namespaces` creates from `k8s_namespaces_volumes`. Work that runs locally, such as generating a key, runs on
  the machine that runs Ansible (`delegate_to: localhost`, `become: false`)

### Inventory Structure

Same inventory as autobott: per-host config in `inventory/host_vars/<hostname>/`, e.g. this repo's settings in
`host_vars/<hostname>/k8s.yaml` next to autobott's files; secrets in the SOPS-encrypted `secrets.sops.yaml`,
decrypted at runtime by the `community.sops` vars plugin with the age key at `<inventory-dir>/sops_key`.

This repo's `inventory/` is not a full inventory: it is an overlay for autobott's vagrant VMs
(`inventory/vagrant.yaml` + `host_vars/`). `make vagrant-run` stacks it on autobott's sample inventory and the
inventory vagrant generates.

## Adding a New Role

1. Copy `roles/webservices/samplecontent` to `roles/<category>/<rolename>/`, without its service list (`show_services`,
   `https_port` and the task that lists the apps) and without its Ingress (there is none: see step 7)
2. In defaults: `run_role_k8s_<rolename>: false`, `k8s_<rolename>: {}` and `k8s_<rolename>_defaults` (with
   `state` and `namespace`)
3. In tasks: keep the shape — merge the config, import `_helpers/k8s_namespaces`, then the deploy block as the deploy
   user; tag `role_k8s_<rolename>`
4. Write the manifests in `templates/`, one file per resource kind (`deployment.yaml.j2`, `netpol.yaml.j2`, ...),
   and list them in apply order in `k8s_<rolename>_manifests` of the deploy task
5. If the app keeps its data in PostgreSQL, copy the `Database` object (`templates/database.yaml.j2`), the
   `database.instance` setting, the check that db-operator's type exists and the two waits with their `rescue` (the object
   ready, its Secret there) from `roles/webservices/zitadel`
6. Add the role to `autobott-k8s.yaml`
7. Give it an address: a `k8s_vhosts.entries` entry in the inventory (`name`, `namespace`, `hosts`, and `authelia: true`
   if the app has no login of its own, with the label `autobott-k8s/sso: required` on its Service). The front page
   lists the entry by itself (`link: false` keeps it off); there is nothing to add to samplecontent
8. Enable it, and add its entry, in `inventory/host_vars/ansible-autobott2-linux-debian-13-k3s/k8s.yaml` and test:
   `make vagrant-run TAG=role_k8s_<rolename>,role_k8s_vhosts,role_k8s_samplecontent`
9. Lint: `make lint`

## Key Files

| File | Purpose |
|------|---------|
| `autobott-k8s.yaml` | Main playbook — add new roles here |
| `roles/base/k8s_access/defaults/main.yaml` | Cluster settings and the logins (`k8s_admin_access`, `k8s_deploy_access`); contains `autobott_k8s_version` — bump before release |
| `roles/_helpers/k8s_namespaces/tasks/main.yaml` | Imported by app roles: namespace, the `autobott` account's access and token |
| `roles/web-base/vhosts` | Every Ingress and Authelia's Middleware, from `k8s_vhosts.entries`; its About.md has the entry fields and the checks |
| `roles/_helpers/k8s_namespaces/tasks/volumes.yaml` | Imported by its `tasks/main.yaml`: host directories as local PVs reserved for the app's claims |
| `roles/_helpers/k8s_webhooks/tasks/main.yaml` | Imported by `core/certmanager` and `core/db_operator`: spells out the default scope of the rules of webhook registrations before they are applied |
| `roles/_helpers/k8s_sso_guard/tasks/main.yaml` | Imported by servarr, and transmission, stash and xbvr with `sso: true`: deletes the Ingresses of the app's namespace that reach it without Authelia's Middleware, before its login goes off |
| `roles/core/postgres/files/` | CloudNativePG's release manifest, as published; excluded from lint (`roles/.ansible-lint`) |
| `roles/core/certmanager/files/` | cert-manager's release manifest, as published; excluded from lint (`roles/.ansible-lint`) |
| `roles/core/db_operator/files/` | The files db-operator's release generates (resource types, webhook registrations, operator rights), as published; excluded from lint (`roles/.ansible-lint`) |
| `roles/webservices/samplecontent` | The cluster's front page with links to the apps — the template for new app roles |
| `scripts/role_boundaries.py` | Run by `make lint`: fails when a role reads another role's or autobott's settings; its allowed exceptions are listed in it |
| `Makefile` | All commands — read before running anything |
| `inventory/vagrant.yaml` | Overlay on autobott's vagrant inventory |
| `CLAUDE.md` | Symlink to `AGENTS.md` — Claude Code reads the same guide |
