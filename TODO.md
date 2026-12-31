<!-- todo:guide — managed by todo; this block is rewritten on save. Docs: https://github.com/candy-tools/todo
This file is a todo list managed by "todo", a terminal TODO app:
https://github.com/candy-tools/todo

todo watches this file and reloads it automatically when it changes on disk, so
you — human or agent — can edit it directly in any editor. Keep to this format
so todo can parse what you write:

  # Heading           Headings ("#" to "######") are categories; they nest by
                      heading level.
  - [ ] Open task     A "- [ ]" line is an open task; "- [x]" marks it done.
  - [/] In progress   "- [/]" flags a task in progress, "- [>]" defers it.
  - [x] Done task     Tasks must live under a category heading.
    - [ ] Subtask     Indent by two spaces to nest a subtask under a task.
    Description text  An indented, non-checkbox line is the task's description.

Notes for editors:
- Text above the first heading (this block included) is preserved on save.
- todo rewrites the file into the canonical form above on every change, so any
  other free-form markdown placed between items is not kept.

Prefer the CLI over editing by hand: it writes this file in the exact format
above. `todo add`, `todo done|progress|defer|reopen`, `todo edit`, `todo rm`
and `todo list --json` cover the common actions — run `todo --help`.
-->

# cluster acces

- [ ] i dont like the ans -> kube ops jump
  ideally the autbot role would provision the kubebot user, that has no root only the capability to mint a token
- [ ] modify the k8s roles to allow direct cluster access as well
  - name: Deploy with the deployer token
    delegate_to: "{{ k8s_deploy_on }}"
    become: "{{ k8s_deploy_become }}"
    become_user: "{{ k8s_config.deploy_user }}"
    module_defaults:
      group/kubernetes.core.k8s: "{{ k8s_deploy_auth }}"
    block:
      - name: Apply the sample content manifests
        ...unchanged...
- [ ] note
   OK, lets set a step back;
    at the moment the /home/bott/datos/edit/programacion/autobott/autobott-k8s/roles/k8s does too much,
    in /home/bott/datos/edit/programacion/autobott/autobott-k8s there should be only interaction with K8s and the k8s role should only be concerned with
    the basics on how to access the k8s api.

    in that sense can you modify the k3s role in /home/bott/datos/edit/programacion/autobott/autobott/roles/k8s/k3s to do all the user provisioning etc
    (call the user kubeans)

    and the /home/bott/datos/edit/programacion/autobott/autobott-k8s/roles/k8s is only responsible to hold and manage the configuration on how to get
    access to the relevant data

    keep in mind that i want the k8s to be used on a managed k8s in the future.

    start by writing a plan
- [ ] get rid of the fact that neroll is shared across all other roles
- [ ] samplecontent: show how an app uses a volume
  Since 2026-12-29 samplecontent makes its own namespace and route (k8s_namespace, k8s_route). Left: give it a volume (not really needed, but it shows how an app uses one), through k8s_volumes.
- [ ] Harden the ans user against a stolen SSH key
  ans logs in with the SSH key and becomes root with the sudo password, which autobott always asks for (../autobott/roles/base/enroll, templates/sudoer_ans.j2: timestamp_timeout=0, NOPASSWD off). Two secrets, not two factors: both live on the controller (the key, and the password in the sops secrets next to their age key), so they only protect against the key leaking on its own. Even then the key can plant a trap: ans owns its login files (checked on the VM: /home/ans, .bashrc, .profile, .ssh, .ssh/authorized_keys), and Debian's bash reads ~/.bashrc even for Ansible's non-interactive SSH commands. A fake sudo first in PATH, a wrapper in .bashrc, or a forced command on the key in authorized_keys then catches the password on the next Ansible run or interactive sudo, and the attacker comes back as root. The fixes belong in autobott (enroll role, sshd settings), not in this repo. For the kubebot idea above: keep the jump from ans to it behind the sudo password too, or the key alone would mint tokens.
  - [ ] Lock ans's login files
    Root-owned and immutable (chattr +i): ans owns its home folder, so it could otherwise rename and replace them. Cover the ones that don't exist yet too (bash reads the first of .bash_profile, .bash_login and .profile), or make the home folder itself root-owned while keeping Ansible's ~/.ansible/tmp writable. Or move the keys out of the home: sshd's AuthorizedKeysFile /etc/ssh/authorized_keys/%u (root-owned), with PermitUserRC no and PermitUserEnvironment no.
  - [ ] Or get alerted when they change
    File integrity monitoring (AIDE, or auditd watches) on ans's home and /etc/sudoers.d. Cheaper than locking, but it only tells after the fact.
  - [ ] Put the SSH key on a hardware security key
    A FIDO2 key (ed25519-sk) can't be copied, so the key leaking on its own mostly stops being a scenario. Each new SSH connection asks for a touch unless the key is set up with no-touch-required; Ansible's ControlPersist reuses one connection per host during a run.
  - [ ] Call sudo by its full path
    ansible_become_exe: /usr/bin/sudo in the inventory. It only stops the fake sudo in PATH: a changed .bashrc or a forced command in authorized_keys can still wrap the whole session, so not enough on its own.

# Land feat/servarr-k8s

- [ ] Decide how to land the branch: PR, merge or keep
  The servarr migration plus the Authelia SSO work, 30 commits ahead of main, nothing pushed. A PR to main also carries the project base import (5f5825e): main only has its first commit. superpowers:finishing-a-development-branch walks through the options.
- [ ] Decide on a release: bump autobott_k8s_version before the PR
  Still v0.1.0 (group_vars/all/k8s.yaml), no tags yet. AGENTS.md wants the bump in the reviewed PR diff, then make tag after the merge. Inventory format changes the release notes must list: 2026-11-14: run_role_k8s → run_role_k8s_enroll, run_role_k8s_vhosts/k8s_vhosts.entries → run_role_k8s_provision/k8s_provision.services. 2026-12-28: run_role_k8s_enroll is gone (no cluster switch any more); new run_role_k8s_cnpg, needed wherever run_role_k8s_postgres is on; k8s.deploy_user, k8s.ca_cert, k8s.api_host, k8s.kubectl, k8s.deployer and k8s_provision.authelia.port are gone; new k8s_authelia.middleware (default forwardauth). 2026-11-16: every app role has its own k8s_<app>.namespace (default: the role's name), to set wherever its service uses another namespace; a service with state: absent needs its role off. 2026-12-29: run_role_k8s_provision and k8s_provision are gone: each service's namespace, hosts, sso (was authelia), Pod Security level and state move into its app's own settings (routes; servarr: apps.<app>.route; zitadel: route, its host setting is now route.host; authelia: route, its hosts still from authelia_url); new k8s_<app>.state and pod_security on every app role; k8s_authelia.middleware moves to k8s.sso.traefik; new k8s.postgres, k8s.tls and k8s.cnpg; new k8s_certmanager.issuer (selfsigned or letsencrypt, with letsencrypt.* and secrets.cloudflare_api_token); routes get TLS by default (tls: host; servarr's tls_wildcard). 2026-12-30: k8s_certmanager.issuer and k8s_certmanager.letsencrypt.server are gone (the role fails while they are set): the role makes the ClusterIssuers selfsigned, and with letsencrypt.email letsencrypt-staging and letsencrypt-production; k8s.tls.issuer picks the one the routes use (default selfsigned, was autobott-k8s); the old issuer autobott-k8s and its token Secret are deleted by the role, its account key autobott-k8s-account-key stays (delete by hand). 2026-12-30: database names lose the namespace prefix (k8s_postgres_names and k8s_mariadb_names are the login, database and Secret names as given; the check refuses a name another namespace holds); Zitadel starts on a new empty zitadel database, the old zitadel-zitadel stays in the server to delete by hand (no migration).

# Parked one-liners

- [ ] Write \\Z instead of \Z in the Jinja regex literals
  The helpers k8s_route (the name, host, path and wildcard checks of a route), k8s_postgres and k8s_namespace (their input checks), roles/core/certmanager/tasks/main.yaml:36 (the issuer's name) and roles/foundation/authelia/tasks/main.yaml:103 (salts). Works today; a stricter future Python or Jinja would make the checks refuse valid input (fails closed).

# Servarr

- [ ] Create servarr landing page behaind authelia

# Can wait

## Cluster checks and conventions

- [x] Merge k8s_config in one place
  Done 2026-12-28: k8s_config lives only in group_vars/all/k8s.yaml next to the playbook; the "Set merged k8s configuration" set_facts are gone.
- [ ] Use \Z in the other $-anchored asserts
  $ also matches before a trailing newline: the umask checks of servarr, transmission and jellyfin, transmission's cleanup name and days, the volume names (roles/foundation/_helpers/k8s_volumes/tasks/main.yaml:47). The sso_except_paths regex of k8s_route also accepts // and /./ (harmless: the API server rejects them, or Traefik's path cleaning means they never match).
- [x] Skip the required-setting asserts when the app's service is absent
  Done 2026-12-29: every app role has its own state, and checks its other settings only on present.
- [x] Apply the NetworkPolicy first in the roles without SSO
  Done 2026-12-29: every app role applies its NetworkPolicy first, before its Services, its routes and its workload.
- [ ] Make the first --check on a fresh host work
  Pre-existing, every role: the dry runs are server-side and reject objects in a namespace that doesn't exist yet (every app role's first enablement, since each makes its own namespace), and shared directories that another role would create fail the check. The route helper's checks also fail in a dry run of the first deploy of the sign-on (no Middleware yet) and of cert-manager (no ClusterIssuer yet).
- [ ] Restart the pods when a Secret changes
  Only authelia, samplecontent and zitadel have a checksum annotation. Transmission needs a manual restart, and until then transmission's cleanup silently finds nothing to clean.
- [ ] Keep app namespaces from publishing host ports
  From the k3s review in autobott (its TODO [5]): an app template can create NodePort and LoadBalancer Services, which ServiceLB and kube-proxy publish on the node before UFW sees the traffic. Since 2026-12-28 every role deploys as root, so nothing in the cluster stops it. A ResourceQuota per app namespace with services.loadbalancers: "0" and services.nodeports: "0" (the namespace helper, roles/foundation/_helpers/k8s_namespace) still catches it by mistake. The other half (spec.externalIPs, the DenyServiceExternalIPs admission plugin) belongs to the k3s role.
- [ ] Drop the one-time cleanups of the access split
  In the release after next: in autobott's k3s role the two tasks that remove kubeops and /etc/autobott-k8s.
- [ ] autobott's k3s role: drop what only the deploy token needed
  Since 2026-12-28 autobott-k8s deploys as root with the admin kubeconfig: the deploy user kubeans, the CA copy (/etc/rancher/k3s/server-ca.crt) and the acl package are unused. Remove them in ../autobott roles/k8s/k3s (and its About.md, "Handoff to deploy tools").
- [ ] Switch k3s from Calico back to flannel (autobott's k3s role)
  Saves about 200 MB (calico-node + calico-kube-controllers) on the single node. k3s's built-in flannel plus its network-policy enforcer applies the standard NetworkPolicies all our roles use, namespace isolation included; we use no Calico-only feature. Change lives in ../autobott roles/k8s/k3s: drop calico.yaml.j2 and calico-kubernetes-services-endpoint.yaml and their tasks, remove flannel-backend: none and disable-network-policy: true from config.yaml.j2, update About.md and defaults. Catch: Calico accepts pod -> host traffic (e.g. the API) before UFW sees it (FELIX_DEFAULTENDPOINTTOHOSTACTION=ACCEPT); with flannel UFW may reject it, so test and add an allow rule if needed; the BGP port 179 note goes. Needs a fresh cluster (no in-place switch): on the VM, destroy + reprovision (could double as the from-scratch test); neptuno needs a documented manual switch or a rebuild, Andrés' call. Decide the autobott branch first (it is on main).

## Authelia

- [ ] Refuse a rule whose domain list holds an empty string
  domain: [""] passes the policy assert (roles/foundation/authelia/tasks/main.yaml:120), which only checks that the domain as a whole isn't empty.

## Servarr apps

- [ ] Transmission: refuse the role's own keys in settings
  settings is merged after the role's keys (templates/deployment.yaml.j2:16-19), so it can override rpc-authentication-required, rpc-username or download-dir; with sso: false that can leave the RPC without a login.
- [ ] Transmission: pin rpc-host-whitelist
  The role relies on the image's default. A changed default fails closed, and Host-based routing rules out DNS rebinding.
- [ ] Transmission cleanup: stop hiding RPC errors
  files/transmission-cleanup.sh:31: the || true turns a failed RPC call (e.g. a wrong password) into nothing to clean. Pre-existing, from autobott's script.
- [ ] whisparr config-xml init script: handle self-closing and multi-line elements
  Its sed only rewrites <Key>value</Key> on one line (roles/services/servarr/templates/deployment.yaml.j2:36-50). Whisparr never writes the other forms, only a hand-edited config.xml has them, and the app stays behind Authelia either way.
- [ ] The *arrs can't hardlink between the downloads and media claims
  Separate mounts. It doesn't matter on athena, where they're on different pools.
- [ ] Jellyfin: a migrated config with a non-default port won't match the fixed port
  containerPort 8096.

## Shared PostgreSQL

- [ ] Backup and restore strategy for the shared PostgreSQL
  Nothing backs it up yet (roles/foundation/postgres/About.md; design D4 in docs/superpowers/specs/2026-11-02-shared-postgres-design.md), and a copy of a running PostgreSQL's data folder may not restore. Options: CNPG's backups to S3-style storage (Barman Cloud plugin), or a nightly dump into a host folder that goback picks up. The restore must also cover autobott's k3s-reset.sh, a reinstalled host with the data disks kept, and deploying the shared PostgreSQL again after state: absent: CNPG can't adopt an existing data folder (a new cluster moves data_dir/pgdata aside and starts empty, checked on the VM), so the role refuses to deploy while data_dir/pgdata exists without its cluster. The Postgres apps then stay down with their data intact, and the run stops at the shared server's role (turn it and its apps off to bring the other apps back). Recovery by hand until then, outlined in the role's About.md: move pgdata away, deploy the server alone, load the old databases from a temporary PostgreSQL on the moved folder (pg_dumpall), then deploy the apps. Ignored for now (2026-11-03).
- [ ] Shared PostgreSQL: a connection limit per app
  Each app's login has no connection limit, so an app that leaks connections can use up the server's max_connections (CNPG's default: 100) and cut every other app off. The logins are CNPG DatabaseRole objects now (the PostgreSQL helper, k8s_postgres, makes them), and that type has a connectionLimit field: add it to the helper's input (e.g. per database name) or set one default for all. From the review of 2026-11-03.
- [x] Check the logins and databases on the VM (replaced db-operator, 2026-11-14)
  Closed 2026-12-29: the database helper (k8s_postgres) replaced provisioning/databases, and the VM gets rebuilt, so there is no db-operator left to take over. Check the rest with the Task 12 VM checks below: Zitadel starts on its database, pg_stat_ssl shows TLS, a connection without TLS is refused, a dropped database is pruned with its data kept, and foundation/postgres state: absent is refused while an app has a database.
- [x] Verify the provisioning roles on the VM (2026-11-14, replaced web-base/vhosts)
  Closed 2026-12-29: the provisioning roles are gone (docs/superpowers/plans/2026-12-29-self-contained-app-roles.md); the VM checks of that plan replace these.

# NEXT

- [ ] Run the VM checks of Task 12 of docs/superpowers/plans/2026-12-29-self-contained-app-roles.md
- [x] Move the sso_guard into k8s_provision's `provisioning/databases`
  Closed 2026-12-29: the guard is part of the route helper (k8s_route), which every app role imports after its Services and before its workload. Both gaps are closed: an app role run alone by its tag runs the guard, and its Service carries the autobott-k8s/sso label before the guard reads it.
