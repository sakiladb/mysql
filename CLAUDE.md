# CLAUDE.md

Maintainer guide for **`sakiladb/mysql`** — a MySQL Docker image preloaded with the
[Sakila](https://dev.mysql.com/doc/sakila/en/) sample database, published to
[Docker Hub](https://hub.docker.com/r/sakiladb/mysql) and
[GitHub Container Registry](https://github.com/sakiladb/mysql/pkgs/container/mysql).

> One of the [`sakiladb`](https://github.com/sakiladb) image family (`postgres`, `mysql`, `mariadb`,
> `sqlserver`, `oracle`, `clickhouse`, `rqlite`). The release machinery in
> [How releases work](#how-releases-work) is **shared across the family** (the reference template
> lives in [`sakiladb/postgres`](https://github.com/sakiladb/postgres)); the build details in
> [How the image is built](#how-the-image-is-built) are **MySQL-specific**. The org-level landing
> page ([github.com/sakiladb](https://github.com/sakiladb)) is rendered from the
> [`sakiladb/.github`](https://github.com/sakiladb/.github) repo (`profile/README.md`); edit it there
> to change the family overview.

## Purpose

These images exist primarily as **test fixtures for the [`sq`](https://github.com/neilotoole/sq) CLI**.
`sq`'s suite runs against every variant and asserts a uniform Sakila schema, so each image must
expose the **same object set: 16 tables + 7 views** (see [The dataset](#the-dataset)). Treat that as
a hard consistency contract.

Because the schema is coupled to `sq`'s tests, **a schema change here is a cross-repo change**:
`sq`'s expectations must be updated in lockstep or its suite breaks against the new image. The
relevant `sq` files are `testh/sakila/sakila.go` (the canonical `AllTbls`/`AllTblsViews` sets and
per-table column/count constants), `libsq/driver/driver_test.go` (per-image table/view counts), and
`cli/cmd_inspect_test.go`.

## The dataset

The standard Sakila database, preloaded and owned by the `sakila` user: **16 tables + 7 views**.
MySQL Sakila is the **origin** of the whole family — the other variants are ported from it (via
[jOOQ](https://www.jooq.org/sakila)) — so this image is the reference, not a port. One trim keeps it
consistent with engines that can't easily represent spatial types:

- **`address` has no `location` column.** Upstream MySQL Sakila ships a spatial `GEOMETRY` column
  (`location`, with a `SPATIAL KEY`), gated to MySQL 5.7.5+. We removed it — the column from
  `1-sakila-schema.sql` and the gated `/*!50705 0x…,*/` literal from all 603 `address` rows in
  `2-sakila-data.sql` — so `address` is 8 columns everywhere in the family. (See the cross-repo
  rationale in [sakiladb/mysql#4](https://github.com/sakiladb/mysql/issues/4).)

`film_text` is a real, **trigger-populated** table here (the `INSERT`/`UPDATE`/`DELETE` triggers in
`1-sakila-schema.sql` keep it in sync with `film`). The other variants reproduce it structurally;
this is where they get it from.

## How the image is built

*(MySQL-specific.)* `Dockerfile` is a two-stage build that bakes the data into the image so there is
no initialization cost at container start. The base-image version is parameterized by an
`ARG MYSQL_VERSION` (default = newest), which the release workflow sets per build:

1. **`builder` stage** — `FROM mysql:${MYSQL_VERSION}`, copies the three SQL files and the assert
   script into `/docker-entrypoint-initdb.d/`, neuters the entrypoint's `exec "$@"` (so the server
   doesn't stay running), then runs the entrypoint once to initialize the database into
   `/var/lib/mysql`.
2. **final stage** — `FROM mysql:${MYSQL_VERSION}` again, copies the populated `/var/lib/mysql` from
   the builder stage. The published image ships with Sakila already loaded.

The init files run in order (the stock MySQL entrypoint creates the `sakila` user/db from the
`MYSQL_*` env, then runs `/docker-entrypoint-initdb.d/` as root):

| File | Role |
|------|------|
| `1-sakila-schema.sql` | Schema: tables (incl. `film_text` + its triggers), views, indexes. |
| `2-sakila-data.sql` | Data (multi-row `INSERT` statements). |
| `3-sakila-complete.sql` | Grant `ALL PRIVILEGES` to `sakila`; log the completion message. |
| `4-sakila-assert.sh` | Build-time assertion (see below). Sourced by the entrypoint, so keep it non-executable. |

**The build asserts the contract.** `4-sakila-assert.sh` runs after the load, against the build-time
server, and fails the build unless `sakila` has exactly **16 tables + 7 views**, `actor` has 200
rows and `film_text` has 1000 (which also proves the triggers fired). It runs inside the builder
stage, so once per platform and per version, before anything is copied into the final image. The
entrypoint runs under `set -eo pipefail`, so a failing SQL file fails the build too; the `RUN` also
tests for a marker the script leaves (`/tmp/sakila-verified`), so an entrypoint that exits 0 without
running the init files can't pass. Don't add `|| true` or `--force` anywhere on this path.

> **Entrypoint quirk:** the final stage overrides the entrypoint with `signal-listener.sh`, a
> wrapper that traps `SIGINT`/`SIGTERM` and forwards them to `mysqld` as `SIGTERM` (so `Ctrl+C` /
> `docker stop` shut down cleanly and the container exits `0`). A stop that arrives while the server
> is still starting is held until `mysqladmin ping` answers (a `SIGTERM` during startup kills
> `mysqld` before it can shut down in an orderly way), and the wrapper exits with `mysqld`'s own
> exit status, so a crash is never reported as `0`. It still launches the stock
> `docker-entrypoint.sh mysqld`, so MySQL starts normally against the pre-baked data dir. This is
> MySQL-specific and has no Postgres analogue.

### Readiness (HEALTHCHECK)

The final stage declares a Docker `HEALTHCHECK` (`mysqladmin ping … --silent`), so the container
reports `healthy` once MySQL accepts TCP connections — consumers wait on that rather than grepping
logs. It connects over TCP (`-h 127.0.0.1`) as the `sakila` user; `mysqladmin` can emit a
password-on-CLI warning to stderr, which the check discards, normalizing any failure to exit `1`.

> **Family convention:** every `sakiladb` image declares a `HEALTHCHECK` using its engine's native
> readiness probe (`pg_isready`, `mysqladmin ping`, `sqlcmd … SELECT 1`, …). The probe command
> differs per engine; the readiness *contract* (`healthy` = ready to serve) is uniform.

## How releases work

*(Shared across the `sakiladb` family.)*

Releases are **tag-driven**. There is a single long-lived branch, `master`, and **pushing a semver
tag `vN.x.y` publishes that MySQL version**. The version is read from the tag name, so the tag is the
sole source of truth for what gets built — there are **no per-version branches**.

- `.github/workflows/docker-publish.yml` builds on every push / PR / tag, but publishes only on a
  release. There is **one release predicate, `IS_RELEASE`**: true only for a *push* of a `v*.*.*`
  tag (`github.event_name == 'push' && startsWith(github.ref, 'refs/tags/v')`). Every publishing
  step (registry login, image push, `latest`, cosign, attestations, README sync) is gated on it.
  Branch pushes, PRs, and manual `workflow_dispatch` runs are build-only smoke tests, **including a
  manual run against a tag ref**, which would otherwise let a `mysql_version` input publish a
  different MySQL under the tag's name.
- The **"Determine MySQL version" step** computes a *version label* that is both the published Docker
  tag and the `mysql:<label>` base image: on a release, always from the tag, ignoring any input; on a
  build-only run, from the `mysql_version` input if given, else the tag (if run against one), else
  `LATEST_VERSION`. MySQL's own versioning is irregular, so the tag-to-label mapping is too:

  | Git tag | Label | Base image | Resolves to | Why |
  |---------|-------|-----------|-------------|-----|
  | `v5.6.x` | `5.6` | `mysql:5.6` | 5.6.x | legacy scheme — the minor was the de-facto major |
  | `v5.7.x` | `5.7` | `mysql:5.7` | 5.7.x | legacy scheme |
  | `v8.0.x` | `8`   | `mysql:8`   | **8.4.x** | modern semver — `8` tracks the newest 8-series LTS |
  | `v9.0.x` | `9`   | `mysql:9`   | 9.x | modern semver |

  For `5.6`/`5.7` the label keeps `major.minor`; for `8`+ it is the major only (and `mysql:8` tracks
  the newest minor of that series — currently 8.4, the terminal 8-series LTS). The label drives the
  build-arg, the published tag, and the **platform set** (see below). The step validates the label is
  digits with at most one dot.
- The tag produces the Docker tag **`{{label}}`** (`v8.0.1` → `8`), pushed to **both Docker Hub and
  GHCR**, and **cosign-signed**.

A release also **creates the GitHub Release** for its tag: a separate `release` job (the only job
with `contents: write`) runs after the build job succeeds. The body names the published image tags,
the digest and the MySQL version, followed by GitHub's generated notes. It gets the "Latest" badge
only when the image got the `latest` tag (`is_latest`), and passes `--latest=false` otherwise. A
re-run updates the existing Release instead of failing. If the job fails the run goes red, but the
image is already published: re-run the failed job.

### Attestations (provenance + SBOM)

Beyond the cosign signature, each release attaches two supply-chain attestations to the published
image, in the `build` job after the push. The job needs `attestations: write`:

- **SLSA build provenance** via `actions/attest-build-provenance` — one step per registry
  (`subject-name` differs, same `subject-digest` = `steps.build-and-push.outputs.digest`).
- **An SPDX SBOM** generated by `anchore/sbom-action`, attested via `actions/attest` (the unified
  action — **not** the deprecated `actions/attest-sbom`, whose bundle wouldn't verify over OCI).

Both use `push-to-registry: true`, so they land in GitHub's attestation store **and** as OCI
referrers on Docker Hub and GHCR (what Docker Scout reads). Two load-bearing gotchas:

- **`SYFT_FILE_METADATA_SELECTION: none` on the SBOM step is required.** Syft's default file
  cataloging records per-file metadata for every file in the image; on a large image the SPDX
  exceeds `actions/attest`'s **16 MiB predicate limit** and the step fails (this broke `v9.0.4`
  before the fix). It keeps the component (package) inventory and drops the heavy per-file data.
- **GHCR has no OCI Referrers API** — it uses the referrers-tag fallback (`sha256-<digest>`).
  Transparent to `gh attestation verify` and Scout; only a raw referrers-API `curl` is affected.

The release workflow **self-verifies**: a **Verify attestations** step gates the release on both the
GitHub-store and registry-referrer copies of provenance + SBOM, across both registries (referrer reads
are retried to absorb post-push lag). To spot-check a published image by hand (both should exit 0):

```bash
gh attestation verify oci://ghcr.io/sakiladb/mysql:9 --repo sakiladb/mysql
gh attestation verify oci://ghcr.io/sakiladb/mysql:9 --repo sakiladb/mysql \
  --predicate-type https://spdx.dev/Document          # the SBOM (add --bundle-from-oci for the referrer)
```

> **Porting caveat — oracle differs.** Oracle builds per-arch on native runners and stitches the
> manifest in a separate `merge` job, so its attest steps live **there** and key on the manifest-list
> digest captured from `docker buildx imagetools inspect ... --format '{{.Manifest.Digest}}'`, not a
> build-push output. The single-job repos (this one, postgres, mariadb, sqlserver, clickhouse, rqlite)
> use the pattern above verbatim.

The release also syncs this README to the Docker Hub repository description (`peter-evans/dockerhub-description`,
`continue-on-error`, full-description only; GHCR renders the linked repo README automatically).
`.github/workflows/dockerhub-description.yml` also syncs `README.md` to the Docker Hub description
whenever it changes on `master` (or on a manual run from `master`), so a README fix doesn't wait for
the next release. It publishes only the description, never an image.

### Architectures (per version)

Unlike Postgres, MySQL's base images are **not uniformly multi-arch**: `mysql:5.6` and `mysql:5.7`
are **amd64-only**, while `mysql:8`/`mysql:9` are `amd64`+`arm64`. The "Determine MySQL version" step
emits a `platforms` output accordingly (`linux/amd64` for 5.6/5.7, `linux/amd64,linux/arm64`
otherwise), which the build step consumes. Don't hard-code multi-arch.

### The `latest` tag

`latest` must always point at the **newest** version. The workflow never auto-assigns it
(`flavor: latest=false`); it emits `latest` **only when a release's label equals the `LATEST_VERSION`
env var as currently set on the default branch**. That env var is the one piece of state that cannot
be derived from a tag ("which version is currently newest"). The version step fetches it from
`master` at run time (`gh api …/contents/.github/workflows/docker-publish.yml?ref=<default branch>`),
sets an `is_latest` output that the metadata step keys on, and fails the release if the value can't
be read. (The tagged commit's own `LATEST_VERSION` still decides what branch pushes and PRs build.)

It deliberately does not trust the tagged commit's own copy of `LATEST_VERSION`, which goes stale as
soon as a newer version is released. So for any release whose tagged commit includes this workflow,
**tag-push order and re-runs are irrelevant**: `latest` follows `master`, and republishing an older
version can't steal it. Corollary: the `LATEST_VERSION` bump must be **on `master` before** the new
tag is pushed (the recipe below does this), or that release won't get `latest`.

The protection lives in the workflow file, and a tag push or re-run always executes the workflow
*as of the tagged commit*. So **release tags must point at a commit that includes this workflow**
(normally `master` HEAD). A new tag on an older commit runs that commit's old workflow, which takes
`latest` from its own `LATEST_VERSION`, and is not protected; the same goes for a re-run of a release
run from before this change. To republish an old version, tag from `master`, never from the old
release's commit.

### Recipe: release a new major version (e.g. MySQL 10)

```bash
git switch master && git pull
# 1. In .github/workflows/docker-publish.yml, bump:  LATEST_VERSION: "10"
# 2. (Optional) bump the Dockerfile's `ARG MYSQL_VERSION=10` default, for local builds.
git commit -am "mysql 10 is now the newest"
git push origin master                       # build-only smoke test (builds mysql:10 via the new default)

# 3. Tag to publish `10` + `latest` (Docker Hub + GHCR):
git tag v10.0.0 && git push origin v10.0.0
```

That's it — no new branch, and nothing to "demote": the previous newest stops getting `latest`
automatically, because `latest` now keys off `LATEST_VERSION`. Step order matters: push the bump to
`master` (step 1) before pushing the tag (step 3), since the release reads `LATEST_VERSION` from
`master`.

### Recipe: republish or build any version (e.g. rebuild MySQL 5.7)

No branch needed — just tag `master`. `vX.Y.0` already exists, so bump to the next **unused** patch
(`git tag -l 'v5.7.*'` first). The tag **must** go on `master` HEAD, not on the old release's commit:
a tag on a commit that predates the `master` `LATEST_VERSION` lookup runs the old workflow and can
move `latest` (see [The `latest` tag](#the-latest-tag)).

```bash
git switch master && git pull
git tag v5.7.1 && git push origin v5.7.1     # builds & publishes `5.7`; `latest` untouched (5.7 ≠ LATEST_VERSION)
```

To preview an arbitrary version's build **without** publishing, run the workflow manually
(GitHub ▸ Actions ▸ Docker ▸ Run workflow ▸ `mysql_version = 5.7`), or build locally:
`docker build --build-arg MYSQL_VERSION=5.7 .`. A manual run never publishes, whatever ref it is run
against.

After any release:

1. **Verify the published artifact** — pull the image, confirm the schema (`16 tables + 7 views`,
   `address` = 8 columns) and the MySQL version, and confirm `latest` still points at the newest.
2. **Update the README "Available versions" table** — it is maintained by hand. Set the row's
   **sakiladb Release** cell to the new tag; for a brand-new version, add the row with its Docker Hub
   and GHCR cells. When the newest version changes, move the `:latest` annotation. Add a dated
   **Changelog** entry if the change is user-visible.

## Conventions

- **Credentials:** database / user / password = `sakila` / `sakila` / `p_ssW0rd`.
- **Tags:** Docker tag is the version label (`5.6`, `5.7`, `8`); `latest` on the newest. Git tags are
  `vX.Y.Z`: for `8`+ the **major** is the MySQL major and `.Y.Z` is sakiladb's revision (so `v8.0.1`,
  like Postgres); for the legacy `5.6`/`5.7` line the first two digits are the MySQL version and the
  third is the sakiladb revision (`v5.7.1`).
- **No AI attribution** in commits, tags, PRs, or any other content.
