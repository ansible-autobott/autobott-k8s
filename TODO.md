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
  Still v0.1.0 (roles/base/k8s_access/defaults/main.yaml:11), no tags yet. AGENTS.md wants the bump in the reviewed PR diff, then make tag after the merge.

# Parked one-liners

- [ ] Write \\Z instead of \Z in two Jinja regex literals
  roles/servarr/servarr/tasks/main.yaml:82 (bypass entries) and roles/web-base/authelia/tasks/main.yaml:75 (salts). Works today; a stricter future Python or Jinja would make both checks refuse valid input (fails closed).
- [ ] AGENTS.md: stop listing stash among the apps whose own login goes off with sso
  AGENTS.md:133-138. Stash's Deployment is the same with sso on or off, and a login set in stash's own UI stays.

# Servarr

- [ ] Create servarr landing page behaind authelia

# Can wait

## Cluster checks and conventions

- [ ] Validate k8s.domain
  Nothing checks it: an invalid domain fails closed (a bad Ingress host, or Authelia's cookie assert), but with an indirect message.
- [ ] Merge k8s_config in one place
  The role default k8s_config (roles/base/k8s_access/defaults/main.yaml) makes the "Set merged k8s configuration" set_facts in roles/base/k8s_access/tasks/main.yaml and roles/_helpers/k8s_namespaces/tasks/main.yaml redundant.
- [ ] Use \Z in the other $-anchored asserts
  $ also matches before a trailing newline: the umask checks of the servarr and media roles, transmission's cleanup name and days, romm's db_pass, the volume names (roles/_helpers/k8s_namespaces/tasks/volumes.yaml:32). The bypass regex also accepts // and /./ (harmless: the API server rejects them, or Traefik's path cleaning means they never match).
- [ ] Skip the required-setting asserts with state: absent
  Authelia's (secrets, users, cookies, rules), romm's db_pass and app_secret, zitadel's secrets and first admin's password, and transmission's RPC password are checked on removal too, so an app's settings must stay in the inventory to remove it.
- [ ] Apply the NetworkPolicy first in the roles without SSO
  jellyfin, kavita, romm and samplecontent apply it last, after their Ingress already exposes them. The usage example in the roles/_helpers/k8s_namespaces/tasks/main.yaml header has the same order, which a protected app must not copy.
- [ ] Make the first --check on a fresh host work
  Pre-existing, every role: the dry runs are server-side and reject objects in a namespace that doesn't exist yet (Authelia's first enablement too), and shared directories that another role would create fail the check.
- [ ] Restart the pods when a Secret changes
  Only authelia, samplecontent and zitadel have a checksum annotation. Transmission, romm and xbvr need a manual restart, and until then transmission's cleanup silently finds nothing to clean.
- [ ] Evaluate sso once in the apply-order lines of transmission, xbvr and stash
  Each tasks/main.yaml repeats the condition on two paired lines (transmission :136-137, xbvr :139-140, stash :115-116). Maintainability only.
- [x] roles/_helpers/k8s_namespaces/About.md: mention the Middleware check under App deployment
  Done with the split of the k8s role (2026-11-13): the "Behind single sign-on" bullet.
- [ ] Keep app namespaces from publishing host ports
  From the k3s review in autobott (its TODO [5]): the ClusterRole admin lets the autobott account create NodePort and LoadBalancer Services, which ServiceLB and kube-proxy publish on the node before UFW sees the traffic. Fix in _helpers/k8s_namespaces: a ResourceQuota per app namespace with services.loadbalancers: "0" and services.nodeports: "0" (admin cannot edit quotas). The other half (spec.externalIPs, the DenyServiceExternalIPs admission plugin) belongs to the k3s role.
- [ ] Move the Authelia check out of _helpers/k8s_namespaces
  _helpers/k8s_namespaces does more than provide the app's namespace: the Middleware check would sit better in web-base/authelia, as a task file that the app roles import. Left for later on 2026-11-03: it changes every app role's imports. (The PostgreSQL part moved out with db-operator: the apps declare their own databases.)
- [ ] Drop the one-time cleanups of the access split
  In the release after next: the block "Remove the account's former name" in roles/base/k8s_access/tasks/main.yaml (autobott-deployer and its bindings), and in autobott's k3s role the two tasks that remove kubeops and /etc/autobott-k8s.
- [ ] Switch k3s from Calico back to flannel (autobott's k3s role)
  Saves about 200 MB (calico-node + calico-kube-controllers) on the single node. k3s's built-in flannel plus its network-policy enforcer applies the standard NetworkPolicies all our roles use, namespace isolation included; we use no Calico-only feature. Change lives in ../autobott roles/k8s/k3s: drop calico.yaml.j2 and calico-kubernetes-services-endpoint.yaml and their tasks, remove flannel-backend: none and disable-network-policy: true from config.yaml.j2, update About.md and defaults. Catch: Calico accepts pod -> host traffic (e.g. the API) before UFW sees it (FELIX_DEFAULTENDPOINTTOHOSTACTION=ACCEPT); with flannel UFW may reject it, so test and add an allow rule if needed; the BGP port 179 note goes. Needs a fresh cluster (no in-place switch): on the VM, destroy + reprovision (could double as the from-scratch test); neptuno needs a documented manual switch or a rebuild, Andrés' call. Decide the autobott branch first (it is on main).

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
  Each app's login has no connection limit, so an app that leaks connections can use up the server's max_connections (CNPG's default: 100) and cut every other app off. The logins are db-operator's now (a Database object makes them), and its Database type has no connection-limit field (roles/core/db_operator/files/2.45.1/kinda.rocks_databases.yaml). Options, none tried: ask upstream for a field; or set a limit on each login by another way (ALTER ROLE ... CONNECTION LIMIT, e.g. from core/postgres), checking that db-operator doesn't undo it. From the review of 2026-11-03.

# db-operator migration

- [ ] Explore breaking db-operator's dependency on cert-manager
  db-operator has no code for its webhook's certificate: its chart and its kubebuilder scaffold leave creating it, writing it into the webhook registrations, and renewing it to cert-manager. Even the chart's own-certificate option relies on cert-manager's CA injector, and its Helm-generated certificate is a stub ("not implemented yet"). Options: run without the webhook (it fills in defaults and checks templates and schema/extension names: check what still works without it; release 2.45.1 serves no conversion, see roles/core/db_operator/About.md); Ansible generates a long-lived certificate and patches it into the registrations (renewed only when the playbook runs); move the checks into the CRDs (CEL rules, schema defaults) and keep one API version; or ask upstream for self-managed certificates like CNPG's.
- [ ] Explore db-operator's cross-tenant login takeover
  Read in its code on 2026-11-04, not tested. A Database object uses its credentials Secret as is when that Secret already exists (internal/controller/database_controller.go: createSecret only when it's missing, then ParseDatabaseSecretData), so a namespace can name another app's login in it; CreateOrUpdateUser then sets that login's password with db-operator's admin login (pkg/utils/database/postgres.go, updateUser: ALTER ROLE). The login name and password also go into that SQL unescaped (createUser, updateUser), unlike the schema and extension names fixed after its issue #353. Its webhook doesn't look at the Secret. Not reported upstream (issue #101 even documents the pre-made Secret as the way to choose names), and the repo has no private reporting channel. To do: reproduce on the VM; weigh mitigations: a non-superuser admin login (PostgreSQL 16+ only lets a CREATEROLE login change logins it administers: protects logins db-operator didn't create, not the other db-operator apps), a ValidatingAdmissionPolicy refusing a credentials Secret whose login doesn't start with its namespace, an upstream fix; then tell the maintainer privately. Gate before a second app or people with per-app access use db-operator. Read in the source on 2026-11-11, not run, widening the above: (1) spec.postgres.template goes unescaped into CREATE DATABASE "x" TEMPLATE "%s" (pkg/utils/database/postgres.go:374) as the admin login, and the webhook checks only schema and extension names: likely SQL injection. (2) A legitimate template value can clone another app's database when it has no connections, because db-operator owns them all. (3) spec.existingUser on Database and DbUser. (4) A DbUser whose Secret is edited after creation: UpdateUser alters the login named in it. (5) Name collision: namespace a-b with name c against namespace a with name b-c. (6) dbusers in db-operator-app-databases is useless today, since a DbUser's login can't connect under sameuser, and it widens this surface. (7) The proposed admission rule on the Secret does not close any of these.
- [ ] Report db-operator's SSL bug upstream, then require TLS for its login again
  db-operator 2.45.1 (and main as of 2026-11-05) never copies endpoint.sslConnection into the DbInstance's status.mainEndpoint, and its Database controller reads the SSL mode from there, so it always connects with sslmode=disable. Both pg_hba lines of roles/core/postgres/templates/cluster.yaml.j2 (db-operator's login and sameuser) are host, not hostssl, so the server does not enforce TLS for now; apps still ask for it. Why not hostssl: the Database controller's health check runs as the app's login with sslmode=disable, the hostssl rule rejects it, status.status turns false, a full reconcile sets it true, and that write starts the next reconcile: a hot loop (280 to 430 reconciles and rejections a minute, about 1.1 cores, measured on the VM). DBO_CHECK_FOR_CHANGES=true on the operator also helps. Its SQL, including the passwords it sets for app logins, crosses the node's pod network unencrypted. Once upstream fixes it: hostssl on both lines, then check that the rejections are 0 and the loop stays gone, and the Database still gets ready.
- [ ] Tell db-operator upstream that its webhook has no /convert
  2.45.1's dbinstances type serves v1 and v1beta1, and upstream's kustomize patch and chart configure a conversion webhook on /convert, but the webhook answers 404, so with that block every DbInstance is refused; roles/core/db_operator applies the type without it and uses only v1; v1beta1 objects also crash the v1 validator.
