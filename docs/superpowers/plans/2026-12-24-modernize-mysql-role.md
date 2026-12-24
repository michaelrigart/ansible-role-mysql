# Modernize the MySQL Role Implementation Plan

**Status:** Completed; do not run it again. Where the design has changed since, the design counts.

> **For agentic workers:** run this plan with the `plan-run` skill. Steps use checkbox (`- [ ]`)
> syntax for tracking.

**Goal:** the role installs and configures a working MySQL on Ubuntu 24.04 and Debian 13 with
ansible 14.2.

**Architecture:** one test script drives the role against systemd containers, locally and in CI. The
role is split by concern: checks, packages, configuration, replication. MySQL modules get their
socket from one place.

**Tech Stack:** ansible 14.2.0 (ansible-core 2.21), `ansible.mysql` 5.x, ansible-lint 26.11.1,
Docker Compose, GitHub Actions.

**Spec:** `docs/superpowers/specs/2026-12-24-modernize-mysql-role-design.md`

## Global Constraints

- Public variables and behaviour stay, except for the table "Changes users see" in the spec.
- `ansible.mysql.*` modules only, never `community.mysql.*`. Every module by its full name.
- Every account task and the removal of `test` set `sql_log_bin: false`.
- Every task that receives a password sets `no_log: true`.
- Passwords use `plugin: caching_sha2_password`, `plugin_auth_string: <password as string>` and
  `salt: "{{ (<account name> ~ '@' ~ inventory_hostname) | hash('sha1') }}"` cut to 20 characters.
- No deprecation warnings, `ansible-lint --strict --offline` clean on profile `production`.
- Registered and internal variables start with `__mysql_`.
- Only this repository changes. Containers and images from a test run are removed by the script.

## Review Focus

1. A playbook that replaces `mysql_config` and sets no `mysqld.socket`: the role still connects.
2. A root password with a space, `#` or `"`, or one written as a bare number: login works, also for
   the `mysql` client that reads `/root/.my.cnf`.
3. A server set up by the old role, with root on `mysql_native_password`: the next run converts it
   without losing access.
4. `mysql_server_install: false`: only the client is installed and no root password is needed.
5. `--check` on a configured primary and replica: it succeeds and reports no change.

## Files

| File | Responsibility |
|---|---|
| `tests/run.sh`, `tests/lint.sh` | the two entry points, used locally and in CI |
| `tests/Dockerfile`, `tests/compose.yml` | systemd hosts `primary`, `replica`, `bare`, `mariadb` |
| `tests/inventory.yml`, `tests/test.yml`, `tests/verify.yml` | hosts and settings, the play, the checks |
| `tests/roles/mysql` | symlink to `../..`, so the play always tests this checkout |
| `tests/requirements.txt` | `ansible==14.2.0`, `ansible-lint==26.11.1` |
| `tasks/checks.yml` | refusals before any change |
| `tasks/package.yml`, `files/mysql.asc` | repository, key, packages |
| `tasks/configuration.yml` | `my.cnf`, restart, accounts, login file |
| `tasks/replication.yml` | replication users and replica setup |
| `vars/main.yml` | `__mysql_socket` |
| `.github/workflows/ci.yml`, `README.md` | CI and documentation |

---

### Task 1: Test script and the role

**Depends on:** nothing

**Files:**
- Create: everything under `tests/` in the table, `tasks/checks.yml`, `vars/main.yml`,
  `files/mysql.asc`, `meta/requirements.yml`, `.ansible-lint`
- Modify: `tasks/main.yml`, `tasks/package.yml`, `tasks/configuration.yml`, `defaults/main.yml`,
  `tasks/replication.yml`, `handlers/main.yml`, `meta/main.yml`, `templates/*.j2`
- Delete: `tests/inventory`

**Interfaces:**
- Produces: `tests/run.sh <image>`, exit 0 only when every case passes; `tests/lint.sh`;
  `__mysql_socket`; handler `Restart MySQL`, listening to `mysql_restart`; module defaults for
  `group/ansible.mysql.all` with `login_unix_socket: "{{ __mysql_socket }}"`.

- [x] **Step 1: Write the containers.** One image built from `ARG BASE` with `systemd`,
  `systemd-sysv`, `dbus`, `python3`, `ca-certificates` and without `/usr/sbin/policy-rc.d`; command
  `/sbin/init`, `privileged: true`, `cgroup: private`, tmpfs on `/run` and `/run/lock`. Debian runs
  as `linux/amd64` unless `PLATFORM` says otherwise, Ubuntu on the native platform. Connection
  `community.docker.docker`.

- [x] **Step 2: Write the inventory.** Group `servers` holds `primary` and `replica`. The replica
  reads the replication user from its own variables, as today, so it is set for the group.

  ```yaml
  servers:        # group
    mysql_replication_user: [{name: repl, password: 'repl#{{ rotation | default(1) }}'}]
  mariadb:        # so that only the MariaDB check can stop this host
    mysql_root_password: unused
  primary:        # mysql_config replaced whole; the client is not told the socket
    mysql_role: master
    mysql_root_password: 'pri #{{ rotation | default(1) }} "x"'
    mysql_config:
      mysqld: {socket: /var/run/mysqld/primary.sock, bind-address: 0.0.0.0}
  replica:
    mysql_role: slave
    mysql_replication_master: primary
    mysql_root_password: 123456789
    mysql_config:
      client: {socket: /var/run/mysqld/replica.sock}
      mysqld: {socket: /var/run/mysqld/replica.sock, server-id: 2}
  bare: {}        # the role's default mysql_config, first refused, then a standalone server
  ```

  Each service sets its
  `hostname` to its own name. The Compose project is `mysql-role-<image name and tag>`, passed to
  the inventory for the container names, so runs of two images never share containers.

- [x] **Step 3: Write `tests/verify.yml`.** On every server in the run unless noted; the replication
  checks are a play for `servers` only, so `--limit bare` leaves them out:
  - `systemctl is-active mysql` is `active`; on `bare` `@@key_buffer_size` is `16777216`,
    `@@bind_address` is `127.0.0.1` and `@@max_connections` is `77`.
  - `mysql --socket=<its socket> -NBe 'select 1'` works through `/root/.my.cnf`; with
    `--defaults-file=/etc/mysql/my.cnf -uroot` and `MYSQL_PWD` set, the right password works and
    `wrong` fails with `ERROR 1045`.
  - The hosts of `root` are exactly `localhost` on `replica` and `bare`, and on `primary`
    `localhost` in the first check and `127.0.0.1`, `::1` and `localhost` after step 2 of the
    script. Each has plugin `caching_sha2_password`. There is no account with an empty name, no `root@<hostname>` and no
    database `test`. `/root/.my.cnf` has mode `0600`.
  - Replication: insert a new row with a unique value into `check_repl.marker` on `primary`; wait
    until `replica` returns that value (30 seconds at most); only then `show replica status` has
    `Replica_IO_Running: Yes`, `Replica_SQL_Running: Yes` and `Source_SSL_CA_File:
    /etc/mysql/replication-source-ca.pem`. Root login on `replica` is checked after this.
  - From `replica`, a new TLS connection to `primary` as `repl` with the current replication
    password works. The running replication connection would hide a password that never changed.

- [x] **Step 4: Write `tests/run.sh`.** `set -euo pipefail`; a trap removes the containers, the
  network and the built images. Every Ansible run is appended to one log. In this order:
  1. Run the play on `servers`; run it again and require `changed=0` and `failed=0` for both hosts;
     run it with `--check` and require the same; run `verify.yml`.
  2. Give `primary` what the role must clean up or convert, in one session that starts with `set
     sql_log_bin = 0`: an account `''@localhost`, `root@primary`, a database `test`, and
     `root@127.0.0.1` and `root@::1` with the current password. On Ubuntu the three local root
     accounts use `mysql_native_password`, as the old role left them; 8.4 cannot do that.
  3. Run the play with `-e rotation=2`, then `verify.yml` with `-e rotation=2`.
  4. Run the play twice on `primary` with `mysql_service_state=stopped` and
     `mysql_config={"mysqld": {"bind-address": "0.0.0.0"}}`; after each run `systemctl is-active
     mysql` is `inactive`.
  5. On `bare`, run without a root password: the run fails with `mysql_root_password must be set`
     and `mysql-server` is not installed. Then with `mysql_server_install=false`: it succeeds,
     `mysql --version` works and `mysql-server` is still not installed. Then write
     `/etc/mysql/conf.d/test.cnf` with `max_connections = 77` under `[mysqld]`, which the default
     config must still read, and run the play twice with a root password: the second run has
     `changed=0`. Run `verify.yml` with `--limit bare`.
  6. On `mariadb`, install `mariadb-server` first: the run fails with `MariaDB is installed` and
     `mariadb-server` is still installed.
  7. Fail when the log contains `DEPRECATION WARNING`.

- [x] **Step 5: Write `tests/lint.sh`.** `ansible-playbook -i tests/inventory.yml tests/test.yml
  --syntax-check` and `ansible-lint --strict --offline`; fail on `DEPRECATION WARNING` in either.

- [x] **Step 6: Run both and see them fail.** Expected: `lint.sh` and `run.sh ubuntu:24.04` stop at
  `ansible.builtin.include ... has been removed`. Commit as "Add tests that run the role on real
  systems".

- [x] **Step 7: Write the checks** in `tasks/checks.yml`, tagged `package` and `configuration`:
  the three refusals from the spec, with `ansible.builtin.assert`. MariaDB is found with
  `dpkg-query -W -f '${db:Status-Status}' mariadb-server`, which must print `installed`; it runs in
  check mode too and never reports a change. The password check only applies with
  `mysql_server_install`.

- [x] **Step 8: Write the packages** in `tasks/package.yml`, tagged `package`. Repository on Debian:
  name `mysql`, URI `https://repo.mysql.com/apt/debian/`, suite from
  `ansible_facts['distribution_release']`, component `mysql-8.4-lts`, architecture `amd64`,
  `signed_by` with the text of `files/mysql.asc`, `install_python_debian: true`. The key is
  `https://repo.mysql.com/RPM-GPG-KEY-mysql-2025`; compare its fingerprint with the spec before
  committing it. Then one task for `mysql-server` with `python3-pymysql` and one for
  `mysql-client`: `=<version>` and state `present` when a version is set, otherwise the
  `pkg_state`. `cache_valid_time` is `0` when the repository changed, else `3600`.

- [x] **Step 9: Write the configuration** in `tasks/configuration.yml`, tagged `configuration`, in
  this order: `my.cnf` with the restart handler; `flush_handlers`; service `started`; read the
  `root` hosts among `127.0.0.1`, `::1`, `localhost` with `mysql_query` (`check_mode: false`), with
  `localhost` sorted last; set the password for those hosts in that order, because the role itself
  logs in as `root@localhost` with the old password until the login file is written; write
  `/root/.my.cnf`; remove anonymous users for `localhost` and the hostname; remove `root@<hostname>`
  unless the hostname is `localhost`; remove `test`. `__mysql_socket` is
  `mysql_config.mysqld.socket`, or `/var/run/mysqld/mysqld.sock` when any part of that is missing.
  The service task with `mysql_service_state` stays last in `tasks/main.yml`.

- [x] **Step 10: Update defaults, templates, handler and meta** as the spec's table and its
  Metadata section say. `mysql_*_pkg_version` default to `""`. `mysql_root_password` appears in
  `defaults/main.yml` only as a comment. In `my.cnf.j2` only null and the empty string give a bare
  key. In `root_my.cnf.j2` values stand between double quotes.

- [x] **Step 11: Write replication on the primary** in `tasks/replication.yml`. With `mysql_role ==
  'master'`, create each `mysql_replication_user` for host `%` with `*.*:REPLICATION SLAVE`.

- [x] **Step 12: Write replication on the replica.** With `mysql_role == 'slave'`, read `getreplica`
  (`check_mode: false`). Only when `Is_Replica` is false and `mysql_replication_master` is defined:
  1. On the primary (`delegate_to: "{{ mysql_replication_master | default(inventory_hostname) }}"`,
     because Ansible resolves `delegate_to` before `when`), read the socket from the last
     `--socket=` line of `my_print_defaults mysqld`, or the role's default without one. It can differ
     from the replica's, so the delegated modules use this one and not `__mysql_socket`. Then read
     `@@datadir` and `@@ssl_ca` with `mysql_query`.
  2. Read `getprimary` there. Fail with a clear message when `Is_Primary` is false or `@@ssl_ca` is
     empty or `NULL`.
  3. Read the CA file there with `slurp`; a relative `@@ssl_ca` is below `@@datadir`. Write it to
     `/etc/mysql/replication-source-ca.pem` on the replica, root, `0644`.
  4. `changereplication` with the primary's file and position, the first replication user,
     `primary_ssl: true` and `primary_ssl_ca`; then `startreplica`. Both with
     `fail_on_error: true`.

- [x] **Step 13: Run `tests/lint.sh`,** then `tests/run.sh ubuntu:24.04`, then `tests/run.sh
  debian:13`, one after the other. Expected: all three exit 0.

- [x] **Step 14: Prove the safety cases can fail.** On Ubuntu, one change at a time, restored after:
  without `sql_log_bin: false` on the replication user task, without `primary_ssl_ca`, and without
  the MariaDB check, `run.sh` must fail in the case that covers it.

- [x] **Step 15: Check the ARM refusal once by hand,** because CI has no ARM Debian:
  `PLATFORM=linux/arm64 tests/run.sh debian:13` stops with `Oracle has no MySQL packages for this
  architecture` and nothing is installed.

- [x] **Step 16: Commit** as "Run on current Ansible, Ubuntu 24.04 and Debian 13".

### Task 2: CI and README

**Depends on:** Task 1 (`tests/run.sh` and `tests/lint.sh` pass)

**Files:**
- Create: `.github/workflows/ci.yml`
- Modify: `README.md`

- [x] **Step 1: Write the workflow.** On `pull_request` and on `push` to `master`; `permissions:
  contents: read`; runner `ubuntu-24.04`; Python 3.13; `pip install -r tests/requirements.txt`. Job
  `lint` runs `tests/lint.sh`. Job `test` runs `tests/run.sh ${{ matrix.image }}` for `ubuntu:24.04`
  and `debian:13`, with `fail-fast: false` and a 30-minute limit. Pinned actions:
  - `actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1`, with
    `persist-credentials: false`
  - `actions/setup-python@6d4fd22b20465ccc0f7354476588e8df7c9ca0e0 # v7.1.0`

- [x] **Step 2: Write the README.** Requirements (ansible-core 2.21, `ansible.mysql`, Ubuntu 24.04
  or Debian 13 on x86-64); all variables with defaults; a server example and a primary with replica
  example, including `bind-address` and `server-id`; "Upgrading" with the spec's table and the
  `mysql_config` names MySQL now refuses; notes on the key's expiry on 2027-10-23, on setting
  `mysql_replication_user` on the replica too and changing its password there by hand, and on a
  backslash in the root password, which the client and Ansible read differently; how to run the
  tests.

- [x] **Step 3: Check it.** `tests/lint.sh` exits 0 with the workflow in place. Every variable in
  `defaults/main.yml` and every row of the spec's table is in the README.

- [x] **Step 4: Commit** as "Run the tests on every pull request and document the changes".
