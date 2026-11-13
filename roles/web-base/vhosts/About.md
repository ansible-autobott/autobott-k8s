# Vhosts Role — Architecture & Decisions

## Overview

Binds the addresses of the cluster. One list in the inventory (`k8s_vhosts.entries`) becomes every Ingress of the
apps, and the Traefik forwardAuth Middleware of Authelia. It works like autobott's bare-OS `vhosts` role, which does
the same for Caddy: you say which host goes to which app, and whether Authelia stands in front. It runs last in the
play, after the roles that install the apps.

Who does what:

- **App roles only install:** namespace, storage, database, workload, Service, NetworkPolicy. No Ingress, no host
  setting for routing, no reference to Authelia's Middleware.
- **`web-base/authelia` only installs Authelia:** users, cookies, access rules, its Deployment and Service, in its own
  namespace (`k8s_authelia.namespace`, default `authelia`). No Ingress, no Middleware.
- **This role binds:** every Ingress of the cluster, and the Middleware in Authelia's namespace.

## Decisions

- **Explicit entries only:** an app without an entry has no address. There is no `<app>.<domain>` default, as in
  autobott.
- **TLS later:** Traefik's default (self-signed) certificate, as before.
- **Authelia's access rules stay in the Authelia role:** this role only decides whether a request goes through
  Authelia. What Authelia then allows is in `k8s_authelia.rules`.
- **Ingresses live in the app's namespace:** Kubernetes needs the backend Service in the namespace of the Ingress.
  They are applied as the deploy user with a token of the `autobott` account, which is admin in every app namespace
  and refused everywhere else. Root does the rest: it looks at the cluster, deletes, and applies the Middleware (the
  account can't create Traefik Middlewares).
- **The exception to "manifests set no namespace":** every other role leaves `metadata.namespace` out and lets its
  task set it. Here one task applies Ingresses of many namespaces, so each Ingress names its own.
- **Apps that need their public host in their own config keep a setting for it:** Zitadel's `host` (its
  `ExternalDomain`), Authelia's `authelia_url`. The operator writes the same host in the vhost entry. Nothing checks
  that the two agree, as with autobott's bare-OS apps.
- **Fail closed when an app's own login is off:** an app role labels its Service `autobott-k8s/sso: required` when
  the app has no login of its own (the *arrs always; transmission, stash and xbvr with `sso: true`). Two steps keep
  such an app from being reached without Authelia:
  - the app role, before it applies the app without its login, deletes the Ingresses of its namespace that route to
    it without the Middleware (role `_helpers/k8s_sso_guard`; the `<name>-bypass` of an entry behind Authelia stays).
    This role creates them again, behind Authelia, at the end of the play. Until then the app has no address: longer
    if a role in between fails, or if the app role ran alone (then run this role too);
  - this role refuses an entry that routes to such a Service without `authelia: true`: it deletes that entry's Ingress
    and its `<name>-bypass`, then fails the run. The app has no address until the entry is fixed.
- **Ingresses are owned by label:** each carries `autobott-k8s/vhost: <entry name>`. An Ingress with the label that no
  entry renders any more is deleted.
- **Same Ingress names as before** (`jellyfin`, `sonarr`, `sonarr-bypass`, `authelia`, ...) and the same field manager
  (`autobott-k8s`): the Ingresses that already run are taken over without downtime.

## Entries

`k8s_vhosts.entries` is a list; each entry makes one Ingress.

| Field | Default | Meaning |
|-------|---------|---------|
| `name` | required | the Ingress's name, unique within its namespace; also the default Service |
| `namespace` | required | the app's namespace |
| `enabled` | `true` | `false`: no Ingress, and an existing one is deleted |
| `hosts` | required, may be `[]` | `[]`: any host (the catch-all, lowest priority); at most one such entry |
| `paths` | `[{path: /}]` | each `{path, service, port}`: `service` defaults to the entry's name, `port` to `http` (a port's name, or a number) |
| `authelia` | `false` | behind the forwardAuth Middleware (not on Authelia's own entry) |
| `authelia_except_paths` | `[]` | only with `authelia` and a host: path prefixes routed without the Middleware, see "Bypass paths" |
| `https_only` | `false` | only Traefik's `websecure` entry point (for apps that take passwords) |
| `title`, `link`, `link_path` | `name \| capitalize`, `true`, `/` | how the front page (`webservices/samplecontent`) lists it |

The defaults are in `k8s_vhosts_entry_defaults` (`defaults/main.yaml`), which the front page reads too; `title` is
computed from the name. `enabled`, `authelia`, `https_only` and `link` take `true` or `false` without quotes.

Next to `entries`, the setting `authelia` says where Authelia runs and how the Middleware is called:
`{namespace: authelia, service: authelia, port: 9091, middleware: forwardauth}`. Change `namespace` when
`k8s_authelia.namespace` is not the default: nothing carries one setting to the other.

```yaml
k8s_vhosts:
  entries:
    - name: sonarr
      namespace: servarr
      hosts:
        - sonarr.example.org
      authelia: true
      authelia_except_paths:
        - /api
```

### Bypass paths

`authelia_except_paths` lists path prefixes that skip Authelia, for the tools that call an app's API with its API key
(`[/api]` for sonarr): the key is then all that protects them. An entry covers the paths below it (`/api` covers
`/api/v3/...`, not `/apix` and not `/api` itself). They are absolute, not `/` alone, with no trailing `/`.

They become a second Ingress, `<name>-bypass`: the same hosts, no Middleware, `websecure` only, to the Service of the
entry's first path. Traefik takes the route with the longer rule, so these paths go straight to the app and everything
else stays behind Authelia. Apps behind Authelia that have no login of their own would be open on these paths, so use
it only for apps with an API key.

## What a run does

1. **Checks, all before the first change of the cluster:** a run that fails leaves the cluster as it was, with one
   exception, the Ingresses of an entry that leaves an app without a login outside Authelia (below).
   - Each entry is well formed: names are DNS labels (an entry's name at most 63 characters, 56 with bypass paths, so
     that `<name>-bypass` is one too), hosts are host names, paths start with `/`; `enabled`, `authelia`,
     `https_only` and `link` are `true` or `false` without quotes (a quoted `"false"` would read as true);
     `authelia_except_paths` only with `authelia: true` and a host (not on the catch-all, whose bypass Ingress would
     have no host and could outrank other hosts' routes).
   - Authelia's own entry (a path to its Service in its namespace) is not behind Authelia: the portal can't sit behind
     itself.
   - No two Ingresses get the same name in a namespace (the `-bypass` ones count), and at most one enabled entry is
     the catch-all.
   - An entry whose namespace doesn't exist is skipped with a message: its app is off, and the entry waits. A
     namespace that exists but autobott-k8s didn't create fails the run (the account is admin there).
   - The autobott account is bound to `admin` in the namespace (the RoleBinding that `_helpers/k8s_namespaces` gives
     each app's namespace). The label alone also lets in namespaces that autobott-k8s created for the account itself,
     the shared PostgreSQL, cert-manager and db-operator, where the account never works: an entry there fails here,
     instead of on the account's refused apply after the prune.
   - A Service labelled `autobott-k8s/sso: required` is only reached by an entry with `authelia: true`. An entry that
     breaks this has its Ingress and its `<name>-bypass` deleted, as root, before the run fails: the app may already
     run without its login, and the Ingress of an earlier run would keep routing to it. This is the one change a
     failing run makes.
   - Every Service of every path exists. A missing Service in an existing namespace fails the run: deploy the app
     first, or name its Service in `paths`.
   - With an entry behind Authelia, Authelia's Service exists. Traefik doesn't build a route whose Middleware is
     missing, so without this check the requests would go to whatever else answers the host.
2. **Prune:** delete the Ingresses with the `autobott-k8s/vhost` label that no entry renders any more. This is first,
   so a removed bypass closes even when a later step fails.
3. **Middleware:** apply the forwardAuth Middleware in Authelia's namespace, as root, when an entry is behind
   Authelia. It sends every request to Authelia's Service, passes it on only when Authelia approves, and copies the
   `Remote-User`, `Remote-Groups`, `Remote-Email` and `Remote-Name` headers of the answer into it.
4. **Ingresses:** apply each one with server-side apply (field manager `autobott-k8s`), one per loop item.

The Ingresses of an entry behind Authelia name the Middleware in the annotation
`traefik.ingress.kubernetes.io/router.middlewares` as `<namespace>-<name>@kubernetescrd`
(`authelia-forwardauth@kubernetescrd`). The role derives that from its `authelia` setting (`k8s_vhosts_middleware_ref`:
don't set it).

A dry run (`--check`) can't foresee the check of `autobott-k8s/sso` on a run that labels a Service for the first time
(an app whose `sso` is turned on): the app role's dry run doesn't change the label, so this role checks the label the
Service has now.

## Upgrading a running cluster

Before this role, each app role applied its own Ingress. vhosts takes over an Ingress that has the same name and
namespace as one of its entries (the names stay the same, see "Decisions"); it never deletes one without its
`autobott-k8s/vhost` label. So before the first run on a cluster that already runs apps:

- write an entry for every Ingress that should stay, with the same `name` and `namespace` (and `authelia: true` where
  the app has no login of its own: the app roles delete an Ingress without the Middleware that reaches such an app);
- delete by hand the ones that should go (`kubectl -n <namespace> delete ingress <name>`): nothing else ever will.

`kubectl get ingress -A -L autobott-k8s/vhost` lists them; an empty last column marks the ones vhosts doesn't own.

## Not tested

- The role was written against the vagrant VM's inventory and checked with lint and syntax checks. It has not run on a
  cluster since the move: the first real run on the VM or on a host is the test. Look first at the Ingresses taken
  over (their names and the field manager stay the same, so they should not be recreated).
- Removing `k8s_authelia` (`state: absent`) while entries still say `authelia: true`: the check of Authelia's Service
  fails the run before anything changes.
- On a cluster, not yet: the deletes of an entry that leaves an app without a login outside Authelia, the app roles'
  deletes before they turn a login off (`_helpers/k8s_sso_guard`), and the check of the account's RoleBinding. Their
  decisions were checked offline against made-up answers of the cluster.

## Configuration Reference

| Setting (`k8s_vhosts.*`) | Default | Purpose |
|--------------------------|---------|---------|
| `entries` | `[]` | one Ingress per entry, see "Entries" |
| `authelia` | `{namespace: authelia, service: authelia, port: 9091, middleware: forwardauth}` | where Authelia runs, and the Middleware's name |

| File | Purpose |
|------|---------|
| `defaults/main.yaml` | the settings, and the defaults of an entry's fields (`k8s_vhosts_entry_defaults`) |
| `tasks/main.yaml` | looks at the cluster, checks, prunes, applies the Middleware as root, the Ingresses as the deploy user |
| `tasks/entries.yaml` | fills in the entries' defaults and checks them, before the cluster is touched |
| `templates/ingress.yaml.j2` | the Ingresses of the entries, and `<name>-bypass` |
| `templates/middleware.yaml.j2` | the forwardAuth Middleware |
