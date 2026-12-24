# Modernize the MySQL role

**Status:** Implemented in [#1](https://github.com/michaelrigart/ansible-role-mysql/pull/1)
**Sign-off:** Michaël Rigart, 2026-12-24: "I follow your recommendations"
**Size:** about 350 lines of non-test code, added plus deleted: `tasks/` is rewritten (about 125
lines today); `defaults/`, `handlers/`, `meta/` and `templates/` change in part; one workflow is
new. The tests come on top.

## Summary

- **Goal:** the role installs and configures a working MySQL on Ubuntu 24.04 and Debian 13 with
  ansible 14.2 (ansible-core 2.21).
- **Done when:** real runs on both systems pass and change nothing the second time, a replica
  replicates, syntax check and lint are clean, and GitHub Actions runs all of it on every PR.
- **Your choices:** Ubuntu keeps its own MySQL 8.0 and Debian 13 gets 8.4 LTS from Oracle's
  repository; there is no default root password any more; replication is repaired; CI runs the role
  for real.
- **New since your answers:** the role stops when MariaDB is installed, because installing MySQL
  over it removes MariaDB without asking and leaves MySQL on MariaDB's data directory. Account
  changes no longer replicate, because they break the replica.

## Mandate

- **Goal.** The role installs and configures a working MySQL on Ubuntu 24.04 and Debian 13 with
  ansible 14.2, and keeps its public variables and behaviour unless the current OS forces a change.
- **Done when.**
  1. `tests/run.sh ubuntu:24.04` and `tests/run.sh debian:13` pass: they cover the cases under
     Tests.
  2. `ansible-playbook --syntax-check` and `ansible-lint --strict` pass, and neither they nor the
     real runs print a deprecation warning.
  3. A GitHub Actions workflow runs 1 and 2 on every PR and is green on this one.
  4. The README names every changed variable and behaviour.
- **May touch.** Everything in `michaelrigart/ansible-role-mysql`, on `feat/modernize`. No other
  repository, and not `master`.
- **Increments.** One.
- **Dependencies.**
  - `ansible.mysql` 5.x, <https://galaxy.ansible.com/ui/repo/published/ansible/mysql/> (5.1.0 is in
    ansible 14.2).
  - For tests and CI: `ansible` 14.2.0, <https://pypi.org/project/ansible/>, and `ansible-lint`
    26.11.1, <https://pypi.org/project/ansible-lint/>.
  - `actions/checkout` and `actions/setup-python`, <https://github.com/actions>, latest release,
    pinned by commit.
  - Oracle's MySQL apt repository, `https://repo.mysql.com/apt/debian`, on Debian hosts.
  - From the distribution, on managed hosts: `python3-pymysql`, and `python3-debian` on Debian.
  - The official `ubuntu:24.04` and `debian:13` images, for the tests.
- **Pre-authorised actions.** None.
- **Decisions I expect to make without you.**
  1. A lint rule that would force renaming a public variable: I skip that rule for that line.
  2. Another default setting that 8.0 or 8.4 refuses or reports as an error: I rename or drop it and
     list it in the README.
  3. A container problem that cannot happen on a real server: I fix the test setup, not the role.
  4. Oracle's repository being unreachable during a CI run: I rerun, and do not weaken the test.

## What is wrong today

Checked against the code and in throwaway containers on 2026-12-24.

- The role does not parse: `include` is gone from ansible-core.
- `community.mysql` is deprecated and only redirects to `ansible.mysql`, with a warning per module.
- MySQL 8.0 refuses to start with the role's default config: `key_buffer`, `myisam-recover`,
  `query_cache_limit` and `query_cache_size` are unknown variables. On 8.4, `lc-messages-dir`
  points at a directory that does not exist there.
- Debian 13 has no MySQL package. `default-mysql-server` is MariaDB 11.8.
- A new replica can never be configured: a condition uses `mysqld_role` instead of `mysql_role`,
  `delegate_to` uses a variable that is undefined on the primary, and nothing starts replication.
- MySQL 8.4 has `mysql_native_password` switched off, which is what the module's `password` option
  uses there.
- `tests/test.yml` names the role `../../ansible-role-mysql`, so in any other checkout it tests the
  wrong directory.

## Design

### Packages

- **Ubuntu:** `mysql-server` and `mysql-client` from Ubuntu itself (8.0). Upstream support for 8.0
  ended in April 2026, so security fixes come from Ubuntu.
- **Debian:** the same packages from Oracle's repository, component `mysql-8.4-lts`, added with
  `ansible.builtin.deb822_repository`, which installs the `python3-debian` it needs. The apt cache
  is refreshed when the repository was just added.
- **Signing key:** Oracle's public key (`BCA4 3417 C3B4 85DD 128E C6D4 B7B3 B788 A8D3 785C`) ships
  in `files/` and is written into the source entry, so a run trusts the key reviewed in this
  repository and not whatever the server sends. It expires on 2027-10-23. Then the role needs
  Oracle's renewed key, which the README says.
- **Python:** `python3-pymysql` replaces `python-mysqldb`. It is also installed when a server
  version is pinned, which the role forgot.
- The four install tasks become two, server and client. A pinned version is installed as `present`,
  otherwise `mysql_*_pkg_state` applies.

### Checks before anything is installed

The role stops with a clear message, before it changes the host, when one of these holds. The first
runs exactly when the configuration part does, which is what sets the password. A run that leaves
that part out, with `--tags package` or `--skip-tags configuration`, needs no password: it installs
MySQL as the package sets it up, where root can only log in over the local socket. The other two run
whatever tags are chosen.

1. `mysql_server_install` is on and `mysql_root_password` is not set, empty or unusable (see
   Decisions made without you).
2. `mariadb-server` is installed. In a test on Debian 13, `apt` removed MariaDB 11.8 without asking
   and MySQL 8.4 was set up on MariaDB's data directory.
3. The host is Debian and not x86-64. Oracle publishes no ARM packages.

### Configuration

- **Order:** write `my.cnf`, restart if MySQL started before the file last changed, make sure it
  runs, then handle accounts. The configured socket is then the active one, also on a first run or
  when it changes. Comparing times also catches a restart that an interrupted run never did.
- **Connection:** every module connects over the unix socket from `mysql_config.mysqld.socket`, or
  `/var/run/mysqld/mysqld.sock` when that is not set. A fresh server only accepts root that way.
- **`mysql_service_state`** is applied last, after every restart. With `stopped`, each run starts
  MySQL to configure it and stops it again, and reports both. A run that fails halfway can leave
  MySQL running, like any other unfinished step; the next good run stops it.
- **Root password:** set for the root accounts that exist among `localhost`, `127.0.0.1` and `::1`.
  Current MySQL creates only `localhost`; creating the others would add root accounts without any
  privileges. A root account for another host is left alone, as today.
- **Authentication:** passwords use `caching_sha2_password`, MySQL's default since 8.0. The module
  needs a fixed salt to see that a password has not changed, so the salt is the first 20 characters
  of a SHA-1 of the user name and the inventory hostname: stable, and different between users and
  hosts. The root accounts of one server share a password, and so a salt.
- **`/root/.my.cnf`** is written directly after the password changes, so a later failure cannot
  leave the role without a working login. If a run stops between the two, the next one logs in with
  `mysql_root_password` and writes the file. Values are quoted: an unquoted `#` cuts a password
  short. A value with a `"` gets single quotes, for the same reason.
- **Binary log:** account changes and the removal of `test` are not written to it. Each host manages
  its own; otherwise a new root password on the primary overwrites the replica's, and changing an
  account the replica does not have stops replication.
- **Secrets:** tasks that handle a password use `no_log`, because the module does not hide it.
- **`/etc/mysql/my.cnf`:** the template writes `0` as a value, and `true` and `false` as `ON` and
  `OFF`. Today `nice: 0` becomes a bare `nice`, and `event_scheduler: true` becomes `True`, which
  MySQL refuses.
- **Restart handler:** gets a new name but still listens to `mysql_restart`. The role runs waiting
  handlers right after writing `my.cnf`, and again right before it applies `mysql_service_state`, so
  that none can undo that state, also in a run with only the tag `service`.
- The separate `FLUSH PRIVILEGES` goes: the module uses account statements, which work at once.
- Removing anonymous users, `root@<hostname>` and the `test` database stays, except that a host
  named `localhost` keeps `root@localhost`: today the role would delete its only root account.

### Replication

- `mysql_role` keeps the values `master` and `slave`.
- On the primary, the replication users are created with `REPLICATION SLAVE`.
- On a replica that is not configured yet, the role reads the primary's log position, points the
  replica at it over TLS, starts replication and waits until it is connected. It fails with a clear
  message when binary logging is off on the primary or the replica cannot connect.
- `caching_sha2_password` needs TLS, and hands the password to whoever answers. So the role copies
  the primary's CA certificate (`@@ssl_ca`, made by MySQL at install) over Ansible's own connection
  to `/etc/mysql/replication-source-ca.pem`, and the replica accepts only a server signed by it.
- A replica that is already configured is left alone, also when it is stopped or broken. After a
  change of the replication password, the replica needs the new one by hand, as today.
- As today, the role copies no data: a replica starts from the primary's current position.

### Metadata and docs

- `meta/main.yml`: the description says PostgreSQL today. Platforms become Ubuntu noble and Debian
  trixie, `categories` becomes `galaxy_tags`, and `min_ansible_version` is `2.21`, the version CI
  tests.
- There is no `meta/requirements.yml` (see Decisions made without you); the README names
  `ansible.mysql`.
- The README gets the requirements, all variables with their defaults, a replication example, the
  table below, and how to run the tests.

## Changes users see

| What | Before | After | Why |
|---|---|---|---|
| `mysql_root_password` | `123456789` | no default, required for a server | your decision |
| `mysql_*_pkg_state` | `installed` | `present` | `apt` no longer accepts `installed` |
| `key_buffer`, `myisam-recover` | default config | `key_buffer_size`, `myisam-recover-options` | 8.0 refuses the old names |
| `query_cache_limit`, `query_cache_size` | default config | removed | the query cache is gone |
| `expire_logs_days: 10` | default config | `binlog_expire_logs_seconds: 864000` | removed in 8.4 |
| `lc-messages-dir` | default config | removed | the path differs per version, and MySQL knows it |
| `thread_stack: 192K` | default config | removed | stored procedures nested five deep fail with it on 8.0 |
| `isamchk` section | default config | `myisamchk` | `isamchk` no longer exists |
| Password method | `mysql_native_password` | `caching_sha2_password` | switched off in 8.4 |
| `root@127.0.0.1`, `root@::1` | created | updated only if they exist | see Configuration |
| MariaDB on the host | replaced by MySQL | the role stops | protects its data |
| Replica | configured, never started | configured over verified TLS, and started | it never worked |
| Account changes | in the binary log | not in it | they break replicas |
| Collection | none | `ansible.mysql` | the modules left ansible-core |

A playbook that sets its own `mysql_config` must drop the refused names itself; the README lists
them.

## Tests

`tests/run.sh <image>` builds systemd containers from the official image and runs the role from this
checkout. The same script runs on a laptop and in CI, on a primary and a replica together. The two
have different root passwords, and the replica uses a socket path of its own.

1. The first run succeeds and the second changes nothing.
2. MySQL is active and runs with a value from the role's config.
3. Root logs in with the password, which contains a `#`, and is refused with a wrong one.
4. There is no anonymous account and no `test` database, and `/root/.my.cnf` has mode `0600`.
5. A row written on the primary arrives on the replica, which has the primary's CA configured.
6. After new root and replication passwords on the primary, a row written after the change arrives on
   the replica, and only then: replication still runs and the replica's own root password works.
7. With `mysql_service_state: stopped`, MySQL is stopped when the run ends, also the second time.
8. Without a root password a full run fails, and MySQL is not installed.
9. With MariaDB installed the role fails, and MariaDB is still installed.
10. No run prints a deprecation warning.

The workflow has a lint job (syntax check and `ansible-lint --strict`) and one test job per image.
It runs on pull requests and on pushes to `master`, with read-only permissions.

## Decisions made without you

1. **Some passwords are refused.** The root password must be printable ASCII: the Python driver sends
   other characters in another encoding than the one they were set in, and a line break ends the
   value in the login file, so either locks the role out. It must not contain a `\`, or both `'` and
   `"`: the `mysql` client then reads another password from the login file than Ansible does, and a
   backup script that uses the file stops working. A replication password can have at most 32
   characters, because MySQL refuses a longer one on a replica. For a new replica it must also be
   printable ASCII without `'` and `\`: the module puts it into SQL unescaped, and the error can
   print it. Options: refuse them, only document them, or work around the module. Taken: refuse. The
   root password is checked before a run that sets it changes anything, the length on the primary and
   on replicas before an account changes, and the characters before a new replica is set up. A user
   with such a root password must change it before upgrading; the README says so. To reverse: delete
   the checks.
2. **The role waits for a new replica to connect.** `START REPLICA` succeeds even when the replica
   never connects, for example with the same `server-id` on both servers or a primary that listens
   only on `127.0.0.1`. Options: report success anyway, or check once after the setup. Taken: wait up
   to 30 tries, a second apart, then fail with a message that names the primary, what to check
   (`bind-address`, `server-id`, firewall) and MySQL's error if there is one yet; a firewall that
   drops packets gives none for a while. A configured replica is still left
   alone, so later runs do not check it. To reverse: delete the task.
3. **It stays one increment, although the code passes its estimate by half.** About 50 of the lines
   are Oracle's key. The only useful cut is replication in a PR of its own, but the role would then
   not meet items 1 and 2 of "Done when", and the mandate says one increment. To reverse: ask for
   that cut on the PR.
4. **No `meta/requirements.yml`.** The signed design had one that lists `ansible.mysql`. In a role,
   `ansible-galaxy role install` accepts only a list of roles there and fails on a list of
   collections. Options: drop the file, or move it to the repository root, where nothing reads it by
   itself. Taken: drop it; the README says how to install the collection. To reverse: none needed.

## Alternatives rejected

- **MariaDB on Debian 13:** no extra repository, but it is not MySQL and overlaps with the mariadb
  role.
- **Oracle's 8.4 on Ubuntu too:** one version everywhere, but the next run would upgrade existing
  Ubuntu servers, and MySQL cannot go back.
- **Fetching Oracle's key during the run:** the file name contains a year, so an expired key needs a
  role change either way, and each run would trust the download.

## Risks

- **An existing server gets a new password method at the next run.** This touches only root and the
  replication users. A client too old for `caching_sha2_password` can no longer log in as one of
  them. The README says so.
- **Containers are not servers.** AppArmor and a real boot are not covered.
- **Debian depends on Oracle's repository** staying available and on the key being renewed in 2027.
