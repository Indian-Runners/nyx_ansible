# Preparing the configuration

This guide walks through every value to prepare before the first
`ansible-playbook playbooks/site.yml` run. The short version: keep the tracked
files as defaults, describe your instance in a **gitignored local inventory**,
and keep secrets in the encrypted vault (or let `nyx_secrets` generate them on
the host).

## 1. Controller prerequisites

On the machine running Ansible you need:

- Python 3 and `ansible-core` (a virtualenv is convenient);
- the collections listed in `requirements.yml`;
- an SSH key that can log in as the host's sudo user;
- Docker CLI only if you want to run `tests/render-compose.yml` (no Docker
  daemon or root is needed for that test).

```bash
python3 -m venv .venv
. .venv/bin/activate
pip install ansible-core
ansible-galaxy collection install -r requirements.yml
```

The target host must be a fresh Ubuntu server with SSH access. Docker, the
Compose plugin, UFW, swap and kernel settings are installed by the `host` role.
Open TCP 22 and TCP 443 in the cloud firewall/security group; open TCP 80 too
if you use `letsencrypt`. UFW is configured by the playbook, but a cloud
security group is outside Ansible and must be changed separately.

## 2. Where configuration lives

| Layer | File | Tracked? | Purpose |
| --- | --- | --- | --- |
| Defaults | `group_vars/all.yml` | yes | Base defaults, module toggles, `nyx_images` (the only place image versions are declared), non-secret `nyx_env` |
| Inventory | `inventory/prod.yml`, `staging.yml`, `dev.yml` | yes | Examples with placeholder hosts/domains |
| Local inventory | `inventory/prod.local.yml` | **no** (`.gitignore`: `inventory/*.local.yml`) | Recommended place for your real host, domain, TLS, sizing and module profile |
| Host vars | `host_vars/energy.yml` | yes (example only) | Per-host overrides for a tracked host name; use placeholders in tracked files |
| Secrets override | `group_vars/vault.yml` | **no** (`.gitignore`) | Optional ansible-vault encrypted overrides (`vault_*` variables) |
| Secrets store on host | `/data/nyx/.nyx-secrets.yml` | never copied to controller | Generated credentials, created root-only `0600` on the server |

Ansible loads variables in this order (later wins):

1. role defaults (`roles/*/defaults/main.yml`);
2. `group_vars/all.yml`;
3. inventory group/host variables (including your local inventory);
4. `host_vars/<inventory_hostname>.yml`, if present;
5. `-e` / `--extra-vars` files passed on the command line.

The playbook directory contains `playbooks/group_vars` and
`playbooks/host_vars` symlinks so the root `group_vars/` and `host_vars/` are
loaded automatically whichever inventory file you pass with `-i`.

Never put real secrets, private keys, production IPs or real customer data in
tracked files. The `.gitignore` already excludes `inventory/*.local.yml`,
`host_vars/*.local.yml`, `*.pem`, `*.key`, `group_vars/vault.yml` and
`.nyx-secrets.yml`.

## 3. Step-by-step: describe your instance

### 3.1 Start from the production example inventory

```bash
cp inventory/prod.yml inventory/prod.local.yml
```

`inventory/prod.yml` reads `NYX_HOST`, `NYX_USER` and `NYX_KEY` from the
environment when present. You can either export those variables or edit the
freshly copied `inventory/prod.local.yml` with concrete values. A complete
local-only example:

```yaml
---
all:
  children:
    nyx:
      hosts:
        nyx_aws:
          ansible_host: 203.0.113.10          # replace with the server IP or DNS name
          ansible_user: ubuntu
          ansible_ssh_private_key_file: ~/.ssh/nyx_energy

          # TLS: use letsencrypt when nyx_domain resolves to this host and
          # ports 80/443 are reachable; use selfsigned for an IP-only test host.
          nyx_tls_mode: selfsigned

          # Small single-node host: one Elasticsearch node instead of the
          # 4-node default from group_vars/all.yml.
          nyx_es_nodes:
            - name: elasticsearch
              hostname: SingleNode
              node_name: MainNode
              roles: '["master", "data", "ingest"]'
              heap: 1g
              memory: 1536M

          nyx_manage_ufw: true
          nyx_manage_swap: true             # 1x RAM swap by default (nyx_swap_size_mb)

          nyx_modules:
            kibana: true
            kibananyx: true
            grafana: true
            grafananyx: true
            nodered: true
            kaoto: false
            cerebro: false
            jupylab: true
            logs: true
            prometheus: true
            monitor_docker: true
            jasper: true
            converter: true
            redis_commander: false

      vars:
        nyx_domain: nyx.example.org          # used in certificate + public URLs
        nyx_tls_email: admin@example.org
        nyx_timezone: Europe/Paris
        nyx_stack_project: nyx
        nyx_base_dir: /data/nyx
```

Variables can also be placed in the `vars:` block of the inventory or in a
`host_vars/<hostname>.yml` file. For private per-host overrides, prefer the
gitignored local inventory. `host_vars/*.local.yml` is ignored too and can be
passed explicitly as an extra-vars file:

```bash
ansible-playbook playbooks/site.yml -i inventory/prod.local.yml \
  -e @host_vars/nyx_aws.local.yml
```

Check what Ansible sees before doing anything else:

```bash
ansible-inventory -i inventory/prod.local.yml --graph
ansible-inventory -i inventory/prod.local.yml --host nyx_aws
```

### 3.2 Identity, domain and URLs

Set these values in your local inventory (or `host_vars/`):

| Variable | Default | Notes |
| --- | --- | --- |
| `nyx_domain` | `nyx.example.org` | DNS name used by nginx and `output_url` / `data_source_api`; for `letsencrypt` it must resolve to the host |
| `nyx_base_dir` | `/data/nyx` | Root of every bind mount on the host (data, configs, logs, backups) |
| `nyx_timezone` | `Europe/Paris` | Timezone of the services and host |
| `nyx_stack_project` | `nyx` | Docker Compose project/container prefix |
| `nyx_https_port` | `443` | Published HTTPS port |
| `nyx_amqc_bind_ip` | `127.0.0.1` | Host address that publishes STOMP 61613; keep loopback unless PLCs/clients must reach it through a private/Tailscale address |
| `nyx_compose_dir`, `nyx_config_dir` | derived from `nyx_base_dir` | Usually leave the defaults |

Choose TLS deliberately:

- **`nyx_tls_mode: letsencrypt`** — production with a real DNS name. Set
  `nyx_tls_email`; certbot requests the certificate in standalone mode (TCP 80
  must be reachable). If certbot has already numbered the archive files, set
  `nyx_tls_cert_file` / `nyx_tls_key_file` (for example `fullchain4.pem` /
  `privkey4.pem`).
- **`nyx_tls_mode: selfsigned`** — quick test on an IP address; browsers will
  warn about the self-signed certificate.
- **`nyx_tls_mode: none`** — you provide the certificate/key in
  `nyx_tls_archive_dir`; nginx mounts that directory as `/certs`.

### 3.3 Modules and images

`nyx_modules` selects optional services. The NYX core (Elasticsearch, Redis,
ActiveMQ, PostgreSQL, nginx, `nyx_restapi`, `nyx_rest_helper`, `nyx_ui_v3`,
`nyx_lambda_1`, `nyx_ws_server`, `nyx_reportrunner_1`, `nyx_scheduler`,
`camelworker1`, `ilm_bootstrap`) is mandatory and has no switch.

Recommended pairings:

- `kibana` and `kibananyx` — keep both enabled together; `kibananyx` is the
  read-only companion exposed to applications.
- `grafana` and `grafananyx` — keep both enabled; `grafananyx` depends on the
  `grafana_db_syncer` container also enabled by the role pair.

Optional modules that need additional data/secrets:

- `jupylab` (enabled by default) pulls `snuids/jupyterlab:v1.1.0`;
- `redis_commander`, `cerebro`, `kaoto` and `nodered` have no
  external prerequisite but add containers/resource usage.

A disabled module disappears from the rendered compose file. With
`nyx_remove_orphans: true` its containers are removed on the next run. All
image tags live in `nyx_images` in `group_vars/all.yml`; change them only
there (or override a single entry in inventory) and use `playbooks/deploy.yml`
for image bumps. Keep tags pinned; `nyx_pull_images: true` pulls before
starting.

### 3.4 Elasticsearch sizing

The tracked default `nyx_es_nodes` describes 1 master + 3 data nodes, each with
its own data directory, heap and container memory limit. On a small host
replace it in inventory with a single node, as in the example above. Keep
`roles` valid for a single-node cluster (`["master", "data", "ingest"]`).
Leave enough RAM for the other containers and the OS.

Set `nyx_es_s3_bucket` (and optionally `nyx_es_s3_region`,
`nyx_es_s3_base_path`, `nyx_es_s3_endpoint`) to enable nightly S3 snapshots
through the `nyx-snapshots` repository and the `daily-snapshots` SLM policy.
The credentials come from `vault_s3_access_key` / `vault_s3_secret_key` (or
the host secret store) and are written into each Elasticsearch node's keystore.

### 3.5 First administrator and seeded applications

`nyx_admin` controls the first `nyx_user` document:

```yaml
nyx_admin:
  login: admin
  mail: admin@example.org
  firstname: Administrator
  privileges: ["admin"]
  language: en
```

The password is generated by `nyx_secrets` on first run and stored root-only
in `/data/nyx/.nyx-secrets.yml`. On first login the UI forces a password
change (`mustResetPassword: true`). Retrieve the initial password from the
host:

```bash
sudo grep '^admin_password:' /data/nyx/.nyx-secrets.yml
```

If you prefer to supply the first password, set `vault_admin_password` in the
encrypted vault. It is used when the admin account has no password yet; it
does not reset a password that already exists in Elasticsearch.

`nyx_apps` seeds the default menu/app configuration, translations, examples
(Logs, Docker, Activity, Calls, Lambdas, the dedicated Camel menu with its
Camel routes generic table and Camel monitor screen, the dedicated Demo menu
with Map Demo, LandingPage, Postgres and Calls, Kaoto, AMQC, Jupyter,
Monitoring, example reports) and the Docker stats Kibana dashboard. The
Camel monitor (`controller: CamelRoutes`) and the Camel routes table both read
`nyx_route_info-*`, which the Node-RED `ROUTE_STATUS` flow feeds from the
single base Camel worker; the monitor's Kaoto links target
`camels/camelworker1/routes/camelworker1.camel.yaml`. Optional seeding knobs:

- `nyx_config_bundle`: controller path to a `nyx-config-bundle` JSON exported
  from an existing instance; it is imported through the validated API.
- `nyx_pg_databases`: extra databases created in PostgreSQL in addition to
  `nyx_env.pg_database`.

### 3.6 Host management, firewall and integrations

`group_vars/all.yml` exposes:

- `nyx_manage_ufw` (default `true`), `nyx_ufw_extra_ports` — UFW allows SSH,
  TCP 80 and `nyx_https_port` automatically; list extra ports only when needed
  (for example STOMP if published on a non-loopback address).
- `nyx_manage_swap` (default `true`) creates `/swapfile` and registers it in
  `/etc/fstab`. `nyx_swap_size_mb` defaults to `ansible_memtotal_mb`, so the
  swap file has the same size as the host's physical memory. If an existing
  `/swapfile` has a different size, the role disables/removes it and recreates
  it; this requires enough free space on `/` for the difference and enough free
  RAM to disable the old swap safely. Override `nyx_swap_size_mb` with an
  explicit MiB value when disk space is constrained.
- `nyx_docker_users`, `nyx_adminssh_user`.
- `nyx_env.*` — non-secret environment: welcome message/icon, SMTP host and
  addresses, OAuth client IDs/redirects (empty disables a provider), privacy
  notice fields, JupyterLab base URL, `cookiesecure`, timeouts and Grafana
  limits.

Keep passwords/tokens out of `nyx_env`: SMTP passwords, Grafana API key,
S3 keys and OAuth client secrets belong in the vault.

## 4. Secrets: vault or generated on host

`nyx_secrets` resolves every credential in this order:

1. `vault_<name>` from `group_vars/vault.yml` when non-empty;
2. otherwise the host store `/data/nyx/.nyx-secrets.yml`;
3. for `amqc_password`, `pg_password`, `jupyter_token` and `admin_password`,
   `nyx_secrets` generates a random value once and reuses it forever;
4. optional operator keys default to empty.

Because generated secrets are persisted on the host and injected into
ActiveMQ/PostgreSQL/Elasticsearch/Redis/config files, **do not rotate one
without also changing it in the corresponding service**; changing the host
store alone locks services out.

### Option A — no operator secrets (simplest)

If you do not need SMTP alerts, Grafana API export, S3 snapshots or OAuth,
you can skip the vault entirely. The generated secrets are created on
the host and the playbook runs without `--ask-vault-pass`.

### Option B — encrypted vault

Use the vault when you have real values to supply (SMTP password, Grafana API
key, S3 keys, OAuth client secret, or an admin password):

```bash
cp group_vars/vault.yml.example group_vars/vault.yml
$EDITOR group_vars/vault.yml          # fill only the keys you need
ansible-vault encrypt group_vars/vault.yml
```

`group_vars/vault.yml` is gitignored. Edit it later with:

```bash
ansible-vault edit group_vars/vault.yml
```

Pass the vault password on every run with `--ask-vault-pass`, or configure a
password file outside the repository:

```bash
export ANSIBLE_VAULT_PASSWORD_FILE="$HOME/.config/nyx/vault-pass"
chmod 600 "$ANSIBLE_VAULT_PASSWORD_FILE"
```

The keys are documented in `group_vars/vault.yml.example`. Leave a key empty
if you want the generated/host-store behavior.

## 5. Validate before touching the host

Run these checks in order:

```bash
# 1. inventory parses and your host/variables are visible
ansible-inventory -i inventory/prod.local.yml --graph
ansible-inventory -i inventory/prod.local.yml --host nyx_aws

# 2. playbook syntax
ansible-playbook playbooks/site.yml -i inventory/prod.local.yml --syntax-check

# 3. render templates with representative values and validate the compose file
#    (works on the controller; needs the Docker CLI, no daemon/root)
ansible-playbook tests/render-compose.yml

# 4. rehearsal against the target (informs; some first-boot apt tasks have
#    limited check-mode support)
ansible-playbook playbooks/site.yml -i inventory/prod.local.yml --check --diff
# add --ask-vault-pass when you created group_vars/vault.yml

# 5. real run
ansible-playbook playbooks/site.yml -i inventory/prod.local.yml
# add --ask-vault-pass if needed
```

`tests/render-compose.yml` validates the templates with its own representative
values, so it does not replace step 4, but it catches Jinja/compose syntax
errors quickly before you contact the server. Add `--limit <host>` if your
inventory has several hosts.

## 6. After the first run

```bash
# read-only assertions: services running, cluster health, HTTPS, API version
ansible-playbook playbooks/verify.yml -i inventory/prod.local.yml

# later, after changing nyx_images or config: recreate only what changed
ansible-playbook playbooks/deploy.yml -i inventory/prod.local.yml --check --diff
ansible-playbook playbooks/deploy.yml -i inventory/prod.local.yml

# partial operations
ansible-playbook playbooks/site.yml -i inventory/prod.local.yml --tags config
ansible-playbook playbooks/site.yml -i inventory/prod.local.yml --tags apps
```

Open `https://<domain>/` (or `https://<host>/` in selfsigned mode), log in as
`admin` with the generated password from `/data/nyx/.nyx-secrets.yml`, and
change the password when prompted. If menus look stale after a seed change,
log out and back in.

## 7. Do not commit checklist

Before `git add`, confirm none of these are staged:

- `inventory/*.local.yml` and `host_vars/*.local.yml`;
- `group_vars/vault.yml` (only `.example` is tracked);
- `.nyx-secrets.yml`, `*.pem`, `*.key`, `vault_pass*`, `.venv/`, `collections/`;
- real hostnames/IPs, private email addresses, tokens or customer data in
  examples.

Use documentation placeholders (`example.org`, `203.0.113.10`) in tracked
files. If a secret is ever committed, rotate it and remove it from history —
deleting the file in a later commit is not enough.
