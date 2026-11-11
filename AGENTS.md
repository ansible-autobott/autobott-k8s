# AutoBott K8s — Agent Guide

Ansible playbooks that deploy self-hosted apps to Kubernetes, on the hosts and with the inventory of AutoBott.

## Project Overview

- **autobott** (sibling repo, `../autobott`) manages the Debian hosts: base system, security, bare-OS services,
  and the single-node k3s cluster (`roles/k8s/k3s`), with the host side of deploying to it.
- **autobott-k8s** (this repo) deploys apps onto that cluster. Every role generates Kubernetes manifests (Jinja
  templates) and applies them through the cluster API. It only talks to the API. The cluster must already be there,
  and what deploying needs on the host comes from autobott's k3s role: the admin kubeconfig, the deploy user
  `kubeans`, a copy of the cluster's CA and two packages. In the cluster, it adds its `autobott` account
  (`roles/k8s`). The cluster-wide software it adds is cert-manager and db-operator (`roles/core/`), which
  makes the apps' databases, and the CloudNativePG operator, behind the shared PostgreSQL (`db-base/postgres`).
- **Same inventory as autobott:** same hosts, `host_vars`, sops secrets and key. This repo's settings live next to
  autobott's in the inventory, so every variable here starts with `k8s_` (see [Role Conventions](#role-conventions)).

## Documentation

- Role docs: the `About.md` files in the roles. Start with `roles/k8s/About.md` (deploy model, what the cluster must
  provide, limits).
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
make run INV=../inventory/main.yaml HOST=myhost TAG=k8s_index
make run-verbose INV=../inventory/main.yaml TAG=k8s_index
make run-local         # INV/HOST/TAG from run-local.env (EXTRA_ARGS="--check --diff" for a dry run)

# Vagrant testing: autobott's k3s VM (needs the autobott repo at ../autobott, or AUTOBOTT=<path>)
make vagrant-up                                  # start the VM ('make vagrant-up' in autobott)
make vagrant-provision                           # install k3s on it ('make vagrant-run' in autobott)
make vagrant-run TAG=k8s_index                   # deploy this repo's roles
make vagrant-run EXTRA_ARGS="--check --diff"     # dry run, with the diff of every changed resource
make vagrant-destroy                             # delete the k3s VM only

# Secrets (in the shared inventory)
make edit-secrets INV=../inventory/main.yaml HOST=myhost
make view-secrets INV=../inventory/main.yaml HOST=myhost

# Release (clean git, on main branch)
# First bump autobott_k8s_version in roles/k8s/defaults/main.yaml, then tag.
# Pushing the tag triggers .github/workflows/release.yml, which publishes the
# GitHub release (with auto-generated notes).
make tag version=v0.2.0
```

## Before Opening a PR

Review whether the change should ship as a release. If it should, bump `autobott_k8s_version` in
`roles/k8s/defaults/main.yaml` **before** opening the PR, so the version bump is part of the reviewed diff. Tagging
later (`make tag`) triggers `.github/workflows/release.yml`, so the version file must already reflect the intended
release by the time the PR is merged.

## Architecture

### Playbook Structure

`autobott-k8s.yaml` has one play on `all`, `become: true`, without facts (a host with no role enabled is never
contacted; the `k8s` role gathers the few it needs):
1. **`k8s`** — how the roles reach the cluster's API: checks the access the host provides, creates the `autobott`
   account (`run_role_k8s`, defaults to autobott's `run_role_k3s`)
2. **core** — `core/certmanager` (cert-manager) and `core/db_operator` (db-operator, whose webhook gets its
   certificate from cert-manager, so it comes second): cluster-wide software that other roles build on
3. **database base** — `db-base/postgres`: the shared PostgreSQL (the CloudNativePG operator and one cluster, and its
   entry in db-operator), before the apps that keep their data in it
4. **web base** — `web-base/authelia`: the cluster's single sign-on (Authelia and the forwardAuth Middleware that
   protected apps reference), before the apps that sit behind it
5. **app roles** — each deploys one app into its own namespace

### Deploy model

Ansible connects over SSH like autobott and talks to the API from the host (it is not reachable from outside):
- **root** (admin kubeconfig, `k8s_admin_access`) only bootstraps. `roles/k8s/tasks/namespace.yaml`:
  - creates the app's namespace;
  - binds the `autobott` account (`autobott-system/autobott`) to it;
  - mints a 1h token, kept in memory;
  - for an app behind single sign-on, first checks that the cluster's Authelia Middleware exists. The account can't
    create Traefik Middlewares, so root also applies that one (`web-base/authelia`).
- **the app role** then applies its manifests as the unprivileged `kubeans` user with that token
  (`k8s_deploy_access`). An app that keeps its data in the shared PostgreSQL declares its database in them (a
  db-operator `Database` object): root makes no login for it.

One exception: the `autobott` account never works in the shared PostgreSQL's namespace (admin there could read every
app's data), so `db-base/postgres` applies everything as root (`k8s_namespace_deployer: false`).

autobott's k3s role provides `kubeans`, the CA copy and the packages. The `k8s` role checks them and creates the
`autobott` account. `namespace.yaml` only takes over namespaces that autobott-k8s created. See `roles/k8s/About.md`.

### Role Organization

```
roles/
  k8s/           # access to the cluster's API (settings, the two logins, the autobott account);
                 # tasks/namespace.yaml is shared by all app roles
  core/          # certmanager (cert-manager), db_operator (db-operator: makes the apps' databases and logins)
  db-base/       # postgres (the shared PostgreSQL: the CloudNativePG operator and one cluster for every app)
  web-base/      # authelia (single sign-on, with the forwardAuth Middleware of the protected apps)
  webservices/   # index (the cluster's front page, with links to the apps; the template for new app roles),
                 # zitadel (identity provider with its own login, OIDC and SAML for other apps)
  servarr/       # servarr (*arrs), transmission, jellyfin, kavita, stash, xbvr, romm
```

### Role Conventions

Every role follows this layout:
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
- Every app role has `run_role_k8s_<name>: false` in defaults (opt-in per host)
- Tasks always use `block:` with `tags: [role_k8s_<name>]` (the index: `k8s_index`) and
  `when: run_role_k8s_<name> | bool`
- Use fully-qualified module names (`ansible.builtin.*`, `kubernetes.core.*`)
- Variables follow `k8s_<rolename>_<setting>`; the user dict `k8s_<rolename>` is merged into
  `k8s_<rolename>_defaults` with `combine(recursive=true)` into `k8s_<rolename>_config`
- Sensitive defaults (passwords, keys) use empty string `""` — must be overridden in the inventory secrets
- Each app gets its own namespace through `roles/k8s/tasks/namespace.yaml` (Pod Security `restricted` when the app
  allows it, `baseline` otherwise) and has a `state: present|absent` setting
- **One template per resource kind**, named after the kind: `configmap.yaml.j2`, `deployment.yaml.j2`,
  `service.yaml.j2`, `ingress.yaml.j2`, and the usual short name for long kinds (`netpol.yaml.j2`, `pvc.yaml.j2`).
  Never mix kinds in one file; several resources of one kind go in its file as `---` documents. The deploy task
  lists the files in apply order (`k8s_<rolename>_manifests`): a ConfigMap, Secret or PVC before the workload that
  uses it
- Manifests: no `namespace:` (the task sets it); ClusterIP Services behind an Ingress (class
  `k8s_config.ingress.class`); a NetworkPolicy that only lets the ingress controller in; non-root pods with a
  read-only root filesystem and no ServiceAccount token
- An app's default Ingress host is `<app>.{{ k8s_config.domain }}`, in the cluster domain `k8s.domain` (see "Domain"
  in `roles/k8s/About.md`); the app's own host setting overrides it. The index answers on the domain itself
- An app behind the cluster's Authelia turns its own login off, annotates its Ingress with
  `traefik.ingress.kubernetes.io/router.middlewares: {{ k8s_sso_middleware_ref }}`, passes `k8s_namespace_sso: true`
  in the `namespace.yaml` import, and applies its NetworkPolicy and Ingress before its workload (see "Single sign-on"
  in `roles/k8s/About.md`). An app with an `sso` switch (transmission, xbvr, stash) does this only while the switch is
  on; it applies its NetworkPolicy first either way, and orders Ingress and Deployment by the switch's current value:
  Ingress first with `sso: true`, Deployment first with `sso: false`
- Host directories (app data, media): pass them to `namespace.yaml` as `k8s_namespace_volumes`, which turns each into
  a local PersistentVolume reserved for one claim of the app's namespace, and mount that claim (`volumeName:
  <namespace>-<claim>`). Never `hostPath`. See "Host directories: local PersistentVolumes" in `roles/k8s/About.md`
- An app that keeps its data in PostgreSQL uses the shared one, never a server of its own: it applies a `Database`
  object (`database.yaml.j2`, `instance` from its `database.instance` setting, `deletionProtected: true`) after its
  NetworkPolicy and before its workload, first checking that db-operator's type is there, then waiting until it is
  ready (the waits are in a `block` with a `rescue` that says what to look at), labels its pods
  `autobott-k8s/postgres-client: "true"`, and reads `POSTGRES_HOST`, `POSTGRES_PORT`, `POSTGRES_DB`, `POSTGRES_USER`
  and `POSTGRES_PASSWORD` from the Secret db-operator writes, asking for TLS (`sslmode=require`; the server does not
  enforce it for now). The app must support the shared server's PostgreSQL major version. See `roles/webservices/zitadel`
  and "Shared PostgreSQL" in `roles/k8s/About.md`
- Apply manifests as the deploy user, one resource per loop item, with server-side apply
  (field manager `autobott-k8s`) — copy the deploy block of `roles/webservices/index`
- Never spell out the API login. Take it from the `k8s` role as `module_defaults`: `group/kubernetes.core.k8s:
  "{{ k8s_deploy_access }}"` in the deploy block, `"{{ k8s_admin_access }}"` for root's work
- Change nothing on the host: what it needs belongs in autobott. The one exception is the app data folders that
  `namespace.yaml` creates from `k8s_namespace_volumes`. Work that runs locally, such as generating a key, runs on
  the machine that runs Ansible (`delegate_to: localhost`, `become: false`)

### Inventory Structure

Same inventory as autobott: per-host config in `inventory/host_vars/<hostname>/`, e.g. this repo's settings in
`host_vars/<hostname>/k8s.yaml` next to autobott's files; secrets in the SOPS-encrypted `secrets.sops.yaml`,
decrypted at runtime by the `community.sops` vars plugin with the age key at `<inventory-dir>/sops_key`.

This repo's `inventory/` is not a full inventory: it is an overlay for autobott's vagrant VMs
(`inventory/vagrant.yaml` + `host_vars/`). `make vagrant-run` stacks it on autobott's sample inventory and the
inventory vagrant generates.

## Adding a New Role

1. Copy `roles/webservices/index` to `roles/<category>/<rolename>/`, without its service list (`show_services`,
   `https_port` and the task that lists the apps)
2. In defaults: `run_role_k8s_<rolename>: false`, `k8s_<rolename>: {}` and `k8s_<rolename>_defaults` (with
   `state` and `namespace`)
3. In tasks: keep the shape — merge the config, import `k8s` with `tasks_from: namespace.yaml`, then the deploy
   block as the deploy user; tag `role_k8s_<rolename>`
4. Write the manifests in `templates/`, one file per resource kind (`deployment.yaml.j2`, `netpol.yaml.j2`, ...),
   and list them in apply order in `k8s_<rolename>_manifests` of the deploy task
5. If the app keeps its data in PostgreSQL, copy the `Database` object (`templates/database.yaml.j2`), the
   `database.instance` setting, the check that db-operator's type exists and the two waits with their `rescue` (the object
   ready, its Secret there) from `roles/webservices/zitadel`
6. Add the role to `autobott-k8s.yaml`
7. List its app on the index: add it to the task "List the apps of the other roles that are on" in
   `roles/webservices/index/tasks/main.yaml` (the index reads the roles' settings, see its About.md)
8. Enable it in `inventory/host_vars/ansible-autobott2-linux-debian-13-k3s/k8s.yaml` and test:
   `make vagrant-run TAG=role_k8s_<rolename>,k8s_index`
9. Lint: `make lint`

## Key Files

| File | Purpose |
|------|---------|
| `autobott-k8s.yaml` | Main playbook — add new roles here |
| `roles/k8s/defaults/main.yaml` | Cluster settings and the logins (`k8s_admin_access`, `k8s_deploy_access`); contains `autobott_k8s_version` — bump before release |
| `roles/k8s/tasks/namespace.yaml` | Shared by app roles: namespace, the `autobott` account's access and token, Middleware check |
| `roles/k8s/tasks/volumes.yaml` | Imported by `namespace.yaml`: host directories as local PVs reserved for the app's claims |
| `roles/k8s/tasks/webhook_scope.yaml` | Shared by `core/certmanager` and `core/db_operator`: spells out the default scope of the rules of webhook registrations before they are applied |
| `roles/db-base/postgres/files/` | CloudNativePG's release manifest, as published; excluded from lint (`roles/.ansible-lint`) |
| `roles/core/certmanager/files/` | cert-manager's release manifest, as published; excluded from lint (`roles/.ansible-lint`) |
| `roles/core/db_operator/files/` | The files db-operator's release generates (resource types, webhook registrations, operator rights), as published; excluded from lint (`roles/.ansible-lint`) |
| `roles/webservices/index` | The cluster's front page with links to the apps — the template for new app roles |
| `Makefile` | All commands — read before running anything |
| `inventory/vagrant.yaml` | Overlay on autobott's vagrant inventory |
| `CLAUDE.md` | Symlink to `AGENTS.md` — Claude Code reads the same guide |
