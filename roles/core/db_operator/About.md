# db-operator Role — Architecture & Decisions

## Overview

Installs db-operator (`ghcr.io/db-operator/db-operator`), the operator that creates databases and logins on a database
server for the `Database` objects that apps declare. An app puts a `Database` object in its own namespace; db-operator
makes the database and its login on the server and writes the connection details into a Secret in the app's namespace.
This role installs db-operator and nothing more: which server it works on is a `DbInstance` object, registered by the
role of that server (`core/postgres`), and the apps declare their own databases. Root applies all of it with the
admin kubeconfig (`k8s_admin_access`). Nothing goes on the host. db-operator's webhook needs a TLS certificate that the
API server trusts, and cert-manager makes it (role `core/certmanager`, which runs before this one and has to be
deployed: the role stops with a message when it isn't).

## Decisions

- **No Helm: the release's generated files, plus our own templates:**
  - `files/2.45.1/` holds five files that release `2.45.1` generates, kept exactly as published
    (`https://raw.githubusercontent.com/db-operator/db-operator/2.45.1/<path>`) and excluded from lint
    (`roles/.ansible-lint`):

    | File | Path in the release | sha256 |
    |------|---------------------|--------|
    | `kinda.rocks_databases.yaml` | `config/crd/bases/kinda.rocks_databases.yaml` | `8fab2dc83e44246fbaa1e2d4ea6f02ac84346db5326e1a0d7a46280468516d43` |
    | `kinda.rocks_dbinstances.yaml` | `config/crd/bases/kinda.rocks_dbinstances.yaml` | `33ed995cc3d0fa2feed44f906ea0bb3d7bd85c220148a2ded2b13ea782b23749` |
    | `kinda.rocks_dbusers.yaml` | `config/crd/bases/kinda.rocks_dbusers.yaml` | `d9032293cb1382195aee87e0cdd0b886aefeff7a2bb45a2a96000252e23fc4cc` |
    | `webhook-manifests.yaml` | `config/webhook/manifests.yaml` | `5396d15ca44902ed9803220d67e45730d06fe1de0e14e68bd9de13e0524788b2` |
    | `role.yaml` | `config/rbac/role.yaml` | `5d9c66e503e098554e15ff09811c73e714794f2e87393fd3e495cbab0ffae009` |

    The first three are the resource types (CRDs) of `kinda.rocks`, the fourth holds the two webhook registrations, and
    the last is the operator's ClusterRole (published as `manager-role`).
  - The release has no manifest to apply as it is: its `config/` is kustomize input, and Helm is the only complete
    packaging. This repo doesn't run Helm, so the rest is ours, in `templates/`, one file per kind: the namespace, the
    two ServiceAccounts, the two ClusterRoles (the operator's, whose rules come from `role.yaml`, and the one added to
    `admin`) with the operator's binding, the operator's configuration, the Issuer and the Certificate, the webhook's
    Service, and the two Deployments.
  - The chart (`https://github.com/db-operator/charts`, `charts/db-operator`, version 3.17.0) is only the reference for
    the pods' command, flags and environment and for the configuration. It is read, never run. It packages
    db-operator 2.44.0, a release older than ours, so where that mattered the release's own source was read (below).
  - The image is the release's, `ghcr.io/db-operator/db-operator:2.45.1`: one image, two commands, `controller` (the
    operator) and `webhook`. The folder and the image tag move together: `k8s_db_operator_release` in `tasks/main.yaml`.
- **How it is applied:** root, with server-side apply, one object at a time, in this order:
  1. the namespace, the three resource types (waiting until the API serves them), the ServiceAccounts, the
     ClusterRoles and the operator's binding, the operator's configuration;
  2. the Issuer and the Certificate (tried again for up to 30 seconds while cert-manager's own webhook refuses them),
     then wait until the Certificate is Ready: the webhook's pod can't start without its Secret;
  3. the webhook's Service and Deployment (waiting until its pod is ready);
  4. the two webhook registrations, then wait until the API server can call the webhook (next point);
  5. the operator's Deployment, last.
- **The namespace:**
  - `db-operator` carries Pod Security `restricted` and `app.kubernetes.io/managed-by: autobott-k8s`. Both pods meet
    `restricted`: non-root, seccomp `RuntimeDefault`, no privilege escalation, all capabilities dropped. They also run
    with a read-only root filesystem (checked: the chart doesn't ask for it, and both start and run fine).
  - `_helpers/k8s_namespaces` refuses the namespace to every app by name (`k8s_db_operator_namespace`, a default of
    `base/k8s_access`, fixed by this role). The label alone would let an app role take it over, and db-operator's ServiceAccount
    reads and writes the Secrets of every namespace. The autobott account is not bound there.
  - Both pods keep their API token: the image builds its Kubernetes client from it as it starts, the webhook's pod too.
    The webhook's account has no rights, though (see "What the webhook may do").
- **The webhook and its certificate:**
  - The webhook (`db-operator webhook`, port 9443, behind the Service `db-operator-webhook` on 443) fills in and
    checks `Database`, `DbUser` and `DbInstance` objects as the API server receives them. It refuses, for instance, an
    extension name with a quote in it.
  - The API server only calls a webhook over TLS that it trusts. cert-manager makes the certificate: a self-signed
    Issuer (`db-operator-selfsigned`) and a Certificate (`db-operator-webhook`) for the Service's two names, kept in the
    Secret `db-operator-webhook-cert`, which the webhook's pod mounts. cert-manager's cainjector copies the certificate
    into the `caBundle` of every webhook of both registrations (annotation
    `cert-manager.io/inject-ca-from: db-operator/db-operator-webhook`). The role never writes a `caBundle`: it belongs
    to the cainjector, and applying the role doesn't undo it.
  - The cainjector does that a few seconds after the registrations exist, and until then the API server can't call the
    webhook. So the role waits, before it starts the operator, until every webhook of both registrations has its CA (30
    tries, 5 seconds apart). The roles after this one then find a webhook that answers, even in a run that installs
    everything from nothing.
  - The webhook's pod is ready when it listens on 9443 (a TCP probe), so the wait on its Deployment means that the API
    server can reach it. The probe's connections show up in the webhook's log as `TLS handshake error ... EOF`, every
    10 seconds: harmless.
  - Renewal: cert-manager renews the certificate 30 days before it runs out. The cainjector then keeps the old CA in
    the registrations next to the new one, and the webhook reloads the new certificate from the mounted Secret within a
    minute or so. Checked by deleting the Secret (cert-manager issued a new certificate at once, so a re-issue, not a
    renewal): the pod served the new one after about a minute, and database objects were accepted the whole time. That
    the cainjector keeps the old CA next to the new one comes from its documentation and this re-issue, not from a
    renewal: re-check it on a cert-manager upgrade.
- **The rules' scope, spelled out:** the registrations have no `scope` on their rules, the API server fills in `"*"`,
  and without it spelled out the registrations show up as changed in a dry run once the cainjector has put the CA in
  (checked). The role adds it to the copy it applies, through the role `_helpers/k8s_webhooks` (shared with
  `core/certmanager`). The file stays as published.
- **Failure policy `Fail`:** every webhook of both registrations has failure policy `Fail`. With the webhook down (the
  pod not running, or its certificate not trusted), creating or changing a `Database`, `DbUser` or `DbInstance` is
  refused with "failed calling webhook", whoever asks. The databases themselves keep running: the webhook only checks
  changes to the objects. The next run of this role brings the webhook back (checked: after scaling the Deployment to
  0, the dry run was refused, and the role set the replicas back to 1).
- **No conversion webhook for the DbInstance type, so clients must use `kinda.rocks/v1`:**
  - `DbInstance` has two versions, `v1` (the one stored) and `v1beta1`. Upstream's kustomize turns on a conversion
    webhook for it (`config/crd/patches/webhook_in_dbinstances.yaml`), and this role leaves it out: the webhook of
    release 2.45.1 doesn't serve `/convert` (the path answers 404, checked), and its source has no conversion code for
    `DbInstance`. With the block in the type, the API server refuses every `DbInstance`, in either version:
    "conversion webhook for kinda.rocks/v1, Kind=DbInstance failed: the server could not find the requested resource"
    (checked with server dry runs of a `v1` and a `v1beta1` object).
  - So the three types are applied as published, which keeps the default (no conversion). Checked with that: a `v1`
    `DbInstance` is created, changed and applied again server-side with all its fields intact. A `v1beta1` one is not
    usable (the `v1` webhook crashes on it: nil pointer). So whatever creates or reads a `DbInstance` must use
    `kinda.rocks/v1`, with the password from a Secret (`valueFrom.secret`): the `v1` webhook refuses a plain
    `password.value`. `Database` and `DbUser` have one version each and need no conversion.
  - If a later release serves `/convert`, upstream's patch is the block to add back (and the annotation that has the
    cainjector put the CA into the type, like the registrations').
- **What the operator may do:**
  - Its ClusterRole `db-operator` is the one db-operator generated for this release from the rights its code declares
    (`config/rbac/role.yaml`, kept as published in `files/2.45.1/role.yaml`, where it is called `manager-role`, and
    applied under our name): Secrets and ConfigMaps (cluster-wide, because a `Database` is in the app's namespace and
    its Secret is made there), Events, and the three types with their status and finalizers.
  - These are not the chart's rules. The chart's ClusterRole also gives the account create and update on Deployments
    and ReplicaSets in every namespace, and rights on ServiceMonitors, CRDs and CronJobs. The code of release 2.45.1
    uses none of them (checked in its source), and create and update on Deployments cluster-wide would let the
    account run any pod, in `kube-system` too: root on the node. So the account only gets what the code declares.
  - The generated file spells the batch resource `cronjob` (singular), which matches nothing. Nothing in release 2.45.1
    uses that right, backups or not: its only mention of `batch` is the `kubebuilder:rbac` marker that generates the
    line (checked in the source). The file stays as published.
- **What the webhook may do: nothing.** Its ServiceAccount is bound to no role.
  - The chart gives the webhook read and write on the three types (`templates/webhook/cluster_role.yaml`), but the
    webhook of release 2.45.1 doesn't use them: the files under `internal/webhook/` only check the object in the
    request and make no call to the API (checked in the source: no `Get`, `List`, `Create`, `Update`, `Patch` or
    `Delete`, and the only `kubebuilder:rbac` markers are in `internal/controller/`).
  - It is the most exposed pod, and a stolen token with those rights could repoint `DbInstance/postgres` (the entry
    the operator logs in to with its admin login) or delete `Database` objects.
  - It keeps its ServiceAccount and token only because the image builds a Kubernetes client as it starts, and that
    needs the token, not rights. Checked: without any role the pod starts, answers every check and logs no
    "forbidden".
- **What the autobott account gets:**
  - The ClusterRole `db-operator-app-databases` carries the label
    `rbac.authorization.k8s.io/aggregate-to-admin: "true"`, which adds its rules to Kubernetes's `admin` ClusterRole.
    The account has `admin` in every app namespace, so it can now `get`, `list`, `watch`, `create`, `update`, `patch`
    and `delete` `Database` and `DbUser` objects there: that is how an app declares its database.
  - Checked with `kubectl auth can-i` as the account: `yes` for `Database` and `DbUser` in an app namespace; `no` for
    `DbInstance` (the servers are cluster-wide and stay root's), for `Database` in the PostgreSQL's namespace (the
    account isn't bound there), for their `status` and `finalizers`, and for Secrets in `db-operator`.
- **The operator's configuration:** the chart's defaults (`controller.config`) in a ConfigMap that the operator reads
  at start (`DBO_CONFIG`); the Deployment carries a checksum of it, so a change restarts the operator. Release 2.45.1
  reads only two keys from the file, `databaseAwareness` (off unless it says `true`) and `serverVersionTTL` (1h unless
  set), so the chart's `backup` and `monitoring` keys change nothing there. The file has to exist: the operator stops
  without it.
- **Reconciling:**
  - The operator runs with `DBO_CHECK_FOR_CHANGES=true` (2.45.1: `cmd/main.go`, `database_controller.go`, `dbuser_controller.go`):
    a `Database` or `DbUser` is only reconciled when it changed, or when its status is false. Without it the operator
    reconciles on every event and sets the app login's password again each time.
  - That variable is what keeps the loop of the health check (see "Network and TLS" in `core/postgres`) from
    spinning, together with the server taking app logins without TLS. With the check on and the rules as they are, the
    operator reconciled nothing in a minute on the settled VM.
  - `reconcile_interval` reaches the `DbInstance` and `DbUser` controllers as a duration. The `Database` controller
    computes its period as `r.Interval * time.Second` (`database_controller.go:296`), which overflows: a period of
    about 147 years. So a `Database` is not re-checked on the interval, only on a change of it or its Secret, or when
    it is unhealthy.
- **Network:** the operator's pod carries the label `autobott-k8s/postgres-client: "true"`, so that the shared
  PostgreSQL's network rule can let it in by the label (`core/postgres`). The namespace has no network rules of its
  own.
- **Removing it:**
  - `state: absent` is refused while a `Database`, `DbUser` or `DbInstance` exists anywhere in the cluster, and names
    them. Deleting the resource types deletes every object of them, and without the operator their finalizers never
    finish. This role runs before the ones that declare the objects, so remove those first, in an earlier run.
  - Otherwise it deletes everything in the reverse order of the install: the operator, the registrations, the webhook,
    the certificate, the accounts, and last the resource types and the namespace (waiting for those two to be gone).
    cert-manager's objects are only looked for where its types exist. A cluster that never had db-operator finds
    nothing to refuse and nothing to delete.
  - `core/certmanager` can't be removed while this role's Certificate exists, so remove db-operator first.
  - The webhook has to be up as well as the operator: db-operator takes its finalizer off a `Database` with an update
    of the object, and that update goes through the webhook (failure policy `Fail`). With the webhook down, the
    objects, and the namespaces that hold them, stay in `Terminating`. To unstick a `Terminating` namespace: run this
    role (it brings both pods back), then the removal goes on by itself; if an object is still stuck with the webhook
    and the operator up, take its finalizer off by hand (`kubectl patch databases.kinda.rocks -n <ns> <name>
    --type=merge -p '{"metadata":{"finalizers":null}}'`), which leaves the database and the login on the server.
- **Upgrading db-operator:**
  - put the five files of the new release in `files/<new release>/`, unchanged (the paths are in the table above),
    update the sha256 values above, and delete the old folder;
  - point `k8s_db_operator_release` in `tasks/main.yaml` at it: the folder and the image tag move together;
  - read the release notes first, then compare with ours (`templates/`): the new release's `cmd/main.go` (flags and
    environment) and `pkg/config/config.go` (the configuration file), and the chart's templates and `values.yaml` if
    the chart caught up (new flags, new environment). The operator's rights come with `role.yaml`: read what changed in
    it against the old one. The webhook has no rights: check that the new release's `internal/webhook/` still makes no
    call to the API, and that its `kubebuilder:rbac` markers are still only in `internal/controller/`;
  - check the conversion webhook: `curl -sk -X POST https://<the Service's IP>/convert` from the node. Anything but
    404 means the release serves it (see "No conversion webhook");
  - the next run applies it over the old one. Objects the new release no longer has stay in the cluster (no pruning,
    see `roles/base/k8s_access/About.md`): delete them by hand.
- **Dry runs:** on a host where db-operator isn't installed yet, `--check` fails at the install, because the namespace
  and the resource types don't exist in a dry run (TODO.md, "Make the first --check on a fresh host work"). Once it is
  installed, a dry run changes nothing, also right after a fresh install.
- **Footprint** (measured on 2026-11-11, with `DBO_CHECK_FOR_CHANGES` on and the rules as they are): the operator takes
  26Mi and the webhook 56Mi, 1m CPU each; the PostgreSQL pod 6m. Before the change, with the reconcile loop, the operator
  took 345m and the PostgreSQL pod 750m. Both have a 64Mi request and a 256Mi limit
  (`resources`). The operator watches every Secret of the cluster, so its memory grows with their number.
- **Open points** (TODO.md, section "db-operator migration"):
  - "Explore breaking db-operator's dependency on cert-manager": db-operator has no way to make its webhook's
    certificate itself, which is why this role needs cert-manager.
  - "Explore db-operator's cross-tenant login takeover": a `Database` object can name a credentials Secret that already
    exists, which lets one namespace set the password of a login that belongs to another app. To settle before a second
    app, or people with access to single apps, start using db-operator.

Checked on the vagrant VM on 2026-11-04:

- **Install:** `make vagrant-run TAG=role_k8s_certmanager,role_k8s_db_operator` on a cluster with cert-manager only:
  `failed=0`. Both Deployments are `1/1`, the Certificate is Ready, the three resource types exist, and every webhook of
  both registrations has a CA in its `caBundle` (4526 and 6035 characters for the three and four webhooks).
- **A webhook that checks:** a server dry run of a `Database` with `postgres.extensions: ['bad"name']` is refused
  with "extension name is not allowed"; the same without the extension passes (`created (server dry run)`). Server
  dry runs go through the webhooks and store nothing, so no object (and no finalizer) is left behind.
- **The webhook down:** with the Deployment scaled to 0 the valid dry run is refused ("failed calling webhook ... no
  endpoints available"). One run of the role later the replicas are 1 and the dry run passes.
- **A fresh install in one go:** `state: absent` (the types, the namespace and every cluster-wide object are gone),
  removing again (nothing installed, also with `--check`: `changed=0`), then `present`, and a valid dry run right after
  the run: `created (server dry run)`, no webhook or x509 error.
- **Removal refused:** with a `Database` and a `DbInstance` in the cluster, `state: absent` fails and names
  `Database dbo-test/scratch, DbInstance conv-test`. Both were deleted afterwards.
- **An app role pointed at the namespace** (`-e k8s_namespace=db-operator`) is refused at "Fail if the namespace is
  missing or reserved", which names db-operator, before anything changes.
- **Repeat runs:** `--check --diff` of both roles right after the fresh install changes nothing. With the scope left out
  of the registrations the same dry run reports them as changed (only their managed fields differ).
- **The CA wait:** its `until` expression, evaluated on registrations with every CA, one empty CA, one missing key, no
  webhooks and no object, is true only for the first.
- **The operator's rights** (after switching to the release's generated role, on 2.45.1): `kubectl get clusterrole
  db-operator -o yaml` has no Deployments, ReplicaSets, ServiceMonitors or CRDs. After a restart of the operator its
  three controllers started their workers, and its log (74 lines, none at error level) has no "forbidden" or "cannot
  list/watch/get". A scratch `v1` `DbInstance` with its credentials Secret in a scratch namespace was reconciled: the
  operator read the Secret, wrote the status conditions, and only met network errors (the shared PostgreSQL's network
  rule doesn't let it in yet). The scratch objects were deleted afterwards.
- **The webhook without rights:** the cleanup task deleted the first version's ClusterRole and binding, and the
  webhook's account then answered `no` to get, list, update, delete and create on the three types. After a restart the
  pod is `1/1` and still checks everything: a bad extension name in a `Database`, a plain `password.value` in a `v1`
  `DbInstance` and an unsupported access type in a `DbUser` are refused with the webhook's own messages, the valid
  objects pass (`created (server dry run)`), and its log has no "forbidden" or "cannot list/watch/get" and no error.
  A removal and a fresh install give the same.

## Configuration Reference

| Setting (`k8s_db_operator.*`) | Default | Purpose |
|-------------------------------|---------|---------|
| `state` | `present` | `absent` removes db-operator with its resource types and its namespace; refused while a `Database`, `DbUser` or `DbInstance` exists |
| `log_level` | `info` | `debug`, `info`, `warn` or `error`, of the operator and the webhook |
| `reconcile_interval` | `60s` | how often the operator checks every `DbInstance` and `DbUser` again, e.g. `60s`, `5m` or `1h30m`. It does not drive the re-checks of `Database` objects (see "Reconciling") |
| `resources` | 10m / 64Mi, 256Mi limit | of each of the two Deployments |

The namespace (`db-operator`) is `base/k8s_access`'s `k8s_db_operator_namespace`: this role fixes it, don't set it. The
release (`2.45.1`) is the task variable `k8s_db_operator_release` in `tasks/main.yaml`, not a setting.

| File | Purpose |
|------|---------|
| `files/2.45.1/kinda.rocks_databases.yaml`, `…_dbinstances.yaml`, `…_dbusers.yaml` | the three resource types, as published |
| `files/2.45.1/webhook-manifests.yaml` | the two webhook registrations, as published; applied under our names, calling our Service |
| `files/2.45.1/role.yaml` | the operator's rights (a ClusterRole called `manager-role`), as published; applied as `db-operator` |
| `templates/namespace.yaml.j2` | the namespace, Pod Security `restricted` |
| `templates/serviceaccount.yaml.j2` | the operator's and the webhook's ServiceAccounts (the webhook's is bound to no role) |
| `templates/clusterrole.yaml.j2` | the operator's rights (from `role.yaml`), and the rights added to `admin` |
| `templates/clusterrolebinding.yaml.j2` | the operator's binding |
| `templates/configmap.yaml.j2` | the operator's configuration file |
| `templates/issuer.yaml.j2`, `templates/certificate.yaml.j2` | the webhook's certificate, from cert-manager |
| `templates/service.yaml.j2` | the webhook's Service |
| `templates/deployment.yaml.j2` | the webhook and the operator |
