#!/usr/bin/env bash
# Run the role on systemd containers built from an official image.
set -euo pipefail

image=${1:?usage: tests/run.sh ubuntu:24.04|debian:13}
cd "$(dirname "$0")"

export ANSIBLE_PIPELINING=true
export BASE=$image
export COMPOSE_FILE=container/compose.yml
export COMPOSE_PROJECT_NAME=mysql-role-${image//[^a-z0-9]/-}
if [[ $image == debian:* ]]; then
  export PLATFORM=${PLATFORM:-linux/amd64} # Oracle has no ARM packages
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/mysql-role.XXXXXX")
trap 'docker compose down --rmi all --volumes >/dev/null 2>&1 || true; rm -rf "$work"' EXIT

fail() {
  echo "FAILED: $*" >&2
  exit 1
}

step() {
  printf '\n### %s: %s\n' "$image" "$*"
}

on() {
  local host=$1
  shift
  docker compose exec -T "$host" "$@"
}

play() {
  ansible-playbook -i inventory "$@" 2>&1 | tee "$work/last" | tee -a "$work/all"
}

unchanged() {
  play "$@"
  if grep -Eq '^[a-z]+ +: ok=.* changed=[1-9]' "$work/last"; then
    fail 'a repeated run changed something'
  fi
}

refused() {
  local message=$1
  shift
  if play "$@"; then
    fail "the role ran, but should refuse with: $message"
  fi
  grep -qF "$message" "$work/last" || fail "the role failed without saying: $message"
}

installed() {
  # shellcheck disable=SC2016 # dpkg-query expands this itself
  [[ $(on "$1" dpkg-query -W -f '${db:Status-Status}' "$2" 2>/dev/null || true) == installed ]]
}

if [[ ${GITHUB_ACTIONS:-} == true ]]; then
  # The runner's own MySQL has an AppArmor profile, which also confines mysqld in containers.
  sudo apparmor_parser --remove /etc/apparmor.d/usr.sbin.mysqld
fi

step 'start the containers'
docker compose build --quiet
docker compose up --detach --quiet-pull
for host in primary replica bare mariadb; do
  for _ in {1..180}; do
    state=$(on "$host" systemctl is-system-running 2>/dev/null || true)
    if [[ $state == running || $state == degraded ]]; then continue 2; fi
    sleep 1
  done
  on "$host" systemctl list-jobs --no-pager || true
  fail "$host did not start: $state"
done

step 'refuse to run without a root password'
refused 'mysql_root_password must be set' test.yml --limit bare
for password in 'é' 'a\\b' "a'b\\\"c"; do
  refused 'without a backslash' test.yml --limit bare -e "{\"mysql_root_password\": \"$password\"}"
done
if installed bare mysql-server; then fail 'mysql-server was installed'; fi

step 'install a primary and a replica'
play test.yml --limit servers
unchanged test.yml --limit servers
unchanged test.yml --limit servers --check
play verify.yml --limit servers

step 'take over a server with old accounts, and change the passwords'
plugin=caching_sha2_password
if [[ $image == ubuntu:* ]]; then plugin=mysql_native_password; fi
on primary mysql --socket=/var/run/mysqld/primary.sock <<SQL
set sql_log_bin = 0;
create user ''@localhost;
create user root@primary;
create user root@'127.0.0.1' identified with $plugin by 'pri "#1 x';
create user root@'::1' identified with $plugin by 'pri "#1 x';
alter user root@localhost identified with $plugin by 'pri "#1 x';
create database test;
SQL
on replica rm /root/.my.cnf
started=$(on replica systemctl show mysql --property=ExecMainStartTimestamp --value --timestamp=us+utc)
on replica touch -d "${started%.*}.999999 UTC" /etc/mysql/my.cnf
play test.yml --limit servers -e rotation=2
[[ $(on replica systemctl show mysql --property=ExecMainStartTimestamp --value --timestamp=us+utc) != "$started" ]] \
  || fail 'MySQL did not restart, although my.cnf is newer'
play verify.yml --limit servers -e rotation=2

step 'leave a server stopped, with a configuration that names no socket'
for tags in all configuration; do
  play test.yml --limit primary --tags "$tags" -e rotation=2 \
    -e '{"mysql_service_state": "stopped", "mysql_config": {"mysqld": {"bind-address": "0.0.0.0"}}}'
  [[ $(on primary systemctl is-active mysql || true) == inactive ]] || fail 'MySQL still runs'
done
play test.yml --limit primary --tags service -e test_restart=true -e mysql_service_state=stopped
[[ $(on primary systemctl is-active mysql || true) == inactive ]] || fail 'a waiting restart came last'

step 'install nothing, and then only the client'
play test.yml --limit bare -e mysql_server_install=false -e mysql_client_install=false
if on bare test -e /etc/apt/sources.list.d/mysql.sources; then fail 'the repository was added'; fi
play test.yml --limit bare -e mysql_server_install=false
on bare mysql --version
if installed bare mysql-server; then fail 'mysql-server was installed'; fi

step 'install a standalone server with the default configuration'
on bare sh -c 'umask 022; printf "[mysqld]\nmax_connections = 77\n" > /etc/mysql/conf.d/test.cnf'
play test.yml --limit bare -e mysql_root_password=bare
unchanged test.yml --limit bare -e mysql_root_password=bare
play verify.yml --limit bare -e mysql_root_password=bare
play test.yml --limit bare --tags service

step 'refuse a replication password that MySQL or the module cannot handle'
refused 'at most 32 characters' test.yml --limit bare --tags replication \
  -e '{"mysql_role": "master",
       "mysql_replication_user": [{"name": "repl", "password": "123456789012345678901234567890123"}]}'
for password in "it's-secret" 'it\\s-secret' 'it\ns-secret' 'és-secret'; do
  refused 'without a single quote or a backslash' test.yml --limit bare --tags replication \
    -e "{\"mysql_role\": \"slave\", \"mysql_replication_master\": \"primary\",
         \"mysql_replication_user\": [{\"name\": \"repl\", \"password\": \"$password\"}]}"
  if grep -q 's-secret' "$work/last"; then fail 'the password was printed'; fi
done

step 'fail when a new replica cannot connect, and copy no private key'
on replica sh -c 'cat /var/lib/mysql/ca-key.pem >> /var/lib/mysql/ca.pem'
refused 'The replica cannot connect to replica' test.yml --limit bare --tags replication \
  -e '{"mysql_role": "slave", "mysql_replication_master": "replica",
       "mysql_replication_user": [{"name": "repl", "password": "unknown"}]}'

on bare grep -q 'BEGIN CERTIFICATE' /etc/mysql/replication-source-ca.pem || fail 'no certificate'
if on bare grep -q 'PRIVATE KEY' /etc/mysql/replication-source-ca.pem; then
  fail 'a private key was copied'
fi

step 'refuse to replace MariaDB'
on mariadb sh -c 'apt-get update -qq && DEBIAN_FRONTEND=noninteractive \
  apt-get install -y -qq --no-install-recommends mariadb-server' >/dev/null
refused 'MariaDB is installed' test.yml --limit mariadb
refused 'MariaDB is installed' test.yml --limit mariadb --skip-tags configuration
installed mariadb mariadb-server || fail 'MariaDB was removed'

if grep -q 'DEPRECATION WARNING' "$work/all"; then
  fail 'deprecation warnings'
fi
step 'passed'
