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
- [ ] samplecontent: map out the usage of the app side of k8s_provision (tasks_from: app)
  Since 2026-11-16 samplecontent has its own namespace setting and imports k8s_deploy_ready (tasks_from: app is gone). Left: give samplecontent a volume (not really needed, but it shows how an app uses one), through k8s_volumes.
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
  Still v0.1.0 (roles/base/enroll/defaults/main.yaml), no tags yet. AGENTS.md wants the bump in the reviewed PR diff, then make tag after the merge. Inventory format changes the release notes must list: 2026-11-14: run_role_k8s → run_role_k8s_enroll, run_role_k8s_vhosts/k8s_vhosts.entries → run_role_k8s_provision/k8s_provision.services. 2026-11-16: the shared PostgreSQL's namespace goes in k8s_provision.root_namespaces (k8s_postgres.state is gone, an assert says so; to remove it: state: absent there plus run_role_k8s_postgres: false); every app role has its own k8s_<app>.namespace (default: the role's name), to set wherever its service uses another namespace; a service with state: absent needs its role off.

# Parked one-liners

- [ ] Write \\Z instead of \Z in two Jinja regex literals
  roles/base/k8s_provision/tasks/services.yaml (the name, host and path checks of a service) and roles/web-base/authelia/tasks/main.yaml:75 (salts). Works today; a stricter future Python or Jinja would make the checks refuse valid input (fails closed).

# Servarr

- [ ] Create servarr landing page behaind authelia

# Can wait

## Cluster checks and conventions

- [ ] Merge k8s_config in one place
  The role default k8s_config (roles/base/enroll/defaults/main.yaml) makes the "Set merged k8s configuration" set_facts in roles/base/enroll/tasks/main.yaml, roles/base/k8s_provision/tasks/{services,namespace,app}.yaml redundant.
- [ ] Use \Z in the other $-anchored asserts
  $ also matches before a trailing newline: the umask checks of the servarr and media roles, transmission's cleanup name and days, romm's db_pass, the volume names (roles/base/k8s_provision/tasks/volumes.yaml:34). The authelia_except_paths regex of base/k8s_provision also accepts // and /./ (harmless: the API server rejects them, or Traefik's path cleaning means they never match).
- [ ] Skip the required-setting asserts when the app's service is absent
  Authelia's (secrets, users, cookies, rules), romm's db_pass and app_secret, zitadel's secrets and first admin's password, and transmission's RPC password are checked before the app role finds its service's state (k8s_provision_app_state), so an app's settings must stay in the inventory, and its role on, while its service is absent. The namespace itself goes in base/k8s_provision's phase prepare, without the app role.
- [ ] Apply the NetworkPolicy first in the roles without SSO
  jellyfin, kavita, romm and samplecontent apply it last, after their workload (their Ingress comes from base/k8s_provision's phase finalize, at the end of the run), so their first pods are not isolated for a moment. The usage example in the roles/base/k8s_provision/tasks/core_namespace.yaml header has the same order, which an app without a login of its own must not copy.
- [ ] Make the first --check on a fresh host work
  Pre-existing, every role: the dry runs are server-side and reject objects in a namespace that doesn't exist yet (Authelia's first enablement too), and shared directories that another role would create fail the check. Since base/k8s_provision (2026-11-14) an app role's dry run stops at its tasks_from: app import (roles/base/k8s_provision/tasks/app.yaml) when its namespace doesn't exist yet, with a message that says so.
- [ ] Restart the pods when a Secret changes
  Only authelia, samplecontent and zitadel have a checksum annotation. Transmission, romm and xbvr need a manual restart, and until then transmission's cleanup silently finds nothing to clean.
- [ ] Keep app namespaces from publishing host ports
  From the k3s review in autobott (its TODO [5]): the ClusterRole admin lets the autobott account create NodePort and LoadBalancer Services, which ServiceLB and kube-proxy publish on the node before UFW sees the traffic. Fix in roles/base/k8s_provision/tasks/namespace.yaml: a ResourceQuota per app namespace with services.loadbalancers: "0" and services.nodeports: "0" (admin cannot edit quotas). The other half (spec.externalIPs, the DenyServiceExternalIPs admission plugin) belongs to the k3s role.
- [ ] Drop the one-time cleanups of the access split
  In the release after next: the block "Remove the account's former name" in roles/base/enroll/tasks/main.yaml (autobott-deployer and its bindings), and in autobott's k3s role the two tasks that remove kubeops and /etc/autobott-k8s.
- [ ] Switch k3s from Calico back to flannel (autobott's k3s role)
  Saves about 200 MB (calico-node + calico-kube-controllers) on the single node. k3s's built-in flannel plus its network-policy enforcer applies the standard NetworkPolicies all our roles use, namespace isolation included; we use no Calico-only feature. Change lives in ../autobott roles/k8s/k3s: drop calico.yaml.j2 and calico-kubernetes-services-endpoint.yaml and their tasks, remove flannel-backend: none and disable-network-policy: true from config.yaml.j2, update About.md and defaults. Catch: Calico accepts pod -> host traffic (e.g. the API) before UFW sees it (FELIX_DEFAULTENDPOINTTOHOSTACTION=ACCEPT); with flannel UFW may reject it, so test and add an allow rule if needed; the BGP port 179 note goes. Needs a fresh cluster (no in-place switch): on the VM, destroy + reprovision (could double as the from-scratch test); neptuno needs a documented manual switch or a rebuild, Andrés' call. Decide the autobott branch first (it is on main).

## Deploy account

- [ ] One deploy ServiceAccount per namespace, so a token only works in its own namespace
  Intent: today every app namespace has a RoleBinding that grants the ClusterRole admin to the same ServiceAccount,
  autobott-system/autobott, so the 1h token minted for one app role is valid in every app namespace. A leaked or
  misused token should reach one namespace only. Changes:
  - Namespace bootstrap (roles/base/k8s_provision/tasks/namespace.yaml, phase prepare): create a ServiceAccount
    deployer in each namespace and bind admin to <namespace>/deployer instead of autobott-system/autobott. Delete the
    old RoleBinding in the namespaces that already have it (one-time migration).
  - Token minting (tasks/token.yaml): `kubectl create token deployer -n <namespace>`, so it takes the app's namespace
    as input (tasks/app.yaml has it as k8s_provision_app_namespace).
  - base/k8s_provision's own deploy-user work: phase prepare applies the database Secrets and phase finalize the
    Ingresses across many namespaces with one token. Either mint one token per namespace and apply per namespace, or
    apply them as root.
  - base/enroll: the shared ServiceAccount autobott and its namespace autobott-system, and the impersonation check
    before HelmCharts (`kubectl auth can-i --as=system:serviceaccount:autobott-system:autobott` in namespace.yaml),
    move to the per-namespace account. The shared ServiceAccount can then go (k8s.deployer settings, docs).
  - roles/base/_helpers/k8s_app_precheck: its default RoleBinding name (autobott) becomes the new one.

## Authelia

- [ ] Refuse a rule whose domain list holds an empty string
  domain: [""] passes the policy assert (roles/web-base/authelia/tasks/main.yaml:120), which only checks that the domain as a whole isn't empty.

## Servarr apps

- [ ] Transmission: refuse the role's own keys in settings
  settings is merged after the role's keys (templates/deployment.yaml.j2:16-19), so it can override rpc-authentication-required, rpc-username or download-dir; with sso: false that can leave the RPC without a login.
- [ ] Transmission: pin rpc-host-whitelist
  The role relies on the image's default. A changed default fails closed, and Host-based routing rules out DNS rebinding.
- [ ] Transmission cleanup: stop hiding RPC errors
  files/transmission-cleanup.sh:31: the || true turns a failed RPC call (e.g. a wrong password) into nothing to clean. Pre-existing, from autobott's script.
- [ ] whisparr config-xml init script: handle self-closing and multi-line elements
  Its sed only rewrites <Key>value</Key> on one line (roles/servarr/servarr/templates/deployment.yaml.j2:36-50). Whisparr never writes the other forms, only a hand-edited config.xml has them, and the app stays behind Authelia either way.
- [ ] The *arrs can't hardlink between the downloads and media claims
  Separate mounts. It doesn't matter on athena, where they're on different pools.
- [ ] Jellyfin and kavita: a migrated config with a non-default port won't match the fixed ports
  containerPort 8096 (jellyfin) and 5000 (kavita).
- [ ] romm: the media group can't write at the library's top level
  Root creates the data directory and its subdirectories mode 0750 (roles/media/romm/tasks/main.yaml:61).

## Shared PostgreSQL

- [ ] Backup and restore strategy for the shared PostgreSQL
  Nothing backs it up yet (roles/core/postgres/About.md; design D4 in docs/superpowers/specs/2026-11-02-shared-postgres-design.md), and a copy of a running PostgreSQL's data folder may not restore. Options: CNPG's backups to S3-style storage (Barman Cloud plugin), or a nightly dump into a host folder that goback picks up. The restore must also cover autobott's k3s-reset.sh, a reinstalled host with the data disks kept, and deploying the shared PostgreSQL again after state: absent: CNPG can't adopt an existing data folder (a new cluster moves data_dir/pgdata aside and starts empty, checked on the VM), so the role refuses to deploy while data_dir/pgdata exists without its cluster. The Postgres apps then stay down with their data intact, and the run stops at the shared server's role (turn it and its apps off to bring the other apps back). Recovery by hand until then, outlined in the role's About.md: move pgdata away, deploy the server alone, load the old databases from a temporary PostgreSQL on the moved folder (pg_dumpall), then deploy the apps. Ignored for now (2026-11-03).
- [ ] Shared PostgreSQL: a connection limit per app
  Each app's login has no connection limit, so an app that leaks connections can use up the server's max_connections (CNPG's default: 100) and cut every other app off. The logins are CNPG DatabaseRole objects now (base/k8s_provision makes them), and that type has a connectionLimit field: add it to the service (e.g. database_connection_limit) or set one default for all. From the review of 2026-11-03.
- [ ] Run base/k8s_provision's databases on the VM (replaced db-operator, 2026-11-14)
  Never run on a cluster yet. On the VM, which still has db-operator: deploy, check that phase prepare takes zitadel-zitadel over (DatabaseRole and Database applied, the database's owner is the login), Zitadel starts, pg_stat_ssl shows TLS and a connection without TLS is refused (hostssl), a second run and --check --diff change nothing. Then remove db-operator by hand (roles/core/postgres/About.md, "Upgrading a cluster that ran db-operator"). Also: a fresh Zitadel deploy (phase prepare writes its Secret before Zitadel runs), a service turning database off (objects and Secrets pruned, data kept), and core/postgres state: absent refused while a service has a database.
- [ ] Verify base/k8s_provision on the VM (2026-11-14, replaced web-base/vhosts)
  The steps of Task 6 of docs/superpowers/plans/2026-11-14-base-provision.md: --check --diff on the VM as deployed by vhosts, then the real run twice (second changed=0), state: absent on jellyfin's service and back, an app role alone before phase prepare (the message of tasks/app.yaml), two services of one namespace that disagree, a service taken out of the list.

# NEXT

- [x] Move the webhooks task file into core/certmanager
  base/k8s_provision/tasks/webhooks.yaml only fills in the default scope of cert-manager's webhook rules, and only core/certmanager imports it: move it into that role, with its input renamed to k8s_certmanager_*.
- [x] Make k8s_provision create its namespaces with the namespace helper
  Add a switch to roles/base/_helpers/namespace that lets the autobott account in (its RoleBinding and the HelmChart can-i check from base/k8s_provision/tasks/namespace.yaml, a check that the namespace isn't marked refused, and no refused mark), then have phase prepare import the helper and delete tasks/namespace.yaml. Rename the folder to k8s_namespace, or lint refuses the import (inputs must start with the role's name).
- [x] Make k8s_provision use the volumes helper
  roles/base/_helpers/volumes is the same code as base/k8s_provision/tasks/volumes.yaml: have tasks/app.yaml import it (only while the namespace is present) and delete tasks/volumes.yaml. Rename the folder to k8s_volumes, for the same lint rule.
- [/] Move the sso_guard into k8s_provision's phase prepare
  NEEDS ANDRÉS (2026-11-16): not moved. Provision now runs in three phases (namespaces, databases, routes), and none of them can close the two gaps: an app role run alone by its tag skips every provision phase, and the app's autobott-k8s/sso label doesn't exist yet the first time its sso goes on. So the guard moved unchanged into a helper, roles/base/_helpers/k8s_sso_guard, which servarr, transmission, stash and xbvr import before their workload. They no longer reference k8s_provision, and the routes phase stays the backstop (it deletes and refuses routes to an sso-required Service without Authelia). Decide: keep it like this (then mark done), or move the guard into phase namespaces/databases and accept both gaps.
- [x] Split k8s_provision's phase prepare: namespaces before core, databases after postgres
  New play order: enroll → k8s_provision (namespaces, the postgres one included, without the autobott account) → certmanager, postgres → k8s_provision (the apps' logins, databases and <name>-database Secrets) → authelia and the apps → k8s_provision (routes: Middleware and Ingresses). core/postgres then stops importing k8s_provision (tasks_from: core_namespace): it gets its namespace from the namespaces phase, or from one made by hand the same way, and makes its data folder and PersistentVolume with roles/base/_helpers (k8s_volumes), with its own namespace setting in the inventory. Then delete tasks/core_namespace.yaml.
- [x] Replace the app roles' k8s_provision import with the _helpers
  After the other NEXT items, every app role (authelia, samplecontent, zitadel, servarr, transmission, jellyfin, kavita, stash, xbvr, romm) still imports k8s_provision (tasks_from: app) for its namespace, volumes and token, and samplecontent and authelia read its settings. Goal: an app role works on a namespace made by provision or by hand the same way, with no reference to k8s_provision. Provision keeps the namespaces, databases and routes, and no other role reads it.
  - [x] Give each app role its own namespace setting
    k8s_<app>.namespace, default the role's name (servarr: one for all its apps). The inventory writes it again in the service; nothing checks that they agree (like Zitadel's host). Drop k8s_provision_app_state: a service with state: absent means its app role is off (already documented); k8s_deploy_ready fails on a missing namespace with a clear message. Servarr keeps its per-app state for which apps it deploys.
  - [x] Swap tasks_from: app for k8s_deploy_ready + k8s_volumes
    k8s_deploy_ready checks the namespace (managed-by label, RoleBinding, not marked refused) and mints the token; then k8s_volumes, while present. The inputs come from base/enroll's shared settings (k8s_admin_access, k8s_config.deployer.*, kubectl, admin_kubeconfig). Token name: k8s_deploy_access (base/enroll) reads k8s_deployer_token.stdout, k8s_deploy_ready outputs k8s_deploy_ready_token: rename one. Keep k8s_deploy_token: provision needs a token not tied to one namespace (Secrets and Ingresses of many), so k8s_deploy_ready could import it. The enrolled check (run_role_k8s_enroll) of tasks/app.yaml: one assert per app role, or drop it and rely on the helper's message. Then delete tasks/app.yaml, token.yaml and volumes.yaml from provision.
  - [x] Decide: who refuses two app roles in one namespace
    tasks/app.yaml refuses a namespace with another app's services today: the volumes helper prunes the PVs it wasn't given, and the NetworkPolicies share names (allow-ingress-controller), so the two apps would wipe each other's. Without the services list: k8s_volumes labels its PVs with an owner (new input, the role's name) and fails on a PV of another owner, or k8s_deploy_ready claims the namespace with an owner label and refuses another role.
  - [x] Authelia: drop its read of k8s_provision_config.authelia.service
    roles/web-base/authelia/tasks/main.yaml:137 uses it only to find its service, i.e. its namespace: its own namespace setting replaces it. Provision keeps finding Authelia's namespace in its own list for the Middleware.
  - [x] Decide: where samplecontent's front page gets its links
    It reads k8s_provision_services (the inventory) today. Recommended: read the Ingresses from the cluster, with provision putting title, link and link_path on them as annotations, and move samplecontent after provision's routes phase in the play. Or keep the read as the one accepted exception (read-only data), listed in scripts/role_boundaries.py.
  - [x] Lint and docs
    ansible.cfg roles_path: add roles/base/_helpers. scripts/role_boundaries.py: the helpers in IMPORTABLE, k8s_provision out of IMPORTABLE and SHARED_ROLES once nothing reads it. AGENTS.md (Role Conventions, Adding a New Role, Deploy model, Key Files), samplecontent as the template, and the About.md files that name tasks_from: app.
