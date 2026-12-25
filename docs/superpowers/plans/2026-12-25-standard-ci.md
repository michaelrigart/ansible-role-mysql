# Standard CI for the mysql role

> **For agentic workers:** the line's own session does these tasks in order (superpowers:executing-plans);
> they are small and build on each other. Steps use checkboxes for tracking.

**Goal:** the mysql role runs the standard CI, loses no check, and is ready to publish from a tag.

**Architecture:** `ci.yml` calls only `tests/lint.sh` and `tests/run.sh <image>`. `run.sh` stays the one
host-side script: it drives four systemd containers with playbooks over the Docker connection, so there
is no `tests/cases.sh`.

**Tech stack:** GitHub Actions, bash, Docker Compose, ansible 14.7.0 (ansible-core 2.21.7),
ansible-lint 26.11.1.

**Spec:** [One standard CI and Galaxy release for the 26 roles](https://github.com/michaelrigart/ansible-role-aliases/blob/609a894b6ab9e0be755699931f11b58093425dab/docs/superpowers/specs/2026-12-25-standard-ci-design.md)
in `michaelrigart/ansible-role-aliases`, step 4

**Status:** Implemented by the pull request from `feat/standard-ci`; Task 4 finishes on that pull request

## Global constraints

- `.github/workflows/ci.yml`, `tests/lint.sh` and `.ansible-lint` equal those of `feat/standard-ci` in
  aliases, or of its `main` once merged, byte for byte. This role has no allowed difference.
- Pins, exactly: `ansible-core==2.21.7`, `ansible-lint==26.11.1`, `cryptography==50.0.2` and
  `ansible==14.7.0`. The tests need `community.docker` and `ansible.mysql` from the last one.
- `tasks`, `handlers`, `templates`, `defaults`, `files` and `vars` do not change. If the role itself fails
  under the newer Ansible, that is parked for Michael with the cause.
- No assertion in `tests/run.sh` or `tests/verify.yml` changes.
- The AppArmor profile is touched only in GitHub Actions, never on a developer's machine.
- Nothing in this plan pushes a tag.

## Task 1: Files where the shared lint expects them

**Depends on:** nothing

**Files:** rename `tests/inventory.yml` to `tests/inventory/hosts.yml`, `tests/compose.yml` to
`tests/container/compose.yml` and `tests/Dockerfile` to `tests/container/Dockerfile`; modify
`tests/run.sh`, `tests/requirements.txt`; copy `tests/lint.sh` and `.ansible-lint`

The shared `lint.sh` treats every YAML file directly in `tests/` as a playbook and reads the inventory at
`tests/inventory`. A folder there keeps the `.yml` name, so `ansible-lint` still checks the inventory.

- [x] **Step 1:** Copy `lint.sh` and `.ansible-lint`, set the four pins, and run `tests/lint.sh` before
  anything moves: it fails.
- [x] **Step 2:** Move the three files. In `run.sh`, export `COMPOSE_FILE=container/compose.yml` and use
  `-i inventory`.
- [x] **Step 3:** `tests/lint.sh` exits 0 with `Profile 'production' was required, and it passed`. The
  syntax check lists `test.yml` and `verify.yml`, and `ansible-inventory -i tests/inventory --graph` shows
  the same hosts and groups as before the move.
- [x] **Step 4:** Commit: `Lint the tests with the shared settings`

## Task 2: The workflow

**Depends on:** Task 1

**Files:** modify `tests/run.sh`; copy `.github/workflows/ci.yml`

- [x] **Step 1:** In `run.sh`, before the containers start and only when `GITHUB_ACTIONS` is `true`, run
  `sudo apparmor_parser --remove /etc/apparmor.d/usr.sbin.mysqld`. The workflow's comment on why moves
  along.
- [x] **Step 2:** With stand-ins for `sudo` and `docker` first on the `PATH`: `GITHUB_ACTIONS=true` calls
  `sudo` with exactly that command before the first `docker` call, a failing `sudo` stops the script, and
  without the variable `sudo` is never called.
- [x] **Step 3:** Copy `ci.yml`. `tests/lint.sh` passes, and `git hash-object` gives the same id as in
  aliases for all three copied files.
- [x] **Step 4:** Commit: `Run the standard CI and publish from a version tag`

## Task 3: Metadata and README

**Depends on:** nothing

**Files:** modify `meta/main.yml`, `README.md`

- [x] **Step 1:** Add `namespace: michaelrigart` as the first key of `galaxy_info`, and use
  `michaelrigart.mysql` in the README's example.
- [x] **Step 2:** Galaxy's importer 0.4.45, in scratch, loads the role: name `mysql`, namespace
  `michaelrigart`, no error. `MichaelRigart.` appears nowhere in `README.md`, `meta` or `tests`.
- [x] **Step 3:** `tests/lint.sh` passes.
- [x] **Step 4:** Commit: `Publish under the michaelrigart namespace`

## Task 4: Review and pull request

**Depends on:** Tasks 1 to 3

- [ ] **Step 1:** Fetch aliases and compare the three copied files again. If they changed, copy them and
  repeat the checks of Tasks 1 and 2.
- [ ] **Step 2:** The final review of the whole branch, then Codex's pre-merge review. Both approve.
- [ ] **Step 3:** Push the branch and open the PR with the table below and a link to the spec. `lint`, both
  `role` jobs and `ci` are green; `publish` is skipped. For this change the role's tests run
  only here.
- [ ] **Step 4:** Push one commit that breaks an assertion in `tests/verify.yml` (it expects the event
  scheduler to be `ON`). Both `role` jobs and `ci` turn red, and the log of each `role` job shows that
  the task `The replica's event scheduler is off, as configured` stopped the run and that `tests/run.sh`
  exited non-zero there. Then put the branch back on the reviewed head with `--force-with-lease`, and
  wait for green.
- [ ] **Step 5:** The PR is on hold until aliases is published and the copied files still equal those on its
  `main`. Published means a green `publish` job of its `v1.0.0` tag, or of `v1.0.1` if the first one failed
  because of the workflow (decision 2 of the spec's mandate).

## Old and new

| Today | Where it runs now |
|---|---|
| Syntax check of `tests/test.yml` | `tests/lint.sh`, every playbook in `tests/`, so `verify.yml` too |
| `ansible-lint`, profile `production`, strict, offline | the same, set in `.ansible-lint` |
| No deprecation warning in either | the same |
| `tests/run.sh` for `ubuntu:24.04` and `debian:13` | the same, every case unchanged |
| No deprecation warning in any run of the role | the same, in `tests/run.sh` |
| The runner's AppArmor profile for MySQL is removed first | `tests/run.sh`, only in GitHub Actions |
| `ansible` 14.2.0 | `ansible` 14.7.0 with ansible-core 2.21.7 |
| On pull requests and pushes to `main` | the same, and on version tags |
