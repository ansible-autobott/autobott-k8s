# K8s Namespaces Role — Architecture & Decisions

## Overview

Every app role imports this role before it deploys (`import_role: name: k8s_namespaces`, see the usage in the
header of `tasks/main.yaml`; `ansible.cfg` puts `roles/_helpers` on the role path). It does the root side of
deploying one app, with the admin login (`k8s_admin_access`):
- creates the app's namespace, and only its own (see "What keeps the account from being root");
- lets the `autobott` account work in it, and mints a short-lived token of that account;
- turns the app's host directories into local PersistentVolumes reserved for its claims (`tasks/volumes.yaml`);
- or, with `k8s_namespaces_state: absent`, deletes the namespace and those PersistentVolumes.

It is not in the play's role list. The settings and logins it reads (`k8s_config`, `k8s_admin_access`, and the token
that becomes `k8s_deploy_access`) are defaults of `base/k8s_access`, the first role of the play, which also creates
the `autobott` account (`roles/base/k8s_access/About.md`). Its own defaults are only its inputs, set per app in the
vars of the import:

| Input | Default | |
|-------|---------|---|
| `k8s_namespaces_name` | (required) | the app's namespace |
| `k8s_namespaces_pod_security` | `baseline` | or `restricted`; `privileged` is refused |
| `k8s_namespaces_state` | `present` | `absent` deletes the namespace with everything in it |
| `k8s_namespaces_volumes` | `[]` | host directories, see "Host directories" below |
| `k8s_namespaces_deployer` | `true` | `false` for a namespace the account must never work in |

## App deployment: the `autobott` account

Ansible never deploys apps with the admin kubeconfig:

- **Root builds the room and hands out a key** (`tasks/main.yaml`, `k8s_admin_access`):
  - creates the app's namespace, with the label `app.kubernetes.io/managed-by: autobott-k8s` and the Pod Security
    level from `k8s_namespaces_pod_security`;
  - binds the `autobott` account to the ClusterRole `admin` in that namespace only;
  - turns off the API token of the namespace's `default` ServiceAccount;
  - mints a 1h token of the account, kept in memory only.
- **The account works inside the room:** the app role switches to the deploy user and applies its manifests with the
  token (`k8s_deploy_access`, see the usage in the header of `tasks/main.yaml`), checking the API server with the CA
  copy.
- **Removing an app:** `k8s_namespaces_state: absent` makes root delete the namespace with everything in it (the
  account cannot delete namespaces). App roles expose it as `k8s_<name>.state: absent`. Turning `run_role_k8s_<name>`
  off only stops managing the app, like in autobott.
- **A namespace without the account:** with `k8s_namespaces_deployer: false` root doesn't bind the account to the
  namespace and mints no token; the role applies its manifests with `k8s_admin_access` itself. Only the shared
  PostgreSQL uses it (see "Shared PostgreSQL" in `roles/base/k8s_access/About.md`).
- **Only the token:** `web-base/vhosts` deploys into namespaces it doesn't create, so it imports this role with
  `tasks_from: token` and gets only the 1h token of the account (`tasks/token.yaml`). It only works in a namespace
  where this role bound the account (it looks for the RoleBinding first), so never in one with
  `k8s_namespaces_deployer: false` or in the namespaces refused by name.

What keeps the account from being root on the node (namespace admin alone would be):

1. Only per-namespace RoleBindings, never a cluster-wide one. It cannot create or relabel namespaces, so it cannot
   switch one to `privileged`.
2. Only namespaces of its own: this role refuses `default`, `kube-*` and the account's namespace by name, and any
   other existing namespace without its `managed-by` label (the cluster's own namespaces, or another tool's), without
   having to know their names. With `absent`, root only deletes namespaces that autobott-k8s created.
3. App namespaces enforce Pod Security `baseline` (or `restricted`): no privileged pods, `hostPath` volumes, host
   network/PID. This role refuses `privileged`.
4. Nothing in reach that runs as cluster admin: k3s's helm-controller installs `HelmChart` resources with full admin,
   and the `admin` ClusterRole doesn't include `helm.cattle.io`. This role checks that (`kubectl auth can-i`) before
   it hands out a token. Charts go through the `kubernetes.core.helm` modules as the deploy user instead.
5. Host data (e.g. media on ZFS) goes through PersistentVolumes created by root; the app only claims them (see "Host
   directories" below).
6. Pods in app namespaces get no API token unless they ask for one: `automountServiceAccountToken: false` on the
   namespace's `default` ServiceAccount.
7. Never in the shared PostgreSQL's namespace: admin there could exec into PostgreSQL and read every app's data.
   That role passes `k8s_namespaces_deployer: false`: this role then marks the namespace (label
   `autobott-k8s/deployer=refused`) and refuses a marked namespace to every role that wants the account. It also
   refuses the mark on a namespace the account already works in (an app's). No setting names the namespace: the mark
   travels with it. Nor in CloudNativePG's operator namespace
   (`cnpg-system`), refused by name: the operator's ServiceAccount reaches every namespace's Secrets and pods. The same
   goes for `cert-manager` and `db-operator`, also refused by name: the ServiceAccounts of both read and write the
   Secrets of every namespace.
   CloudNativePG's resource types aren't in the `admin` ClusterRole either: its manifest adds none of them to it.
   The two newer pieces do add rights to `admin`, on purpose, and only inside the app namespaces:
   - cert-manager's own roles aggregate into `admin` and `edit`, so the account may create and change Certificates,
     Issuers and CertificateRequests there, but no ClusterIssuers;
   - db-operator's ClusterRole `db-operator-app-databases` adds `databases` and `dbusers`, so an app can declare its
     database (see "Shared PostgreSQL" in `roles/base/k8s_access/About.md`); the servers (`DbInstance`) stay root's.

Why it is built this way:

- The token goes in `module_defaults`, not `environment:`: Ansible puts environment variables on the `sudo … sh -c`
  command line, readable by any local user with `ps`. `kubernetes.core` marks `api_key` as `no_log`, and the mint
  task is `no_log`.
- No kubeconfig file for the deploy user, so no token is kept on disk (but see "Limits" in
  `roles/base/k8s_access/About.md`: a module file holds it while a task runs).
- A fresh token per app role, so a long playbook run never hits an expired one.
- Revoke: delete the ServiceAccount (all its tokens stop working); otherwise they expire after 1h.

Checked on the vagrant VM on 2026-10-18, when autobott's k3s role still set the account up (same model; the account
was then named `autobott-deployer`, the deploy user `kubeops`):

- The deployer token lives 1h (`exp - iat = 3600`) and stays out of the Ansible output (below `-vvv`, see Limits).
- `kubectl auth can-i … --as=system:serviceaccount:autobott-system:autobott-deployer`:
  - `--list -n <app>`: the namespace `admin` set, including `serviceaccounts/token` inside the namespace;
  - `no` for `create helmcharts.helm.cattle.io -n <app>`, tokens in `autobott-system`, anything in `kube-system`,
    `patch namespaces` and `create clusterrolebindings`.
- Refused when tried with a real deployer token: creating a namespace, relabelling the app's namespace to
  `privileged`, a `HelmChart`, a pod mounting `hostPath: /`, a privileged `hostPID` pod, a RoleBinding to
  `cluster-admin`, reading `kube-system` Secrets.
- `kubeops` is locked, `nologin`, no sudo.

Checked on the vagrant VM on 2026-10-24, when the k8s role took the account over from autobott's k3s role:

- The first run only changed the account namespace's `managed-by` label, `kubeops`'s description and the new CA copy
  (the same certificate as k3s's own copy, which the k3s role then deleted); the following full runs changed nothing.
- The account's rights are unchanged (`yes` for deployments in an app namespace; `no` for HelmCharts, namespaces,
  `kube-system` Secrets, tokens in `autobott-system`).
- A dry run of an app pointed at an existing namespace without the `managed-by` label fails with the label message.

Checked on the vagrant VM on 2026-11-03, when autobott's k3s role took the deploy user (now `kubeans`) and the CA copy
back, and the account was renamed `autobott`:

- **First full run** (autobott's k3s role had run first), changed 14 things, all from the rename:
  - the new account, and its binding in each of the 10 app namespaces;
  - the removal of `autobott-deployer` and its bindings;
  - the index page's text.
- **Repeat runs:** a second run and `--check --diff` changed nothing.
- **Bindings:** the account is bound in the app namespaces only, not in `postgres` or `cnpg-system`.
- **Rights:**
  - `yes` for deployments and RoleBindings in an app namespace;
  - `no` for HelmCharts, `kube-system`, `cnpg-system` and `postgres` Secrets, exec into `postgres`, CloudNativePG
    Clusters, namespaces and PVs;
  - `autobott-deployer` gets `no` everywhere.
- **The apps answer:** the index `200`, Zitadel's OIDC discovery `200`, Authelia's portal `200`, and a protected app
  redirects to it.
- **A missing deploy user** (`k8s.deploy_user: nosuchuser`) stops the run at the new check with its message, before
  any change.
- **Zitadel's key** is generated on the machine that runs Ansible, also from inside a block that switches to `kubeans`.
- **No token in the output** of the three runs.

**Planned (not implemented): people.** autobott's k3s role will let people log in to the API (its About.md,
"Planned (not implemented): API access for people"). Which person may work in which app namespace is this repo's
part: root would bind them to `edit` in those namespaces, given as plain RBAC subjects in the inventory, the way it
binds the `autobott` account.

## Host directories: local PersistentVolumes

Apps whose data stays on the host (media libraries, downloads, app state on ZFS) mount it through `local`
PersistentVolumes that root sets up: `tasks/volumes.yaml`, imported by `tasks/main.yaml` with the input
`k8s_namespaces_volumes` (fields in the header of `tasks/main.yaml`). Creating these directories is the one change
autobott-k8s makes on the host ("Only the API" in `roles/base/k8s_access/About.md`).

- **Root creates them:** the `autobott` account cannot create PersistentVolumes (they are cluster-wide), and Pod
  Security (`baseline` and `restricted`) forbids `hostPath` volumes in app pods. A `local` PV lets a pod mount a host
  directory that root chose, and only that one.
- **Pre-bound to one claim:** each volume becomes a PV named `<namespace>-<name>`, whose `claimRef` names the claim
  `<name>` of the app's namespace. The app role creates that claim with `volumeName: <namespace>-<name>` and
  `storageClassName: ""`. A claim with the same name in another namespace doesn't match the `claimRef` and stays
  `Pending`: an app only gets the directories root reserved for its namespace.
- **A shared directory gets one PV per namespace:** a PV binds a single claim, so a directory that several namespaces
  use (downloads: the *arrs and transmission; media: the *arrs, jellyfin, ...) has a PV in each of them, all pointing
  at it.
- **Node:** every PV has a `nodeAffinity` on the node that holds the directories, so the app's pods run there:
  `k8s.storage_node`, or the cluster's only node when it is empty. On a cluster with several nodes it must be set.
- **State directories and shared directories:**
  - a volume with `owner` is a state directory (app config, databases): root creates it and its `subdirs` with that
    owner, group and mode (default `0750`), and keeps them so;
  - a volume without `owner` is shared data: it must already exist, and root never changes it. A missing one fails
    the run, naming the volume and the path, instead of leaving the pod stuck in `ContainerCreating`;
  - a volume with `owner` and `create: true` is shared data that root creates when it is missing (the app roles'
    `create: true`: `uid:gid`, mode `2770`). An existing one is never changed, so two namespaces can declare it
    with different users;
  - a state directory belongs to one volume of one namespace. The run fails if another volume, or a PV of another
    namespace, already uses it (e.g. after renaming a role's namespace): two apps on one SQLite database corrupt it.
- **Lifecycle** (PVs use `Retain`: deleting a PV or a claim never deletes host data):
  - the PVs of the namespace that the role no longer lists are deleted; a bound one goes once the app's claim is
    gone;
  - a `Released` PV (its claim was deleted: app removed, claim deleted by hand) still carries the old claim's uid,
    so no claim can bind it. The role deletes it and creates it again: a new claim binds it and finds the old data;
  - a PV's path can't change (its volume source is immutable): the run fails and says how to recover, by removing
    the app (`state: absent`) and deploying it again, or by deleting its claim and the PV by hand;
  - `k8s_namespaces_state: absent` deletes the namespace, then its PVs. Host directories are never touched.
- **No `fsGroup`:** the kubelet would chown every file of the volume to it, whole media libraries included. Pods run
  as the uid/gid that owns the directories instead (`runAsUser`/`runAsGroup`), and apps share files the Unix way:
  a common group, setgid directories, a umask that keeps files group-writable.

## Configuration Reference

| File | Purpose |
|------|---------|
| `defaults/main.yaml` | The inputs, set per app in the vars of the import |
| `tasks/main.yaml` | The app's namespace (only its own), the account's access to it, a 1h token of the account; or deletes the namespace |
| `tasks/token.yaml` | Imported by `tasks/main.yaml`, and alone by `web-base/vhosts`: the 1h token of the account |
| `tasks/volumes.yaml` | Imported by `tasks/main.yaml`: the app's host directories as local PVs reserved for its claims |
