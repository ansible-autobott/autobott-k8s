# cert-manager Role — Architecture & Decisions

## Overview

Installs cert-manager (`quay.io/jetstack/cert-manager-*`), the cluster's certificate manager. Software that needs a TLS
certificate asks for one with a `Certificate` object; cert-manager makes it, keeps it in a Secret, and renews it before
it runs out. The first one to ask is db-operator: its webhook (`roles/core/db_operator`) needs a certificate that the
API server trusts, and cert-manager makes it and hands the API server its CA. cert-manager has a role of its own because
other roles can ask it for certificates later. The role installs cert-manager and nothing more: no issuers, no
certificates, no setting but `state`. Root applies all of it with the admin kubeconfig. Nothing goes on the host.

## Decisions

- **cert-manager, installed by this role:**
  - `files/cert-manager-1.21.3.yaml` is cert-manager's release manifest for v1.21.3
    (`https://github.com/cert-manager/cert-manager/releases/download/v1.21.3/cert-manager.yaml`), kept exactly as
    published. Its sha256 is `c04a51295adda2b1a775146751f973e787190778c7f35180861d9678876e5c74`. It holds the resource
    types (CRDs), the RBAC, the registrations of cert-manager's webhook, and three Deployments in `cert-manager`: the
    controller, the cainjector and the webhook. The file is excluded from lint (`roles/.ansible-lint`).
  - Root applies the manifest's objects in its order, with server-side apply, plus two additions: the labels of the
    namespace (next point) and the scope of the webhook rules (below). The resource types wait until the API serves
    them, the Deployments until they are available. No Helm.
- **The namespace:**
  - `cert-manager` carries Pod Security `restricted` and `app.kubernetes.io/managed-by: autobott-k8s`. The three pods
    meet `restricted`: non-root, seccomp `RuntimeDefault`, no privilege escalation, all capabilities dropped, read-only
    root filesystem. They mount an API token, because cert-manager works against the API.
  - `_helpers/k8s_namespaces` refuses the namespace to every app by name (`k8s_certmanager_namespace`, a default of
    `base/k8s_access`, fixed by the manifest). The label alone would let an app role take it over, and cert-manager's ServiceAccount
    reads and writes the Secrets of every namespace. The autobott account is not bound there.
- **Leader election in `kube-system`:** the controller and the cainjector pick their leader with a Lease in
  `kube-system` (`--leader-election-namespace=kube-system`), so the manifest has two Roles and RoleBindings there. They
  are applied as they are, and are the only namespaced objects outside `cert-manager`. The Leases themselves are made
  by the pods, not by the manifest.
- **The webhook's CA:**
  - cert-manager's webhook checks every cert-manager object. It makes its own CA (the Secret `cert-manager-webhook-ca`),
    and the cainjector copies it into the `caBundle` of both registrations, a few seconds after the webhook starts.
  - Until then the API server can't call the webhook. So the role waits, last, until every webhook of
    `ValidatingWebhookConfiguration/cert-manager-webhook` and `MutatingWebhookConfiguration/cert-manager-webhook` has
    its CA (30 tries, 5 seconds apart). The roles after this one then find a webhook that answers, even in a run that
    installs everything from nothing.
  - Both registrations use failure policy `Fail`: with the webhook down, creating or changing cert-manager's objects is
    refused.
- **The rules' scope, spelled out:**
  - The API server fills in `scope: "*"` on every rule of a webhook registration, and server-side apply replaces a rule
    list as a whole. cert-manager's manifest has no scope, so an applied rule differs from the stored one.
  - The cainjector, which puts the CA into the registrations, applies server-side too. After that, applying the manifest
    as published re-stamped our entry in the registrations' managed fields: the module reported both as changed in the
    next real run, and in every dry run until then. Only that bookkeeping differed, nothing in the registrations.
  - So the role adds `scope: "*"` to every rule that has none, as it installs the manifest (the file stays as
    published). A scope the manifest sets itself is kept. Applying then changes nothing, from the first run on. The
    logic is the role `_helpers/k8s_webhooks`, shared with `core/db_operator`, which does the same for its
    registrations; `state: absent` doesn't run it.
- **What the autobott account gets:** cert-manager's `view` and `edit` roles carry the labels that add them to
  Kubernetes's `view`, `edit` and `admin` roles, and the manifest stays as published. So the autobott account, which is
  admin in the app namespaces, can create and change Certificates, Issuers and CertificateRequests there (checked). It
  gets nothing outside its namespaces: no ClusterIssuers, and nothing in `cert-manager` or `kube-system`.
- **No settings and no limits:** apart from the two additions above, the manifest is applied as published. It sets no
  resource requests or limits and this role adds none; the three pods take about 70Mi together at rest.
- **Removing it:**
  - `state: absent` is refused while a Certificate exists anywhere in the cluster, and names them as
    `<namespace>/<name>`. Deleting cert-manager's resource types deletes every Certificate and Issuer with them. This
    role runs before the ones that ask for certificates, so remove those first, in an earlier run.
  - Otherwise it deletes the manifest's objects in reverse order: the webhooks and the Deployments first, the resource
    types and the namespace last, waiting for those two to be gone. A cluster without the Certificate type finds
    nothing to refuse.
  - The two Leases in `kube-system` stay (the pods made them, and a new install uses them again).
  - It deletes whatever carries the manifest's names: a cert-manager installed some other way is taken over by
    `present`, and deleted by `absent`.
- **Upgrading cert-manager:**
  - put the new release's `cert-manager.yaml` in `files/` as `cert-manager-<version>.yaml`, unchanged;
  - point `k8s_certmanager_manifest` in `tasks/main.yaml` at it, and update the sha256 above;
  - read the release notes first: some upgrades have manual steps;
  - check that it still installs into the namespace `cert-manager`: `k8s_certmanager_namespace` of `base/k8s_access`
    must name the namespace of the manifest;
  - the next run applies it over the old one. Objects that the new release no longer has stay in the cluster (no
    pruning, see `roles/base/k8s_access/About.md`): delete them by hand.
- **Dry runs:** on a host where cert-manager isn't installed yet, `--check` fails at the install, because the namespace
  doesn't exist in a dry run (TODO.md, "Make the first --check on a fresh host work"). Once it is installed, a dry run
  changes nothing.

Checked on the vagrant VM on 2026-11-04:

- **Install:** on a cluster without cert-manager, `make vagrant-run TAG=role_k8s_certmanager` applied the manifest's 47
  objects in about 2 minutes. The three Deployments are `1/1`, and the namespace carries both labels
  (`pod-security.kubernetes.io/enforce: restricted`, `app.kubernetes.io/managed-by: autobott-k8s`).
- **Issuing:** a self-signed Issuer and a Certificate in a scratch namespace: the Certificate is Ready within a second,
  with its Secret.
- **Removal refused:** `--check` with `state: absent`, while that Certificate existed, fails at the Certificate check
  and names `cm-test/test`.
- **Removal:** `state: absent` for real deletes the resource types, the namespace and every cluster-wide object. Only
  the two Leases in `kube-system` are left. Removing again when nothing is installed, also with `--check`, finds
  nothing and changes nothing.
- **A fresh install in one go:** `present` right after the removal, and an Issuer and a Certificate created
  immediately: Ready, with no "failed calling webhook".
- **The CA wait:** with the cainjector stopped and the CA taken out of the registrations, the wait task retries and then
  fails. With the cainjector started again during the wait, it passes as soon as the CA is back.
- **An app role pointed at the namespace** (`-e k8s_namespace=cert-manager`) is refused at "Fail if the namespace is
  missing or reserved", which names cert-manager, before anything changes.
- **The autobott account:** `yes` for creating Certificates, Issuers and CertificateRequests in `zitadel`; `no` for
  ClusterIssuers, for Secrets in `cert-manager` and for Leases in `kube-system`.
- **Repeat runs:** `--check --diff` right after a fresh install, a second run, and `--check --diff` again all change
  nothing.
- **The rules' scope:** without it, the dry run right after an install reported the two registrations as changed, and
  so did the next real run (only their managed fields differed). On scratch copies of both registrations the published
  rules were re-stamped and the rules with the scope were not.
- **Footprint:** controller 28Mi, cainjector 26Mi, webhook 15Mi, 1m CPU each.

## Configuration Reference

| Setting (`k8s_certmanager.*`) | Default | Purpose |
|-------------------------------|---------|---------|
| `state` | `present` | `absent` deletes cert-manager with its resource types and its namespace; refused while a Certificate exists |

The namespace (`cert-manager`) is `base/k8s_access`'s `k8s_certmanager_namespace`: the manifest fixes it, don't set it. The
manifest's file name is the task variable `k8s_certmanager_manifest` in `tasks/main.yaml`, not a setting.

| File | Purpose |
|------|---------|
| `files/cert-manager-1.21.3.yaml` | cert-manager's release manifest, as published |
