# AutoBott K8s — Agent Guide

Ansible playbooks that deploy self-hosted apps to Kubernetes, on the hosts and with the inventory of AutoBott.

## Project Overview

- **autobott** (sibling repo, `../autobott`) manages the Debian hosts: base system, security, bare-OS services,
  and the single-node k3s cluster (`roles/k8s/k3s`), with the host side of deploying to it.
- **autobott-k8s** (this repo) deploys apps onto that cluster. Every role generates Kubernetes manifests (Jinja
  templates) and applies them through the cluster API. It only talks to the API. The cluster must already be there,
  and what deploying needs on the host comes from autobott's k3s role: the admin kubeconfig, the deploy user
  `kubeans`, a copy of the cluster's CA and two packages. In the cluster, it adds its `autobott` account
  (`roles/base/enroll`). The cluster-wide software it adds is cert-manager (`roles/core/certmanager`) and the
  CloudNativePG operator, behind the shared PostgreSQL (`core/postgres`).
- **Same inventory as autobott:** same hosts, `host_vars`, sops secrets and key. This repo's settings live next to
  autobott's in the inventory, so every variable here starts with `k8s_` (see [Role Conventions](#role-conventions)).

## Documentation

- Role docs: the `About.md` files in the roles. Start with `roles/base/enroll/About.md` (deploy model, what the
  cluster must provide, limits). `base/k8s_provision` has no About.md: its service fields are documented in
  `defaults/main.yaml`. What an app role gets is in the headers of the helpers it imports
  (`roles/base/_helpers/*/tasks/main.yaml`: `k8s_deploy_ready`, `k8s_volumes`, `k8s_sso_guard`).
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
# First bump autobott_k8s_version in roles/base/enroll/defaults/main.yaml, then tag.
# Pushing the tag triggers .github/workflows/release.yml, which publishes the
# GitHub release (with auto-generated notes).
make tag version=v0.2.0
```

## Before Opening a PR

Review whether the change should ship as a release. If it should, bump `autobott_k8s_version` in
`roles/base/enroll/defaults/main.yaml` **before** opening the PR, so the version bump is part of the reviewed diff. Tagging
later (`make tag`) triggers `.github/workflows/release.yml`, so the version file must already reflect the intended
release by the time the PR is merged.

## Architecture

### Playbook Structure

`autobott-k8s.yaml` has one play on `all`, `become: true`, without facts (a host with no role enabled is never
contacted; `base/enroll` gathers the few it needs):
1. **`base/enroll`** — enrolls the cluster that already runs on the host, so the other roles can deploy to it: the
   settings and the two logins every role reads, checks the access the host provides, creates the `autobott` account
   (`run_role_k8s_enroll`, off by default: set it on every host autobott-k8s deploys to; the app roles refuse a host
   without it). The other roles then work through the helpers of `roles/base/_helpers`, imported by their bare
   names: `k8s_deploy_ready` (a role's namespace checked and claimed, and the deploy token), `k8s_volumes` (its host
   directories), `k8s_sso_guard` (the apps whose login is Authelia's), `k8s_namespace` (provision's namespaces). No
   role imports `base/k8s_provision`: it appears only as its three entries in the play
2. **`base/k8s_provision`, phase `namespaces`** — every namespace the play deploys into, before any role deploys: those
   of the services (`k8s_provision.services`: per service its namespace, addresses, Authelia, database), with the
   `autobott` account bound to them, and those only root deploys into (`k8s_provision.root_namespaces`: the shared
   PostgreSQL's), marked as refused to the account. Namespaces with `state: absent` are deleted
3. **core** — cluster-wide software that other roles build on, in this order: `core/certmanager` (cert-manager),
   `core/postgres` (the shared PostgreSQL: the CloudNativePG operator and one cluster, in the namespace of step 2),
   before the apps that keep their data in it
4. **`base/k8s_provision`, phase `databases`** — the apps' logins, databases and `<name>-database` Secrets on the
   shared PostgreSQL (`database: true`), before the apps that read them
5. **web base** — `web-base/authelia`: the cluster's single sign-on (only Authelia: its Deployment, Service and
   NetworkPolicy), before the apps that sit behind it
6. **app roles** — each deploys one app into its own namespace (`k8s_<app>.namespace`; `webservices/`, `servarr/`,
   `media/`), without an Ingress. The front page (`webservices/samplecontent`) gets its links from the playbook:
   `k8s_samplecontent_links: "{{ k8s_provision_links }}"` on its entry
7. **`base/k8s_provision`, phase `routes`** — last: Authelia's forwardAuth Middleware and every Ingress of the
   services. The playbook lists the role three times and sets `k8s_provision_phase` on each

The playbook is the one place that wires roles together: a role that needs another role's data declares an input in
its defaults, and its entry in the playbook passes it (`scripts/role_boundaries.py` checks the roles, not the
playbook).

### Deploy model

Ansible connects over SSH like autobott and talks to the API from the host (it is not reachable from outside):
- **root** (admin kubeconfig, `k8s_admin_access`) only bootstraps:
  - `base/k8s_provision` (phase namespaces) creates the namespace of every service and binds the `autobott` account
    (`autobott-system/autobott`) to it (the namespace helper, `roles/base/_helpers/k8s_namespace`), and creates the
    root namespaces without it;
  - each app role checks its own namespace (`k8s_<app>.namespace`) with the deploy-ready helper
    (`roles/base/_helpers/k8s_deploy_ready`): it exists, autobott-k8s made it, the account works in it, and no other
    app role owns it (label `autobott-k8s/owner`, which the helper sets on the first run). The helper then mints a
    1h token, kept in memory, and the volumes helper (`k8s_volumes`) turns the role's host directories into local
    PersistentVolumes reserved for it. A namespace made by hand with the same labels and RoleBinding works the same.
- **the app role** then applies its manifests as the unprivileged `kubeans` user with that token
  (`k8s_deploy_access`). An app that keeps its data in the shared PostgreSQL declares nothing for it: its service
  asks for the database.
- **`base/k8s_provision`** does both. Root checks everything first, deletes what no service renders any more, and applies
  the namespaces, the Middleware (the account can't create Traefik Middlewares) and the apps' logins and databases
  (CloudNativePG objects in the shared PostgreSQL's namespace, where the account never works). The apps' database
  Secrets (phase databases) and the Ingresses (phase routes) are applied as `kubeans` with a token of the `autobott`
  account, which is admin in every service's namespace and refused everywhere else. Its manifests set
  `metadata.namespace` themselves, unlike the app roles': one task applies resources of many namespaces.

One exception: the `autobott` account never works in the shared PostgreSQL's namespace (admin there could read every
app's data). That namespace is a root namespace (`k8s_provision.root_namespaces`): phase namespaces makes it marked as
refused to the account (label `autobott-k8s/deployer=refused`) and without its binding, and `core/postgres` checks the
mark (the `k8s_deploy_ready` helper, `k8s_deploy_ready_refused: true`), mints no token and applies everything as root.
A namespace made by hand with the same labels works too.

autobott's k3s role provides `kubeans`, the CA copy and the packages. `base/enroll` checks them and creates the
`autobott` account. `base/k8s_provision` only takes over namespaces that autobott-k8s created. See
`roles/base/enroll/About.md` and the header of `roles/base/_helpers/k8s_namespace/tasks/main.yaml`.

### Role Organization

```
roles/
  base/          # enroll: enrolls the cluster so every other role can deploy to it (settings, the two logins,
                 # the autobott account); first in the play. k8s_provision: the services list (namespaces,
                 # addresses, Authelia, databases) and the root namespaces, three times in the play (phase
                 # namespaces after enroll, phase databases after core, phase routes last). enroll's defaults
                 # are shared: every role may read them; no role reads provision's (the playbook passes its
                 # front-page links to samplecontent).
                 # _helpers/: small roles imported by bare name (ansible.cfg puts roles/base/_helpers on the role
                 # path), their inputs in the vars of the import: k8s_deploy_ready (checks a role's namespace,
                 # claims it for the role and mints the deploy token; every app role and core/postgres),
                 # k8s_volumes (host directories as local PVs reserved for one namespace), k8s_sso_guard (deletes
                 # the Ingresses that reach an app without Authelia, before its own login goes off),
                 # k8s_namespace (creates or deletes one namespace, with or without the autobott account;
                 # provision), k8s_deploy_token (the one token minter; k8s_deploy_ready and provision)
  core/          # cluster-wide software: certmanager (cert-manager), postgres (the shared PostgreSQL: the
                 # CloudNativePG operator and one cluster for every app)
  web-base/      # what the web apps build on, as in autobott: authelia (single sign-on: only Authelia)
  webservices/   # samplecontent (the cluster's front page, with links to the apps; the template for new app
                 # roles),
                 # zitadel (identity provider with its own login, OIDC and SAML for other apps)
  servarr/       # the apps that find and download media: servarr (*arrs), transmission
  media/         # the libraries people browse: jellyfin, kavita, stash, xbvr, romm
```

### Role Conventions

Every app and core role follows this layout (`base/enroll` too, with `run_role_k8s_enroll` and the tag
`role_k8s_enroll`, but no `k8s_enroll` dict: its settings are the cluster settings `k8s`; the helpers of
`base/_helpers` have no switch and no tag: they run as part of the role that imports them):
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
  itself (defaults, facts, registered results, task vars), the shared defaults of `base/enroll` (`k8s_config`,
  `k8s_admin_access`, `k8s_deploy_access`, ...), and what the helpers of `base/_helpers` it imports define (the
  helpers are checked too). Never another role's settings, `base/k8s_provision`'s included, and never autobott's
  (`k3s.*`, `linux_basic.*`, `run_role_k3s`): a value both need goes in the cluster settings (`k8s.*`) and the
  inventory sets it. Exceptions are listed in the script with their reason (none today)
- **A role that needs another role's data declares an input; the playbook passes it.** The input is a top-level
  default of the role (`k8s_<rolename>_<input>`, not in the `k8s_<rolename>` dict, documented as an input), and the
  role's entry in `autobott-k8s.yaml` sets it from the other role's variable, e.g. samplecontent's
  `k8s_samplecontent_links: "{{ k8s_provision_links }}"`. The playbook is the one place that wires roles together
- Every app role has `run_role_k8s_<name>: false` in defaults (opt-in per host)
- Tasks always use `block:` with `tags: [role_k8s_<name>]` and `when: run_role_k8s_<name> | bool`
- Use fully-qualified module names (`ansible.builtin.*`, `kubernetes.core.*`)
- Variables follow `k8s_<rolename>_<setting>`; the user dict `k8s_<rolename>` is merged into
  `k8s_<rolename>_defaults` with `combine(recursive=true)` into `k8s_<rolename>_config`
- Sensitive defaults (passwords, keys) use empty string `""` — must be overridden in the inventory secrets
- An app role has its own `namespace` setting (`k8s_<rolename>.namespace`, default the role's name; servarr: one for
  all its apps) and no `state`. The namespace must exist before the role runs: `base/k8s_provision` makes it from the
  app's service in `k8s_provision.services` (with its Pod Security level, `restricted` unless the app needs
  `baseline`), and the inventory writes the namespace again there (nothing checks that they agree), or an admin makes
  it by hand. To remove an app: turn its role off and set `state: absent` on its service (the namespace goes); a role
  left on fails on its missing namespace. The role imports `k8s_deploy_ready` (`k8s_deploy_ready_namespace`, and
  `k8s_deploy_ready_owner`: the role's name as a literal), which checks the namespace, claims it (label
  `autobott-k8s/owner`: one app role per namespace, a second one fails) and mints the deploy token; then, with host
  directories, `k8s_volumes`; then deploys into its namespace. It never reads `base/k8s_provision`
- **One template per resource kind**, named after the kind: `configmap.yaml.j2`, `deployment.yaml.j2`,
  `service.yaml.j2`, `ingress.yaml.j2`, and the usual short name for long kinds (`netpol.yaml.j2`, `pvc.yaml.j2`).
  Never mix kinds in one file; several resources of one kind go in its file as `---` documents. The deploy task
  lists the files in apply order (`k8s_<rolename>_manifests`): a ConfigMap, Secret or PVC before the workload that
  uses it
- Manifests: no `namespace:` (the task sets it; `base/k8s_provision` is the exception); ClusterIP Services; a
  NetworkPolicy that only lets the ingress controller in; non-root pods with a read-only root filesystem and no
  ServiceAccount token
- **An app role has no Ingress**, no host setting for routing and no reference to Authelia's Middleware. Its address
  is its service in `k8s_provision.services` in the inventory (`roles/base/k8s_provision/defaults/main.yaml`): `name`,
  `namespace`,
  `hosts`, and `paths`, `authelia`, `https_only` where needed. No service, no namespace and no address. The host
  setting an app keeps only because it needs it in its own config (Zitadel's `host`, Authelia's `authelia_url`) is
  written again in the service:
  nothing checks that they agree. There is no cluster domain setting (see "Addresses" in
  `roles/base/enroll/About.md`)
- An app whose login is the cluster's Authelia labels its Service `autobott-k8s/sso: required`: the *arrs always,
  transmission and xbvr with `sso: true` (their own login goes off), and stash with `sso: true` (it has no login
  until one is set in its own UI, which then stays). `base/k8s_provision` (phase routes) refuses a service that routes
  to such a Service without `authelia: true`: it deletes the service's Ingresses, then fails. The app applies its
  NetworkPolicy before its workload and, before the workload, imports the helper `k8s_sso_guard`
  (`k8s_sso_guard_namespace`, `k8s_sso_guard_services`), which deletes the Ingresses of its namespace that reach it
  without the Middleware; phase routes creates them again, behind Authelia, at the end of the play
  (see "Single sign-on" in `roles/base/enroll/About.md`)
- Host directories (app data, media): pass them to the volumes helper (`k8s_volumes`, after `k8s_deploy_ready`) as
  `k8s_volumes_list`, with `k8s_volumes_namespace` the role's namespace. It turns each into a local
  PersistentVolume reserved for one claim of that namespace; the role mounts that claim (`volumeName:
  <namespace>-<claim>`). Never `hostPath`. See the header of `roles/base/_helpers/k8s_volumes/tasks/main.yaml` and
  `roles/media/kavita`
- An app that keeps its data in PostgreSQL uses the shared one, never a server of its own, and declares nothing for
  it: its service has `database: true`, and `base/k8s_provision` (phase databases, before the apps) makes the login and
  the database `<namespace>-<name>` and the Secret `<name>-database` in the app's namespace. The app labels its pods
  `autobott-k8s/postgres-client: "true"`, reads `POSTGRES_HOST`, `POSTGRES_PORT`, `POSTGRES_DB`, `POSTGRES_USER` and
  `POSTGRES_PASSWORD` from that Secret, connects over TLS (`sslmode=require`: the server refuses it without), and
  fails before its workload when the Secret is missing. The app must support the shared server's
  PostgreSQL major version. See `roles/webservices/zitadel` and "Shared PostgreSQL" in
  `roles/base/enroll/About.md`
- Apply manifests as the deploy user, one resource per loop item, with server-side apply
  (field manager `autobott-k8s`) — copy the deploy block of `roles/webservices/samplecontent`
- Never spell out the API login. Take it from `base/enroll` as `module_defaults`: `group/kubernetes.core.k8s:
  "{{ k8s_deploy_access }}"` in the deploy block, `"{{ k8s_admin_access }}"` for root's work
- Change nothing on the host: what it needs belongs in autobott. The one exception is the app data folders that the
  volumes helper (`k8s_volumes`) creates: an app's (`k8s_volumes_list`), and the shared PostgreSQL's. Work
  that runs locally, such as generating a key, runs on the machine that runs Ansible (`delegate_to: localhost`, `become:
  false`)

### Inventory Structure

Same inventory as autobott: per-host config in `inventory/host_vars/<hostname>/`, e.g. this repo's settings in
`host_vars/<hostname>/k8s.yaml` next to autobott's files; secrets in the SOPS-encrypted `secrets.sops.yaml`,
decrypted at runtime by the `community.sops` vars plugin with the age key at `<inventory-dir>/sops_key`.

This repo's `inventory/` is not a full inventory: it is an overlay for autobott's vagrant VMs
(`inventory/vagrant.yaml` + `host_vars/`). `make vagrant-run` stacks it on autobott's sample inventory and the
inventory vagrant generates.

## Adding a New Role

1. Copy `roles/webservices/samplecontent` to `roles/<category>/<rolename>/`, without its service list (`show_services`,
   `https_port`, the input `k8s_samplecontent_links` and the task that lists the apps) and without its Ingress (there
   is none: see step 7)
2. In defaults: `run_role_k8s_<rolename>: false`, `k8s_<rolename>: {}` and `k8s_<rolename>_defaults`, with
   `namespace: <rolename>` (no `state`: removing the app is its service's `state: absent`, with the role off)
3. In tasks: keep the shape — merge the config, import `k8s_deploy_ready` (`k8s_deploy_ready_namespace:
   "{{ k8s_<rolename>_config.namespace }}"`, `k8s_deploy_ready_owner: <rolename>`), then, if it has host
   directories, `k8s_volumes` (see the comment in samplecontent's tasks, or `roles/media/kavita`), then the deploy
   block as the deploy user into `k8s_<rolename>_config.namespace`; tag `role_k8s_<rolename>`
4. Write the manifests in `templates/`, one file per resource kind (`deployment.yaml.j2`, `netpol.yaml.j2`, ...),
   and list them in apply order in `k8s_<rolename>_manifests` of the deploy task
5. If the app keeps its data in PostgreSQL, set `database: true` on its service (step 7), and copy from
   `roles/webservices/zitadel` the reading of the Secret `<service name>-database` (environment variables, the label
   `autobott-k8s/postgres-client`) and the check that fails while that Secret is missing
6. Add the role to `autobott-k8s.yaml`, between the `base/k8s_provision` entries of phases `databases` and `routes`
7. Give it a service in `k8s_provision.services` in the inventory, named after the role (`name`, `namespace` (the
   role's namespace setting again), `hosts`, and `authelia: true` if the app has no login of its own, with the label
   `autobott-k8s/sso: required` on its Service and the `k8s_sso_guard` import before its workload; `pod_security:
   baseline` only if the app can't run `restricted`). The front page lists the service by itself (`link: false`
   keeps it off); there is nothing to add to samplecontent
8. Enable it, and add its service, in `inventory/host_vars/ansible-autobott2-linux-debian-13-k3s/k8s.yaml` and test:
   `make vagrant-run TAG=role_k8s_provision,role_k8s_<rolename>,role_k8s_samplecontent`
9. Lint: `make lint`

## Key Files

| File | Purpose |
|------|---------|
| `autobott-k8s.yaml` | Main playbook — add new roles here; the one place that passes one role's data to another (samplecontent's links) |
| `roles/base/enroll/defaults/main.yaml` | Cluster settings and the logins (`k8s_admin_access`, `k8s_deploy_access`); contains `autobott_k8s_version` — bump before release |
| `roles/base/k8s_provision` | The services of the cluster, from `k8s_provision.services`: namespaces, Ingresses, Authelia's Middleware and the apps' logins and databases, and the namespaces only root deploys into (`k8s_provision.root_namespaces`), in three phases (`tasks/namespaces.yaml`, `tasks/databases.yaml`, `tasks/routes.yaml`); its `defaults/main.yaml` has the fields, `tasks/services.yaml` the checks, `vars/main.yaml` the front page's links (`k8s_provision_links`). No role reads or imports it |
| `roles/base/_helpers/k8s_namespace` | Namespace helper, included by phase namespaces once per namespace (with the `autobott` account for a service's, `k8s_namespace_deployer: true`; without it for a root namespace): creates or deletes one namespace |
| `roles/base/_helpers/k8s_deploy_ready` | Deploy-ready helper, imported by every app role (`k8s_deploy_ready_namespace`, `k8s_deploy_ready_owner`) and by `core/postgres` (`k8s_deploy_ready_refused: true`, no deploy account): checks that the role's namespace exists with its labels, claims it for the role (`autobott-k8s/owner`), and mints the deploy account's token when there is one |
| `roles/base/_helpers/k8s_volumes` | Volumes helper, imported after `k8s_deploy_ready` by the app roles with host directories and by `core/postgres`: host directories as local PVs reserved for the role's claims |
| `roles/base/_helpers/k8s_sso_guard` | SSO guard helper, imported by servarr, and by transmission, stash and xbvr with `sso: true`, before the workload: deletes the Ingresses of the app's namespace that reach it without Authelia's Middleware |
| `roles/base/_helpers/k8s_deploy_token` | The one token minter, imported by `k8s_deploy_ready` and by provision's phases databases and routes; base/enroll's `k8s_deploy_access` reads its result |
| `roles/core/certmanager/tasks/webhooks.yaml` | Imported by `core/certmanager`'s `tasks/main.yaml`: spells out the default scope of the rules of cert-manager's webhook registrations before they are applied |
| `roles/core/postgres/files/` | CloudNativePG's release manifest, as published; excluded from lint (`roles/.ansible-lint`) |
| `roles/core/certmanager/files/` | cert-manager's release manifest, as published; excluded from lint (`roles/.ansible-lint`) |
| `roles/webservices/samplecontent` | The cluster's front page with links to the apps — the template for new app roles |
| `scripts/role_boundaries.py` | Run by `make lint`: fails when a role reads another role's or autobott's settings; its allowed exceptions are listed in it |
| `Makefile` | All commands — read before running anything |
| `inventory/vagrant.yaml` | Overlay on autobott's vagrant inventory |
| `CLAUDE.md` | Symlink to `AGENTS.md` — Claude Code reads the same guide |
