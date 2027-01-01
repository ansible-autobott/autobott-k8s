# AutoBott K8s — Agent Guide

Ansible playbooks that deploy self-hosted apps to Kubernetes, on the hosts and with the inventory of AutoBott.

## Project Overview

- **autobott** (sibling repo, `../autobott`) manages the Debian hosts: base system, security, bare-OS services,
  and the single-node k3s cluster (`roles/k8s/k3s`), with the host side of deploying to it.
- **autobott-k8s** (this repo) deploys apps onto that cluster. Every role generates Kubernetes manifests (Jinja
  templates) and applies them through the cluster API. It only talks to the API. The cluster must already be there,
  and what deploying needs on the host comes from autobott's k3s role: the admin kubeconfig and the Kubernetes
  Python package. Every role deploys as root with that admin kubeconfig. The cluster-wide software it adds is
  cert-manager with the cluster's ClusterIssuer (`roles/core/certmanager`), the CloudNativePG operator
  (`roles/core/cnpg`), behind the shared PostgreSQL (`foundation/postgres`), and the mariadb-operator
  (`roles/core/mariadb_operator`), behind the shared MariaDB (`foundation/mariadb`).
- **Self-contained app roles:** like a Helm chart, each app role makes, from its own settings only, its namespace, its
  host directories, its login and database on the shared PostgreSQL or MariaDB, and its routes with their TLS
  certificates and single sign-on, through the helpers of `roles/foundation/_helpers`. The platform roles (core, foundation) provide
  the shared pieces and know nothing about the apps.
- **Same inventory as autobott:** same hosts, `host_vars`, sops secrets and key. This repo's settings live next to
  autobott's in the inventory, so every variable here starts with `k8s_` (see [Role Conventions](#role-conventions)).

## Documentation

- Role docs: the `About.md` files in the roles. Start with `docs/deploy-model.md` (deploy model, what the
  cluster must provide, single sign-on, HTTPS, shared PostgreSQL and MariaDB, limits). What an app role gets is in the
  headers of the helpers it imports (`roles/foundation/_helpers/*/tasks/main.yaml`: `k8s_namespace`, `k8s_volumes`,
  `k8s_postgres`, `k8s_mariadb`, `k8s_route`); the fields of a route are in the header of `k8s_route`.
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
# First bump autobott_k8s_version in group_vars/all/k8s.yaml, then tag.
# Pushing the tag triggers .github/workflows/release.yml, which publishes the
# GitHub release (with auto-generated notes).
make tag version=v0.2.0
```

## Before Opening a PR

Review whether the change should ship as a release. If it should, bump `autobott_k8s_version` in
`group_vars/all/k8s.yaml` **before** opening the PR, so the version bump is part of the reviewed diff. Tagging
later (`make tag`) triggers `.github/workflows/release.yml`, so the version file must already reflect the intended
release by the time the PR is merged.

## Architecture

### Playbook Structure

`autobott-k8s.yaml` has one play on `all`, `become: true`, without facts (a host with no role enabled is never
contacted). The settings every role reads (the cluster settings `k8s_config`, the admin login `k8s_admin_access`,
`autobott_k8s_version`) are in `group_vars/all/k8s.yaml` next to the playbook; the inventory overrides them (`k8s:`).
The roles work through the helpers of `roles/foundation/_helpers`, imported by their bare names: `k8s_namespace` (a
role's namespace, created and claimed), `k8s_volumes` (its host directories), `k8s_postgres` (its logins and databases
on the shared PostgreSQL), `k8s_mariadb` (the same on the shared MariaDB), `k8s_route` (its Ingresses, certificates and
single sign-on). The order:
1. **core** — `core/certmanager` (cert-manager, and the ClusterIssuer that signs the routes' certificates),
   `core/cnpg` (the CloudNativePG operator) and `core/mariadb_operator` (the mariadb-operator, after cert-manager,
   which signs its webhook's certificate)
2. **foundation** — `foundation/postgres` (the shared PostgreSQL: one CloudNativePG cluster, in a namespace it makes
   itself) and `foundation/mariadb` (the shared MariaDB: one MariaDB of the mariadb-operator, the same way), before the
   apps that keep their data in them; `foundation/authelia` (the cluster's single sign-on: Authelia,
   the forwardAuth Middleware that the routes with `sso: true` name, and its portal's route), before the apps that sit
   behind it; `foundation/zitadel`, the identity provider
3. **services** — `services/transmission`, `services/servarr` (after transmission: its post setup adds it to the
   *arrs as their download client), `services/jellyfin`: each deploys one app (servarr: the
   *arrs) into its own namespace, with its own volumes, database and routes; `services/vhosts`: shared hosting, one
   namespace per tenant (claimed for `vhosts`), each with its site, host folder, databases and routes;
   `services/aether`, `services/docmost`, `services/immich` (on the shared PostgreSQL with VectorChord,
   `k8s.postgres.vectorchord`), `services/dashi` and `services/etnafinance` (placeholders until their images are
   published), `services/minecraft` (a TCP game server on a LoadBalancer Service, no route), `services/monitoring`
   (Prometheus, Alertmanager, Grafana behind the sign-on, kube-state-metrics; it owns two ClusterRoles and their
   bindings, and scrapes the ingress controller on `k8s.ingress.metrics_port`)
4. **front page** — `services/samplecontent`, last: it lists the Ingresses of the cluster labelled
   `autobott-k8s/link`, so it runs after every role that applies routes

No entry has `vars:`: the playbook passes no data between roles. A value that two roles, or a role and the helpers,
both need is a cluster setting in `k8s_config` (`k8s.cnpg`, `k8s.postgres`, `k8s.mariadb_operator`, `k8s.mariadb`,
`k8s.sso`, `k8s.tls`). Each role runs
alone by its tag (`role_k8s_<name>`).

### Deploy model

Ansible connects over SSH like autobott and talks to the API from the host (it is not reachable from outside). Every
role applies its manifests as root, with the admin kubeconfig (`k8s_admin_access`). An app role, in this order:
- makes its namespace (`k8s_<app>.namespace`) with the namespace helper (`roles/foundation/_helpers/k8s_namespace`),
  which checks the admin kubeconfig, creates the namespace with its Pod Security level, and claims it for the role
  (label `autobott-k8s/owner`: one role per namespace, a second one fails). A namespace that autobott-k8s didn't create
  is refused;
- turns its host directories into local PersistentVolumes reserved for it (`k8s_volumes`);
- makes its login and database on the shared PostgreSQL, with the Secret `<name>-postgres` in its namespace
  (`k8s_postgres`), or on the shared MariaDB, with the Secret `<name>-mariadb` (`k8s_mariadb`);
- applies its NetworkPolicy, ConfigMaps, Secrets, claims and Services;
- applies its routes (`k8s_route`): the Ingresses, their certificates from the cluster's ClusterIssuer, and the single
  sign-on check, which deletes the Ingresses that reach an app without a login of its own outside the sign-on;
- applies its workload last.

`state: absent` deletes its namespace with everything in it, routes and certificates included, and its PersistentVolumes
(the host directories stay), then its database objects (`k8s_postgres` or `k8s_mariadb` with no database; the data
stays in the server). `foundation/postgres`, `foundation/mariadb`, `foundation/authelia` and `foundation/zitadel` make
their own namespaces the same way; `core/certmanager` and `core/cnpg` put the owner label on theirs as they apply them,
and `core/mariadb_operator`'s manifest carries it. So no app lands in them.

Nothing in the cluster keeps a role in its namespace: the task's `namespace:`, the owner label and review do. autobott's
k3s role provides the admin kubeconfig and the packages; the namespace helper checks the kubeconfig. See
`docs/deploy-model.md` ("App deployment", "Limits").

### Role Organization

```
roles/
  core/          # cluster infrastructure, applied by root, no app, depends on nothing: certmanager
                 # (cert-manager and the ClusterIssuer), cnpg (the CloudNativePG operator), mariadb_operator (the
                 # mariadb-operator), and future operators.
  foundation/    # what the apps build on, depends on core: authelia (single sign-on, with its forwardAuth
                 # Middleware), postgres (the shared PostgreSQL: one CloudNativePG cluster for every app), mariadb
                 # (the shared MariaDB: one MariaDB of the mariadb-operator for every app), zitadel
                 # (identity provider with its own login, OIDC and SAML for other apps).
                 # _helpers/: small roles imported by bare name (ansible.cfg puts roles/foundation/_helpers on the role
                 # path), their inputs in the vars of the import: k8s_namespace (creates or deletes a role's
                 # namespace and claims it for the role), k8s_volumes (host directories as local PVs reserved for one
                 # namespace), k8s_postgres (an app's logins, databases and database Secrets on the shared
                 # PostgreSQL), k8s_mariadb (the same on the shared MariaDB), k8s_route (an app's Ingresses,
                 # certificates, single sign-on check, front-page labels)
  services/      # the apps people use, depend on core and foundation: servarr (the *arrs), transmission,
                 # jellyfin, vhosts (shared hosting: one namespace per tenant, with its PHP or static site,
                 # databases and routes), aether (music, SQLite), docmost (wiki), immich (photos), dashi and
                 # etnafinance (placeholders until their images are published), minecraft (game server, TCP on a
                 # LoadBalancer Service), monitoring (Prometheus, Alertmanager, Grafana: the node, the pods and
                 # the request traffic), samplecontent (the cluster's front page, with links to the apps; the
                 # template for new app roles)
```

### Role Conventions

Every app and core role follows this layout (the helpers of `foundation/_helpers` have no switch and no tag: they run as part
of the role that imports them):
```
roles/<layer>/<role-name>/  (apps: roles/services/<role-name>/)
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
  itself (defaults, facts, registered results, task vars), the shared settings of `group_vars/all/k8s.yaml`
  (`k8s_config`, `k8s_admin_access`, ...), and what the helpers of `foundation/_helpers` it imports define (the
  helpers are checked too). Never another role's settings, and never autobott's (`k3s.*`, `linux_basic.*`,
  `run_role_k3s`). Exceptions are listed in the script with their reason (none today)
- **No data between roles.** A value that two roles, or a role and the helpers, both need is a cluster setting in
  `k8s_config` (`group_vars/all/k8s.yaml`, e.g. `k8s.postgres`, `k8s.sso`, `k8s.tls`), and the inventory overrides it
  there (`k8s:`). The playbook's entries have no `vars:`
- **Intent only:** an app role's settings, templates and tasks never name Traefik, Authelia, its Middleware or
  CloudNativePG. The role says what it needs (a route with `sso: true`, `tls: host`, a database, a volume); the
  helpers and `k8s_config` translate it for the platform. Those names live only in the helpers, `k8s_config` and the
  platform roles
- Every app role has `run_role_k8s_<name>: false` in defaults (opt-in per host)
- Tasks always use `block:` with `tags: [role_k8s_<name>]` and `when: run_role_k8s_<name> | bool`
- Use fully-qualified module names (`ansible.builtin.*`, `kubernetes.core.*`)
- Variables follow `k8s_<rolename>_<setting>`; the user dict `k8s_<rolename>` is merged into
  `k8s_<rolename>_defaults` with `combine(recursive=true)` into `k8s_<rolename>_config`
- Sensitive defaults (passwords, keys) use empty string `""` — must be overridden in the inventory secrets
- **An app role owns its namespace:** its settings `namespace` (default the role's name; servarr: one for all its
  apps), `state` (`present` or `absent`) and `pod_security` (`restricted`, or `baseline` only if the app can't run
  `restricted`; `privileged` only through the helper's opt-in `k8s_namespace_allow_privileged`, set by the role for a
  feature that needs it: transmission's VPN sidecar). It imports `k8s_namespace` first (`k8s_namespace_name`, `k8s_namespace_owner`: the role's name as a
  literal, `k8s_namespace_pod_security`), which creates the namespace and claims it (label `autobott-k8s/owner`: one
  role per namespace, a second one fails). On `state: absent` it imports `k8s_namespace` with `k8s_namespace_state: absent` first (its owner check
  fails before anything is deleted), then `k8s_postgres` or `k8s_mariadb` with `[]` (if it has a database): the namespace goes with
  everything in it, its routes and certificates too, and then its PersistentVolumes; the host directories stay. It imports neither
  `k8s_route` nor `k8s_volumes` then, and checks none of its other settings
- **One template per resource kind**, named after the kind: `configmap.yaml.j2`, `deployment.yaml.j2`,
  `service.yaml.j2`, `secret.yaml.j2`, and the usual short name for long kinds (`netpol.yaml.j2`, `pvc.yaml.j2`).
  Never mix kinds in one file; several resources of one kind go in its file as `---` documents. The deploy task
  lists the files in apply order (`k8s_<rolename>_manifests`): a ConfigMap, Secret or PVC before the workload that
  uses it
- Manifests: no `namespace:` (the task sets it; the PostgreSQL and MariaDB helpers' manifests set it, as they go to
  two namespaces); ClusterIP Services; a NetworkPolicy that only lets the ingress controller in; non-root pods with a
  read-only root filesystem and no ServiceAccount token
- **Routes through the route helper:** an app role has no Ingress template. Its addresses are routes in its own
  settings (`routes`, a list; servarr: `apps.<app>.route`; a foundation role with one address: `route`), each with
  `name`, `hosts`, and `paths`, `sso`, `sso_except_paths`, `https_only`, `tls`, `link`, `title`, `link_path` where
  needed (fields and defaults: the header of `roles/foundation/_helpers/k8s_route/tasks/main.yaml`). The role fills
  in its own defaults (its name, `sso`, `tls: host`) and imports `k8s_route` (`k8s_route_namespace`,
  `k8s_route_owner`: the role's name as a literal, `k8s_route_list`, and `k8s_route_tls_wildcard` for a wildcard
  certificate) after its Services and before its workload. The helper deletes the routes the role no longer renders.
  A host the app also needs in its own config (Zitadel's `route.host`, Authelia's `authelia_url`) is written once,
  in the role's settings. There is no cluster domain setting (see "Addresses" in `docs/deploy-model.md`)
- **TLS per app:** every route with a host gets a certificate by default (`tls: host`, from the cluster's
  ClusterIssuer `k8s.tls.issuer`, which `core/certmanager` makes). A role whose apps share one domain may offer a
  wildcard (servarr's `tls_wildcard`): one Certificate in the namespace for `*.<domain>`, named by the routes with
  `tls: wildcard`. See "HTTPS" in `docs/deploy-model.md`
- **Single sign-on:** an app with no login of its own (the *arrs), or one put behind the sign-on (transmission with
  `sso: true`, on top of its RPC login), labels its Service `autobott-k8s/sso: required`, and its routes default to
  `sso: true`. The route helper deletes the Ingresses
  of the namespace that reach such a Service outside the sign-on, and fails the run on a route to it without
  `sso: true`. So the role applies its NetworkPolicy and its Services (with the label) before `k8s_route`, and its
  workload after it (transmission with `sso: false` turns that around: see its About.md). See
  "Single sign-on" in `docs/deploy-model.md`
- **The front page finds the apps:** the route helper labels the Ingress of every route with `link: true` (the
  default) and a host; samplecontent lists them. `link: false` keeps a route off the page. Nothing to add to
  samplecontent
- Host directories (app data, media): pass them to the volumes helper (`k8s_volumes`, after `k8s_namespace`) as
  `k8s_volumes_list`, with `k8s_volumes_namespace` the role's namespace. It turns each into a local
  PersistentVolume reserved for one claim of that namespace; the role mounts that claim (`volumeName:
  <namespace>-<claim>`). Never `hostPath`. See the header of `roles/foundation/_helpers/k8s_volumes/tasks/main.yaml` and
  `roles/services/jellyfin`
- An app that keeps its data in PostgreSQL uses the shared one, never a server of its own: it imports `k8s_postgres`
  after its namespace (`k8s_postgres_namespace`, `k8s_postgres_names`, e.g. `[myapp]`), which makes the login and the
  database `<name>` (the name as given; by convention the namespace's own name, a namespace with more than one adds a
  suffix: `zitadel-stage`) and the Secret `<name>-postgres` in the app's namespace. The app labels its pods
  `autobott-k8s/postgres-client: "true"`, reads `POSTGRES_HOST`, `POSTGRES_PORT`, `POSTGRES_DB`, `POSTGRES_USER` and
  `POSTGRES_PASSWORD` from that Secret, connects over TLS (`sslmode=require`: the server refuses it without), and
  fails before its workload when the Secret is missing. The app must support the shared server's
  PostgreSQL major version. Extensions its login may not create go in `k8s_postgres_extensions` (CloudNativePG creates
  them as the superuser); `vchord` also needs the cluster setting `k8s.postgres.vectorchord` (see
  `roles/services/immich`). See `roles/foundation/zitadel` and "Shared PostgreSQL" in `docs/deploy-model.md`
- An app that keeps its data in MariaDB (or MySQL) uses the shared MariaDB the same way: it imports `k8s_mariadb`
  (`k8s_mariadb_namespace`, `k8s_mariadb_names`), which makes the login, the database and its grant `<name>` (as
  given, the same convention) and the Secret `<name>-mariadb`. The app labels its pods
  `autobott-k8s/mariadb-client: "true"`, reads `MARIADB_HOST`, `MARIADB_PORT`, `MARIADB_DATABASE`, `MARIADB_USER`
  and `MARIADB_PASSWORD`, and connects over TLS without checking the server's certificate (the server and the login
  refuse it without), and fails before its workload when the Secret is missing. See `roles/foundation/mariadb` and
  "Shared MariaDB" in `docs/deploy-model.md`
- Apply manifests as root, one resource per loop item, with server-side apply (field manager `autobott-k8s`) — copy
  the deploy block of `roles/services/samplecontent`
- Never spell out the API login. Take it from `group_vars/all/k8s.yaml` as `module_defaults`: `group/kubernetes.core.k8s:
  "{{ k8s_admin_access }}"`
- Change nothing on the host: what it needs belongs in autobott. The one exception is the app data folders that the
  volumes helper (`k8s_volumes`) creates: an app's (`k8s_volumes_list`), and the shared PostgreSQL's and MariaDB's. Work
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

1. Copy `roles/services/samplecontent` to `roles/services/<rolename>/` (an app; a shared service goes to
   `roles/foundation/<rolename>/`), without its list of apps (`show_services`, `https_port`, and the two tasks that
   find and list the apps)
2. In defaults: `run_role_k8s_<rolename>: false`, `k8s_<rolename>: {}` and `k8s_<rolename>_defaults`, with
   `namespace: <rolename>`, `state: present`, `pod_security: restricted` and `routes` (a route named `<rolename>`;
   its `hosts` come from the inventory, not the catch-all of samplecontent)
3. In tasks: keep the shape — merge the config, check it (only on `present`), then as root (`k8s_admin_access`):
   `k8s_namespace` (`k8s_namespace_name: "{{ k8s_<rolename>_config.namespace }}"`, `k8s_namespace_owner: <rolename>`,
   `k8s_namespace_pod_security`), then, if it has host directories, `k8s_volumes` (see the comment in samplecontent's
   tasks, or `roles/services/jellyfin`), then, if it keeps its data in PostgreSQL or MariaDB, `k8s_postgres` or
   `k8s_mariadb` (step 5), then the manifests into `k8s_<rolename>_config.namespace`, then `k8s_route`
   (`k8s_route_owner: <rolename>`), then the workload. A `Remove` block for `state: absent`: `k8s_namespace` with
   `k8s_namespace_state: absent`, then `k8s_postgres` or `k8s_mariadb` with `[]` if it has a database. Tag `role_k8s_<rolename>`
4. Write the manifests in `templates/`, one file per resource kind (`deployment.yaml.j2`, `netpol.yaml.j2`, ...),
   and list them in apply order in `k8s_<rolename>_manifests` of the deploy task: the NetworkPolicy first, the
   Services before `k8s_route`, the workload after it
5. If the app keeps its data in PostgreSQL, copy from `roles/foundation/zitadel` the `k8s_postgres` import, the
   reading of the Secret `<name>-postgres` (environment variables, the label `autobott-k8s/postgres-client`) and the
   check that fails while that Secret is missing. With MariaDB: the same with `k8s_mariadb`, the Secret
   `<name>-mariadb` and the label `autobott-k8s/mariadb-client`
6. If the app has no login of its own: the label `autobott-k8s/sso: required` on its Service, and `sso: true` as its
   routes' default. `pod_security: baseline` only if the app can't run `restricted`
7. Add the role to `autobott-k8s.yaml`, with the other services and before `services/samplecontent`, without `vars:`.
   The front page lists its routes by itself (`link: false` keeps one off)
8. Enable it, with its routes' hosts, in `inventory/host_vars/ansible-autobott2-linux-debian-13-k3s/k8s.yaml` and
   test: `make vagrant-run TAG=role_k8s_<rolename>,role_k8s_samplecontent`
9. Lint: `make lint`

## Key Files

| File | Purpose |
|------|---------|
| `autobott-k8s.yaml` | Main playbook — add new roles here; the order of the roles, without `vars:` (no data passes between roles) |
| `group_vars/all/k8s.yaml` | Cluster settings (`k8s_config`: ingress, storage node, and the values two roles share: `cnpg`, `postgres`, `mariadb_operator`, `mariadb`, `sso`, `tls`) and the admin login (`k8s_admin_access`), shared by every role; contains `autobott_k8s_version` — bump before release |
| `docs/deploy-model.md` | The deploy model: what the cluster must provide, app deployment, single sign-on, HTTPS, shared PostgreSQL and MariaDB, limits |
| `roles/foundation/_helpers/k8s_namespace` | Namespace helper, imported first by every app role and by `foundation/postgres`, `mariadb`, `authelia` and `zitadel`: checks the admin kubeconfig, creates or deletes the role's namespace, and claims it for the role (`autobott-k8s/owner`) |
| `roles/foundation/_helpers/k8s_volumes` | Volumes helper, imported after `k8s_namespace` by the roles with host directories: host directories as local PVs reserved for the role's claims |
| `roles/foundation/_helpers/k8s_postgres` | PostgreSQL helper, imported by the roles with a database on the shared PostgreSQL: their logins and databases (CloudNativePG objects) and the Secrets `<name>-postgres` |
| `roles/foundation/_helpers/k8s_mariadb` | MariaDB helper, imported by the roles with a database on the shared MariaDB: their logins, databases and grants (mariadb-operator objects) and the Secrets `<name>-mariadb` |
| `roles/foundation/_helpers/k8s_route` | Route helper, imported by every role with an address, after its Services and before its workload: Ingresses, certificates, the single sign-on check, pruning, front-page labels. Its header lists the fields of a route |
| `roles/core/certmanager/tasks/webhooks.yaml` | Imported by `core/certmanager`'s `tasks/main.yaml`: spells out the default scope of the rules of cert-manager's webhook registrations before they are applied |
| `roles/core/cnpg/files/` | CloudNativePG's release manifest, as published; excluded from lint (`roles/.ansible-lint`) |
| `roles/core/certmanager/files/` | cert-manager's release manifest, as published; excluded from lint (`roles/.ansible-lint`) |
| `roles/core/mariadb_operator/files/` | mariadb-operator's resource types, as published, and an autobott variant of its manifest, edited by hand (the edits: its header and the role's About.md); excluded from lint |
| `roles/services/samplecontent` | The cluster's front page with links to the apps — the template for new app roles |
| `roles/services/vhosts` | Shared hosting: one namespace per tenant (`k8s_vhosts.tenants`), all owned by `vhosts`; `tasks/tenant.yaml` runs once per tenant and imports the helpers with its values — the pattern for a role with many namespaces |
| `scripts/role_boundaries.py` | Run by `make lint`: fails when a role reads another role's or autobott's settings; its allowed exceptions are listed in it |
| `Makefile` | All commands — read before running anything |
| `inventory/vagrant.yaml` | Overlay on autobott's vagrant inventory |
| `CLAUDE.md` | Symlink to `AGENTS.md` — Claude Code reads the same guide |
