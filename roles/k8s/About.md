# K8s Role — Architecture & Decisions

## Overview

autobott-k8s deploys apps to a Kubernetes cluster that already runs on the host; it never installs Kubernetes or
anything else on the host. The `k8s` role is the contract with that cluster: it checks the cluster
(`tasks/main.yaml`) and, for every app role, prepares the app's namespace and hands out a short-lived deployer token
(`tasks/namespace.yaml`). Its defaults match what the autobott k3s role sets up (`../autobott/roles/k3s/About.md`).

## Same inventory as autobott

- The playbook runs with the inventory autobott runs with: same hosts, same connection settings (`ansible_user`,
  `ansible_become_pass` from the sops secrets), same sops key (`<inventory-dir>/sops_key`, `ansible.cfg` enables the
  same `community.sops` vars plugin).
- Ansible connects to the host over SSH, like autobott, and talks to the cluster API from the host itself
  (`https://127.0.0.1:6443`): the API is not reachable from outside (the k3s role firewalls it).
- The play targets `all` without gathering facts. A host is only contacted when a role is enabled on it:
  `run_role_k8s` defaults to autobott's `run_role_k3s`, and every app role defaults to off.
- **Every variable starts with `k8s_`.** autobott's roles read `run_role_<name>` and `<name>` from the same
  `host_vars`: an app role here named `homepage` with `run_role_homepage: true` would also switch on autobott's
  bare-OS homepage on that host. So app roles use `run_role_k8s_<name>`, `k8s_<name>`, `k8s_<name>_defaults`, and
  the tag `role_k8s_<name>`.

## What the cluster must provide

| Piece | Default (`k8s.*`) | Set up by the autobott k3s role |
|-------|-------------------|---------------------------------|
| Admin kubeconfig, root-only | `admin_kubeconfig: /etc/rancher/k3s/k3s.yaml` | yes |
| kubectl on the host | `kubectl: /usr/local/bin/kubectl` | yes (k3s symlink) |
| API server, reached from the host | `api_host: https://127.0.0.1:6443` | yes |
| Public copy of the server CA | `ca_cert: /etc/rancher/k3s/server-ca.crt` | yes |
| Unprivileged deploy user | `deploy_user: kubeops` | yes |
| Robot account | `deployer: autobott-system/autobott-deployer` | yes |
| Ingress controller | `ingress: traefik` (pods `app.kubernetes.io/name: traefik` in `kube-system`) | k3s default |

The host also needs `python3-kubernetes` (the `kubernetes.core` modules) and `acl` (Ansible switching from its login
user to `kubeops`); the k3s role installs both. `tasks/main.yaml` fails early, with a message, when the kubeconfig,
the CA, the deploy user or the robot account is missing. For a cluster autobott doesn't install, set
`run_role_k8s: true` and point the `k8s` settings at its equivalents.

## App deployment: the deployer robot account

Same model as the k3s role ("App deployment" in its About.md); this role holds the per-app half of it:

- **Root builds the room and hands out a key** (`tasks/namespace.yaml`, admin kubeconfig): creates the app's
  namespace (label `app.kubernetes.io/managed-by: autobott-k8s`, Pod Security level from
  `k8s_namespace_pod_security`), binds the robot to the ClusterRole `admin` in that namespace only, turns off the API
  token of the namespace's `default` ServiceAccount, and mints a 1h token for the robot, kept in memory only.
- **The robot works inside the room:** the app role switches to `kubeops` and applies its manifests with the token
  (`module_defaults`, see the usage in the `namespace.yaml` header).
- `namespace.yaml` refuses `privileged` and the system namespaces (`default`, `kube-*`, `autobott-system`,
  `autobott-users`), where namespace admin would mean root on the node or cluster admin.
- **Removing an app:** `k8s_namespace_state: absent` makes root delete the namespace with everything in it (the robot
  cannot delete namespaces). App roles expose it as `k8s_<name>.state: absent`. Turning `run_role_k8s_<name>` off
  only stops managing the app, like in autobott.

## App manifests

- Kubernetes manifests are Jinja templates in the app role's `templates/`, without `namespace:` (the task sets it).
- They are rendered with the template lookup and applied one resource per loop item, so the output shows which
  resource changed, and `--check --diff` is a dry run that shows the diffs
  (`make vagrant-run EXTRA_ARGS="--check --diff"`). The module's own `template:` option is not used: in
  kubernetes.core 6.5 and 6.6 it triggers an ansible-core 2.23 deprecation warning.
- Server-side apply with the field manager `autobott-k8s` and `force_conflicts`: fields removed from a template are
  removed from the cluster, and changes made by hand are taken back.
- **No pruning:** a resource removed from a template stays in the cluster. Delete it by hand, or remove the app
  (`state: absent`) and deploy it again.

## Limits

- **`-vvv` prints the deployer token.** kubernetes.core's action plugin copies the raw task arguments, `api_key`
  included, into the task result, and the default callback shows that from `-vvv` on (`make run-verbose`,
  `make vagrant-run-verbose`). Below `-vvv` it is dropped. The token expires after 1h.
- A deployer token is admin in every namespace bound to the robot, not only in the app it was minted for.
- The Ansible user can still sudo to root: this protects against buggy roles, not against a compromised Ansible
  controller.

## Configuration Reference

| File | Purpose |
|------|---------|
| `defaults/main.yaml` | Cluster settings (`k8s`), `autobott_k8s_version`, inputs of `namespace.yaml` |
| `tasks/main.yaml` | Cluster checks, first role of the play |
| `tasks/namespace.yaml` | Shared by app roles: namespace, robot access to it, 1h deployer token; or deletes the namespace |
