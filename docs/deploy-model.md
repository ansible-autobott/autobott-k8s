# Deploy model — Architecture & Decisions

## Overview

autobott-k8s deploys apps to a Kubernetes cluster that already runs on the host; it never installs Kubernetes, and it
only talks to the cluster's API (see "Only the API"). The cluster-wide software it adds is cert-manager
(`roles/core/certmanager`), and the CloudNativePG operator (`roles/core/cnpg`) behind the shared PostgreSQL
(`roles/foundation/postgres`).

The shared settings, `foundation/provision` and the helpers of `roles/core/_helpers` are the plumbing every other role
builds on. The roles import the helpers by their bare names (`roles/core/_helpers` is on the role path, `ansible.cfg`);
no role imports or reads `foundation/provision`:

| File or role | What it does | How it runs |
|------|--------------|-------------|
| `group_vars/all/k8s.yaml` | The cluster settings and the admin login every role reads, and `autobott_k8s_version` | Ansible loads it because it sits next to the playbook; the inventory overrides it |
| `foundation/provision` | The services list (`k8s_provision.services`): the apps' namespaces, their logins and databases on the shared PostgreSQL, and the Ingresses (`roles/foundation/provision/defaults/main.yaml`) | Twice: phase `prepare` after `foundation/postgres` (the services' namespaces, then the logins, databases and their Secrets), phase `routes` last (the Ingresses) |
| `core/_helpers/k8s_deploy_ready` | Before a role deploys: checks that its namespace (the role's own setting) is there with the right label, and claims it for the role (label `autobott-k8s/owner`: one app role per namespace) | Imported by every app role |
| `core/_helpers/k8s_volumes` | Turns a role's host directories into local PersistentVolumes reserved for its namespace | Imported after `k8s_deploy_ready` by the app roles with host directories, and by `foundation/postgres` |
| `core/_helpers/k8s_sso_guard` | Deletes the Ingresses of an app's namespace that reach it without Authelia's Middleware, before the app's own login goes off (see "Single sign-on") | Imported by `servarr/servarr`, and by `servarr/transmission`, `media/stash` and `media/xbvr` with `sso: true` |
| `core/_helpers/k8s_namespace` | Creates or deletes one namespace (an app's, or the shared PostgreSQL's) | Included by `foundation/provision`'s phase `prepare`, once per namespace; imported by `foundation/postgres` for its own |

The header of each helper's `tasks/main.yaml` lists its inputs.

A value that belongs to one role stays in that role, and the playbook passes it to the roles that need it: the
namespaces of CloudNativePG (`core/cnpg`'s `k8s_cnpg_namespace`) and cert-manager (`core/certmanager`'s
`k8s_certmanager_namespace`) go to `foundation/provision` (`k8s_provision_reserved_namespaces`), and CloudNativePG's to
`foundation/postgres` (`k8s_postgres_cnpg_namespace`).

The cluster settings' defaults fit the autobott k3s role (`../autobott/roles/k8s/k3s/About.md`), which installs and maintains the
cluster and provides the admin kubeconfig and the packages.

## Same inventory as autobott

- The playbook runs with the inventory autobott runs with: same hosts, same connection settings (`ansible_user`,
  `ansible_become_pass` from the sops secrets), same sops key (`<inventory-dir>/sops_key`, `ansible.cfg` enables the
  same `community.sops` vars plugin).
- Ansible connects to the host over SSH, like autobott, and talks to the cluster API from the host itself
  (`https://127.0.0.1:6443`): the API is not reachable from outside (the k3s role firewalls it).
- The play targets `all` without gathering facts. A host is only contacted when a role is enabled on it: every role
  defaults to off.
- **No setting of autobott's is read.** The inventory is shared, but the roles here read only their own settings and
  the cluster settings above (`k8s.*`): the time zone (`k8s.timezone`) and the cluster's HTTPS port
  (`k8s.ingress.https_port`) are set here, even where autobott has the same value. `make lint` checks it
  (`scripts/role_boundaries.py`, see "Role boundaries" in `AGENTS.md`).
- **Every variable starts with `k8s_`.** autobott's roles read `run_role_<name>` and `<name>` from the same
  `host_vars`: an app role here named `homepage` with `run_role_homepage: true` would also switch on autobott's
  bare-OS homepage on that host. So app roles use `run_role_k8s_<name>`, `k8s_<name>`, `k8s_<name>_defaults`, and
  the tag `role_k8s_<name>`.

## What the cluster must provide

| Piece | Default (`k8s.*`) | On autobott's k3s |
|-------|-------------------|-------------------|
| Admin kubeconfig, root-only, with the API server's CA and address in it | `admin_kubeconfig: /etc/rancher/k3s/k3s.yaml` | yes |
| `python3-kubernetes` 24.2 or newer (Debian 13) on the host | | yes (k3s role) |
| Ingress controller with its CRDs (Traefik `Middleware`) | `ingress: traefik` (pods `app.kubernetes.io/name: traefik` in `kube-system`) | k3s default |
| NetworkPolicy enforcement (the apps' NetworkPolicies) | | yes (Calico) |
| Pod Security admission (the namespace labels) | | built into Kubernetes |

The helpers `k8s_deploy_ready` and `k8s_namespace` fail early, with a message and before anything changes, when the
admin kubeconfig is missing. Roles that import neither (`core/certmanager`, `core/cnpg`, provision's phases databases
and routes) fail at their first API call instead. For a cluster autobott doesn't install, provide the package yourself,
and point `k8s.admin_kubeconfig` at the cluster's admin kubeconfig.

## Only the API

autobott-k8s talks to the cluster's API and leaves the host to autobott: the admin kubeconfig and the packages come
from autobott's k3s role, the one place that manages the host (its About.md, "Handoff to deploy tools").
`group_vars/all/k8s.yaml` hands every role its one login, derived from the settings (don't set it), used as
`module_defaults` (`group/kubernetes.core.k8s: "{{ k8s_admin_access }}"`):

- **`k8s_admin_access`**: the admin kubeconfig, as root. Every role deploys with it: the namespaces, the volumes, the
  operators and the apps' manifests.

- **After a k3s reset** (new CA, empty cluster): run autobott's k3s role first, then the whole playbook.

What autobott-k8s still does on the host itself:
- **One change:** root creates the app data folders behind the apps' local volumes (the volumes helper,
  `roles/core/_helpers/k8s_volumes/tasks/main.yaml`).
- **A few reads:**
  - the helpers' check for the admin kubeconfig;
  - the shared PostgreSQL's check for old data in its folder.

Zitadel's login key is generated on the machine that runs Ansible.

**Planned: a managed cluster** (TODO.md). Ansible would run on the controller: the cluster's inventory entry gets
`ansible_connection: local` and `ansible_become: false`, and these variables override the roles' `become`. The login
changes with the settings: `k8s_admin_access` takes your kubeconfig and context. Still open for that:
- storage through the provider's storage classes instead of host folders;
- the checks above.

## App deployment

Every role deploys as root with the admin kubeconfig (`k8s_admin_access`). For each service, `foundation/provision`
(phase prepare) creates the namespace. Each app role has its own namespace setting (`k8s_<app>.namespace`, default
the role's name), written again in its service; nothing checks that they agree. Before it deploys, it checks that
namespace with the deploy-ready helper (`roles/core/_helpers/k8s_deploy_ready`): it exists, autobott-k8s made it, and no
other app role owns it. On the first run the helper claims it for the role (label `autobott-k8s/owner=<role>`: one app
role per namespace, a second one fails, since each would delete the other's volumes and NetworkPolicies). The role then
applies its manifests into that namespace. A namespace made by hand with the same label works the same way: the app
role never reads `foundation/provision`. To remove an app, turn its role off and set `state: absent` on its service; a
role left on fails on its missing namespace and says so.

The owner label and the task's `namespace:` keep a role in its own namespace; nothing in the cluster enforces it (see
"Limits").

## App manifests

- Kubernetes manifests are Jinja templates in the app role's `templates/`, without `namespace:` (the task sets it).
- They are rendered with the template lookup and applied one resource per loop item, so the output shows which
  resource changed, and `--check --diff` is a dry run that shows the diffs
  (`make vagrant-run EXTRA_ARGS="--check --diff"`). The module's own `template:` option is not used: in
  kubernetes.core 6.5 and 6.6 it triggers an ansible-core 2.23 deprecation warning.
- Server-side apply with the field manager `autobott-k8s` and `force_conflicts`: fields removed from a template are
  removed from the cluster, and changes made by hand are taken back.
- **No pruning:** a resource removed from a template stays in the cluster. Delete it by hand, or remove the app
  (`state: absent` on its service, with its role off) and deploy it again. The exceptions are `foundation/provision`'s: it owns the Ingresses
  and the database objects by label and deletes the ones no service renders any more.
- **The Ingresses are not in the app roles:** they are in `foundation/provision`, whose manifests set `metadata.namespace`
  themselves, because one task applies Ingresses of many namespaces.

## Addresses

There is no cluster domain setting. The address of each app is the `hosts` of its service in
`k8s_provision.services` (`roles/foundation/provision`), which you write out. The two apps that also need an address in
their own configuration have their own setting for it: Authelia's `cookies` (the cookie domain and the portal's
`authelia_url`) and Zitadel's `host`. Write the same hosts in their services.

- **A real host:** set the hosts of the services, Authelia's `cookies` and `rules`, and Zitadel's `host` in the
  host's inventory. The DNS records (e.g. a wildcard `*.example.com`) are yours: this repo only names the hosts.
- **One cookie domain for the protected apps:** Authelia's single sign-on covers the apps under a cookie's domain, so
  put them under one (or give Authelia one cookie per domain). A cookie domain needs a dot: Authelia refuses one
  without.
- **The defaults fit the vagrant VM:** browsers and curl resolve every `*.localhost` name to the local machine, so
  `http://<app>.k3s.localhost:8083/` reaches the VM (vagrant forwards 8083 to the same port there, Traefik's HTTP
  port) without DNS. Plain `localhost` would have no dot, hence `k3s.localhost`.
- **`k8s_config` is a group var:** some app roles' defaults read it (e.g. `k8s_config.ingress.https_port`), and so do
  the helpers they import. It is the merge of `k8s_defaults` and the inventory's `k8s`, in `group_vars/all/k8s.yaml`,
  so it resolves in every role, also one that runs alone (`-t role_k8s_<app>`).

## Single sign-on

The cluster's single sign-on is split in two. `foundation/authelia` installs Authelia (its About.md covers users, rules
and cookies), in its own namespace (`k8s_authelia.namespace`, default `authelia`), with the Traefik forwardAuth
Middleware (`k8s_authelia.middleware`, default `forwardauth`). `foundation/provision` puts the apps behind it: the
Ingresses of a service with `authelia: true` name that Middleware, in the namespace of Authelia's service (`authelia`
in `k8s_provision.services`), in its phase routes (`roles/foundation/provision/tasks/routes.yaml`). Write the same
namespace and Middleware name in both (`k8s_provision.authelia.middleware`); phase routes fails while the Middleware is
missing from the service's namespace. The app roles know nothing about it. There is no cluster setting for it any more
(`k8s.sso` and `k8s_sso_middleware_ref` are gone).

- **Traefik asks Authelia about every request** of a route behind the Middleware and passes it on only when Authelia
  approves; a browser that isn't logged in goes to Authelia's portal. One login covers every app under the cookie's
  domain.
- **No protected app without the Middleware:** Traefik doesn't build a route whose Middleware doesn't exist, and its
  requests go to whatever else answers the host (a catch-all such as the front page without a host, or Traefik's
  404): the app is unreachable, and nothing says why. So `foundation/provision` (phase routes) checks that the Middleware
  exists before it routes anything, and fails the run when it doesn't: deploy Authelia first
  (`run_role_k8s_authelia: true`, tag `role_k8s_authelia`). A dry run of Authelia's first deploy creates no Middleware,
  so `--check` fails there too.
- **No app without a login left open:** an app with no login of its own (the *arrs always; transmission, xbvr and
  stash with `sso: true`) labels its Service `autobott-k8s/sso: required`. `foundation/provision` refuses a service that
  routes to such a Service without `authelia: true`: it deletes the service's Ingresses, then fails the run.
- **Isolated before it starts:** the app applies its NetworkPolicy before its workload, so its first pods (a new
  namespace has no NetworkPolicy) never answer any pod of the cluster. Before it applies the workload without its
  login, the app role deletes the Ingresses of its namespace that route to it without the Middleware (left from a run
  before its `sso` was on; the helper `k8s_sso_guard`). Its Ingress comes back last, from
  `foundation/provision`'s phase routes, behind Authelia: until then the app has no address, and the check above
  refuses a service without `authelia: true`.
- **HTTPS:** Authelia's session cookie only travels over HTTPS, so the protected apps are used at
  `https://<host>/`: on the vagrant VM `https://<app>.k3s.localhost:8446/` (vagrant forwards 8446 to the
  same port there, Traefik's HTTPS port), with Traefik's self-signed certificate. Where the cluster redirects HTTP
  to HTTPS (autobott's `k3s.https_redirect`, on for the vagrant VM), plain HTTP gets there too; without the redirect
  Authelia refuses it (`400`).
- The Middleware is a resource of Traefik's CRDs (`middlewares.traefik.io`, `traefik.io/v1alpha1`), which k3s
  installs with Traefik.

## Shared PostgreSQL

The `foundation/postgres` role deploys the cluster's shared PostgreSQL, in its own namespace (`k8s_postgres.namespace` and
`k8s_postgres.cluster`, settings of that role; `foundation/provision` has its own copy, `k8s_provision.postgres`), on the
CloudNativePG operator that `core/cnpg` installs before it; its About.md covers the server, its limits and how apps
reach it. An app that keeps its data in PostgreSQL
gets a login and a database there, instead of a server of its own, from its service, like its address.

- **The app's service asks for it:** `database: true` on the service (`roles/foundation/provision/defaults/main.yaml`, and
  the phase that makes them, `tasks/databases.yaml`). `foundation/provision` makes, as root, a login and a database on the
  server, both named `<namespace>-<name>`, as CloudNativePG objects next to it, and writes the connection details into
  the Secret `<name>-database` in the app's namespace. The app role declares nothing. See `roles/foundation/zitadel`
  for the pattern.
- **The order of the run:** `foundation/postgres` makes its own namespace; `foundation/provision`'s phase prepare runs
  after it and before the apps, and waits until CloudNativePG has made the login and the database: the Secret is there
  when the app role runs.
- **The app connects** with `POSTGRES_HOST`, `POSTGRES_PORT`, `POSTGRES_DB`, `POSTGRES_USER` and `POSTGRES_PASSWORD`
  from that Secret, over TLS (`sslmode=require`; the server's certificate isn't checked: the traffic never leaves the
  node). The server refuses a connection without TLS. The host is `<cluster>-rw.<namespace>.svc` on 5432. The app must
  support the server's PostgreSQL major version.
- **What a new host needs:** `run_role_k8s_postgres: true`, and `database: true` on the app's service. No password to
  set: `foundation/provision` makes one per login and keeps it next to the server.
- **Each app reaches only its own database:** the login only gets into the database with its own name (`pg_hba`). The
  shared PostgreSQL's NetworkPolicy lets in the pods that carry the label `autobott-k8s/postgres-client: "true"`, and
  the app labels its pods with it. Any app role's pods can set that label, so on the network the isolation between
  apps rests on the roles. What guards the data are the logins: an app has the password of its own login only, and
  that login reaches only its own database.
- **Removing the app** (`state: absent` on its service) deletes the namespace with its Secret, and the objects of
  its login and database, but the login and the database stay in PostgreSQL (`retain`): deploying the app again
  takes them over, and the app finds its data.
- **No app in the shared PostgreSQL's namespace:** `foundation/postgres` makes that namespace itself, with the namespace
  helper. `foundation/provision` refuses a service in it (`k8s_provision.postgres.namespace`) before it changes anything.

## Limits

- **Every role deploys as cluster admin.** Nothing in the cluster keeps a role's manifests in its own namespace: a
  wrong template or variable can change any namespace, the cluster-wide resources, `kube-system`, cert-manager or the
  shared PostgreSQL. What keeps roles apart is the code: the task sets each manifest's namespace, the owner label
  (`autobott-k8s/owner`) claims a namespace for one role, and review and `make lint` check the roles.
- **Only a name check keeps a service out of the shared PostgreSQL's namespace:** `foundation/provision` refuses
  `k8s_provision.postgres.namespace`. When that setting and `k8s_postgres.namespace` disagree, a service can land in
  the PostgreSQL's namespace, and its `state: absent` would delete the server.
- The Ansible user can sudo to root, and root reads the admin kubeconfig: whoever controls the playbook or the
  inventory controls the cluster.

## Configuration Reference

| File | Purpose |
|------|---------|
| `group_vars/all/k8s.yaml` | Cluster settings (`k8s_defaults`, overridden by the inventory's `k8s`), `k8s_config`, the login `k8s_admin_access`, `autobott_k8s_version` |
| `autobott-k8s.yaml` | The play; passes the namespaces of cnpg and cert-manager to the roles that refuse or reach them |
