Ansible MySQL Role
==================

Installs and configures a MySQL server and client on Ubuntu 24.04 and Debian 13.

| System | MySQL | Source |
|---|---|---|
| Ubuntu 24.04 | 8.0 | Ubuntu |
| Debian 13, x86-64 only | 8.4 LTS | Oracle's apt repository, which the role adds |

Debian itself only packages MariaDB. The role stops when `mariadb-server` is installed, because
installing MySQL would remove it and start MySQL on its data directory.

Requirements
------------

- ansible-core 2.21 or newer
- The `ansible.mysql` collection, version 5. The `ansible` package contains it. Otherwise:
  `ansible-galaxy collection install 'ansible.mysql:>=5.0.0,<6.0.0'`
- A host that runs systemd
- On Debian: the `ca-certificates` package on the host, because Oracle's repository uses HTTPS

Role Variables
--------------

| Variable | Default | Meaning |
|---|---|---|
| `mysql_root_password` | none | Root password. Required for a server. |
| `mysql_server_install` | `true` | Install and configure the server |
| `mysql_server_pkg_version` | `""` | Exact package version, for example `8.0.46-0ubuntu0.24.04.6` |
| `mysql_server_pkg_state` | `present` | `present` or `latest`, when no version is set |
| `mysql_client_install` | `true` | Install the client |
| `mysql_client_pkg_version` | `""` | Exact package version |
| `mysql_client_pkg_state` | `present` | `present` or `latest`, when no version is set |
| `mysql_service_state` | `started` | State of the service when the role is done |
| `mysql_service_enabled` | `true` | Start MySQL at boot |
| `mysql_config` | see `defaults/main.yml` | Sections and settings of `/etc/mysql/my.cnf` |
| `mysql_root_config` | see `defaults/main.yml` | Sections and settings of `/root/.my.cnf` |
| `mysql_role` | not set | `master` or `slave`. Leave it out for a standalone server. |
| `mysql_replication_user` | `[]` | List of replication users with `name` and `password`. Set it on the primary and on the replicas; a replica uses the first one. |
| `mysql_replication_master` | not set | On a replica: the primary's inventory name, which the replica must also be able to connect to |

- Setting `mysql_config` replaces the whole default, so copy what you want to keep. `true` and `false`
  are written as `ON` and `OFF`.
- With `super_read_only` on, MySQL refuses account changes. Add it to a new replica after the first
  run, and turn it off to change the root password.
- With `mysql_service_state: stopped`, every run starts MySQL to configure it and stops it again.
- The root password must be printable ASCII, without `\` and without both `'` and `"`: the `mysql`
  client and Ansible read those differently from `/root/.my.cnf`.
- `--check` needs a server that is already installed and running.
- On Ubuntu, AppArmor only lets MySQL use the socket names it knows. Another name needs a rule in
  `/etc/apparmor.d/local/usr.sbin.mysqld`.

Examples
--------

A standalone server:

```yaml
- hosts: databases
  become: true
  roles:
    - role: michaelrigart.mysql
      vars:
        mysql_root_password: "{{ vault_mysql_root_password }}"
```

A primary and a replica. Run the play on both, or on the primary first:

```yaml
# group_vars/mysql.yml
mysql_root_password: "{{ vault_mysql_root_password }}"
mysql_replication_user:
  - name: replication
    password: "{{ vault_mysql_replication_password }}"

# host_vars/db1.example.com.yml
mysql_role: master
mysql_config:
  mysqld:
    bind-address: 0.0.0.0
    server-id: 1

# host_vars/db2.example.com.yml
mysql_role: slave
mysql_replication_master: db1.example.com
mysql_config:
  mysqld:
    bind-address: 127.0.0.1
    server-id: 2
```

- A new replica starts at the primary's current position. The role copies no existing data.
- The role waits up to 30 tries for a new replica to connect, and fails if it does not. Later runs do
  not check it again: after fixing the cause, run `START REPLICA` on the replica if it has given up.
- The replication password must be printable ASCII without `'` and `\`, and at most 32 characters.
- The replica connects over TLS and only accepts a server signed by the primary's own certificate
  authority, which the role copies to `/etc/mysql/replication-source-ca.pem`.
- A primary that this role does not manage needs `python3-pymysql` and a root login over the socket.
- The role leaves a configured replica alone. After changing the replication password, set it on the
  replica yourself:

  ```sql
  STOP REPLICA IO_THREAD;
  CHANGE REPLICATION SOURCE TO SOURCE_USER = 'replication', SOURCE_PASSWORD = '...';
  START REPLICA IO_THREAD;
  ```

Upgrading from the previous version
-----------------------------------

Change these passwords first, because the role refuses them: a root password with `\`, with both `'`
and `"`, or with anything but printable ASCII, and a replication password over 32 characters.

Before the first run, turn on TLS on every replica that you configured by hand. The replication user
changes to `caching_sha2_password`, which refuses a replica without TLS the next time it connects:

```sql
STOP REPLICA;
CHANGE REPLICATION SOURCE TO SOURCE_SSL = 1;
START REPLICA;
```

That encrypts the connection but does not check who answers. To check that too, copy the primary's
`/var/lib/mysql/ca.pem` to the replica, for example into `/etc/mysql/`, and add
`SOURCE_SSL_CA = '<path>'` to the second line.

| What | Before | Now |
|---|---|---|
| `mysql_root_password` | `123456789` | no default, required for a server |
| `mysql_server_pkg_state`, `mysql_client_pkg_state` | `installed` | `present`; Ansible no longer accepts `installed` |
| Password method | `mysql_native_password` | `caching_sha2_password`, for root and the replication users. Old clients may not support it. |
| `root@127.0.0.1` and `root@::1` | created | updated if they exist |
| MariaDB on the host | replaced by MySQL | the role stops |
| Replica | configured, never started | configured over verified TLS, and started |
| Account changes | in the binary log | not in the binary log, because they can stop a replica |
| MySQL modules | part of Ansible | in the `ansible.mysql` collection |
| Values in `/root/.my.cnf` | written as they are | written in quotes. Remove quotes you added yourself in `mysql_root_config`. |
| Restart after a change to `my.cnf` | at the end of the play | during the role. With a server, other waiting handlers run then too, and again before the service state is set |
| `0`, `true` and `false` in `mysql_config` | no value, `True`, no value | `0`, `ON`, `OFF` |

These settings changed in the default `mysql_config`. If you set your own `mysql_config`, change them
there too, because MySQL does not start with a name it does not know:

| Old setting | Now | Refused by |
|---|---|---|
| `key_buffer` in `mysqld` | `key_buffer_size` | 8.0 and 8.4 |
| `myisam-recover` | `myisam-recover-options` | 8.0 and 8.4 |
| `query_cache_limit`, `query_cache_size` | removed | 8.0 and 8.4 |
| `expire_logs_days: 10` | `binlog_expire_logs_seconds: 864000` | 8.4 |
| `thread_stack: 192K` | removed | not refused, but too small for stored procedures nested five deep |
| `lc-messages-dir` | removed; 8.4 uses another path | not refused, but logs an error on 8.4 |
| `isamchk` section | `myisamchk` | not refused, but no longer used |

Oracle's signing key
--------------------

`files/mysql.asc` is Oracle's key for its apt repository, with fingerprint
`BCA4 3417 C3B4 85DD 128E C6D4 B7B3 B788 A8D3 785C`. It expires on 2027-10-23. After that date the
role needs the renewed key from <https://repo.mysql.com/>.

Tests
-----

The tests need Docker and run the role on real systemd containers:

```sh
pip install -r tests/requirements.txt
tests/lint.sh
tests/run.sh ubuntu:24.04
tests/run.sh debian:13
```

License
-------

GPLv3

Author Information
------------------

Michaël Rigart <michael@netronix.be>
