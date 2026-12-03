# ci

Shared CI gates for Manova repositories: small, dependency-free shell scripts plus one pinned
version file, callable from any workflow. Public and MIT — no secrets live here.

## Gates

- `ci/go.sh [--no-race] [repo-dir]` — gitleaks tree scan, sibling `replace => ../*` clone resolution,
  `gofmt -l`, `go vet`, `go test -race -count=1`, `govulncheck`, `golangci-lint`.
- `ci/ts.sh [repo-dir]` — gitleaks tree scan, optional `@orbit` `.npmrc`, `bun install
  --frozen-lockfile`, then `lint`, `typecheck`, `test`, `build` when the package defines them.
- `ci/lint.sh [repo-dir]` — fast, offline pre-push lint: `gofmt` + `go vet` for Go, the package
  `lint` script or Biome for Bun, and a clean skip for trees it cannot lint. `ci/prepush.sh` runs it.
- `ci/prepush.sh <repo-dir> <range> [<range>...]` — the local per-change gate the workspace
  `pre-push` hook calls, in order: secret scan of each range (never skipped), `ci/lint.sh` (never
  skipped), then tests: `scripts/prepush.sh` when the repository has one, else `GOWORK=off go test
  ./...` for Go, or for Bun the package `typecheck` script then the `test` script, each only when
  defined (`node_modules` must exist for Bun; it is never installed). Docs-only pushes (every path `*.md`, `*.mdx`
  or under `docs/`) and `ORBIT_PREPUSH_SKIP_TESTS=1` skip the tests. Never installs dependencies.
- `ci/migrations.sh <glob>` — pinned squawk on the goose migrations a pull request changed against
  its base branch only, so an old migration never fails a new rule.

The Go and TS gates source `ci/lib/snapshot.sh` (disk guard + disposable pinned checkout) and read
tool versions from `ci/versions.env`; `ci/gitleaks.sh [dir]` is the pinned, history-free scanner
they call. `ci/gitleaks.sh --range "<rev-list args>" [repo-dir]` scans only the commits of one range
(`git log` arguments in one string, for example `abc123..def456` or `def456 --not --remotes=origin`).
Both modes pick the pinned asset for linux or darwin, x64 or arm64, and cache it per platform.
`ci/golangci-lint.sh [args...]` runs the pinned, SHA-256-verified golangci-lint
prebuilt binary, downloaded once and cached. `ci/actionlint.sh [args...]` does the same for
actionlint and runs on any repository that has `.github/workflows`.

When govulncheck reports a reachable advisory that has no fixed version, a repository can list its
ID in `.github/vuln-allow.txt` (one `GO-YYYY-NNNN` per line, optional trailing reason, `#` starts a
comment). The gate prints `ci-go: allowing <ID>` and passes; any unlisted advisory still fails.
Allowlists are per repository and should be reviewed like code.

## Environment

| Variable | Used by | Meaning |
| --- | --- | --- |
| `GH_READ_TOKEN` | go | Read token for private `github.com/manovaspace` modules and siblings. Never printed or written to disk. |
| `NPM_TOKEN` | ts | Read token for the `@orbit` scope. Never set on pull_request runs. |
| `CI_SKIP_TESTS` | ts | `1` allows a package with no `test` script. |
| `CI_EXTRA` | ts | One extra package script to run after the standard ones. |
| `CI_SIBLING_URL_BASE` | go | Prefix for sibling clone URLs (default `https://`; tests use `file://`). |
| `ORBIT_PREPUSH_SKIP_TESTS` | prepush | `1` skips the test step of `ci/prepush.sh`. The secret scan and lint still run and cannot be skipped. |
| `GOTMPDIR` | prepush | Go build temp dir. Unset: `ci/prepush.sh` uses `${XDG_CACHE_HOME:-$HOME/.cache}/go-tmp`, resolved to its physical path, because `/tmp` is a small tmpfs on the dev host and `~/.cache` can be a symlink. |

## Use it

`uses: manovaspace/ci@v1` runs the gate with every tool pinned here, so the consumer repository
installs nothing itself. A complete Go or TS check:

```yaml
name: CI
on:
  push: { branches: [main] }
  pull_request: { branches: [main] }
concurrency:
  group: ci-${{ github.ref }}
  cancel-in-progress: true
permissions: { contents: read }
jobs:
  check:
    runs-on: ${{ vars.CI_RUNNER || 'ubuntu-latest' }}
    timeout-minutes: 20
    steps:
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0
        with: { persist-credentials: false }
      - uses: manovaspace/ci@v1
        with: { stack: __STACK__ }
        env:
          GH_READ_TOKEN: ${{ secrets.GH_READ_TOKEN }}
          NPM_TOKEN: ${{ secrets.NPM_TOKEN }}
```

Inputs: `stack` (`go` or `ts`, required), `tier` (`pr` or `release`, default `pr`),
`working-directory` (default `.`), `skip-tests` (`true` allows a TS package without a `test`
script), `extra` (one extra TS package script) and `migrations-glob` (default empty; see
[Migrations](#migrations)).
`GH_READ_TOKEN` and `NPM_TOKEN` are not inputs: they arrive from the caller's step `env:`.

`vars.CI_RUNNER` selects the runner: unset means `ubuntu-latest`, `vps` switches the repository to
the standby self-hosted runner.

`templates/` holds copy-paste workflows: `ci.yml` (the file above), `ci-release-only.yml` (the same
check, run only on pushes to release and Renovate branches and on manual dispatch, so feature pull requests show no CI rows), `secret-scan.yml`
(per-push secret scan, see [Secret scan workflow](#secret-scan-workflow)), `codeql.yml` (weekly
CodeQL on a schedule, no per-push run), `deploy-ssh.yml` (SSH deploy of `__SERVICE__` on `main`) and
`conventions-sync.yml` (weekly shared-conventions pull request, see
[Shared conventions](#shared-conventions)). Replace `__STACK__`, `__LANG__` and `__SERVICE__` with the
repository's values; `secret-scan.yml` and `conventions-sync.yml` have no placeholders.

## Pre-push gate

`ci/prepush.sh` is the per-change gate: the workspace `pre-push` hook runs it on each push, with the
ranges being pushed. The secret scan and lint always run. The tests run unless the push only touches
markdown or `docs/`, or `ORBIT_PREPUSH_SKIP_TESTS=1` is set. A repository can own its test command by
adding an executable `scripts/prepush.sh`:

- When `scripts/prepush.sh` exists and is executable, it replaces the default test step. It runs
  from the repository root with the ranges as arguments, and `CI_PREPUSH_RANGES` holds the same
  ranges, one per line.
- It is not run for docs-only pushes or with `ORBIT_PREPUSH_SKIP_TESTS=1`, and it does not replace
  the secret scan or lint.

## Secret scan workflow

`templates/secret-scan.yml` runs gitleaks on every push, so a secret is caught on the server even
when the local hook was skipped. It is cheap: it scans only the commits a push adds (against
`origin/main` for a new branch), not the whole tree, and it does not run the full gate. The check
shows as `secret-scan / gitleaks`.

```yaml
name: secret-scan
on:
  push:
    branches: ["**"]
permissions:
  contents: read
jobs:
  secret-scan:
    uses: manovaspace/ci/.github/workflows/secret-scan.yml@v1
```

`secret-scan.yml` reads the gitleaks pin from `ci-ref` (default `v1`). A branch deletion skips it.

## Migrations

Set `migrations-glob` to lint the goose migrations a pull request changes with the pinned
`squawk`:

```yaml
- uses: manovaspace/ci@v1
  with:
    stack: go
    migrations-glob: apps/api/migrations/*.sql
```

The glob is a git pathspec relative to `working-directory`. Only files added or modified by the
pull request are linted: the action diffs
`origin/$GITHUB_BASE_REF...HEAD -- <glob>` (falling back to the base tip against the checked-out
merge tree when the shallow merge commit has no merge base) and never touches an unchanged file,
so an old migration that breaks a new rule cannot fail an unrelated pull request. On `push` and
`workflow_dispatch` runs there is no base branch, so the step prints why and lints nothing.

In a private repository whose `actions/checkout` uses `persist-credentials: false`, the script
cannot fetch the base branch and the step fails with `git fetch` exit 128. The job that uses
`migrations-glob` must check out with `fetch-depth: 0`, so the full history and the base ref are
available without credentials:

```yaml
- uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0
  with: { fetch-depth: 0, persist-credentials: false }
```

Goose files are linted through their `-- +goose Up` section only; `squawk --help` has no goose
mode, so the section is extracted with `sed` and piped to squawk with `--stdin-filepath`, which
keeps the real migration name in the findings. A file without goose markers is linted whole.

Squawk exits non-zero on any warning it reports, naming the rule and the file; the gate fails with
it. To accept one finding, put squawk's ignore comment directly above the statement, with a reason
after a second `--`:

```sql
-- squawk-ignore ban-drop-column -- the column is unused since #1234
ALTER TABLE receipts DROP COLUMN legacy_ref;
```

Always give a reason: a bare ignore is invisible to review, and the reason is what lets the next
reader decide whether the exception still holds. An ignore for a rule that did not fire is itself
an `unused-ignore` warning, so remove stale ignores.

## Tiers

`tier` (default `pr`) says how much the gate runs. Only `ci/go.sh` acts on it (`CI_TIER`); `ci/ts.sh`
ignores it for now.

- `pr` — the light gate on every pull request. Behaviour is unchanged: `go test -race -count=1 ./...`
  and a test that skips itself stays green.
- `release` — the heavy gate on the release pull request. `TEST_DATABASE_URL` must be set and
  non-empty, or the gate exits 1 with `ci-go: tier=release needs TEST_DATABASE_URL` before running
  anything. Tests then run as `go test -race -count=1 -v ./...` against real dependencies, and any
  skipped test fails the gate unless the repository lists it — a database-backed test that skips
  itself proves nothing and must not pass silently on the release.

`.github/allowed-skips.txt` lives in the consumer repository: one Go test name per line, `#` starts a
comment, and an optional trailing reason is ignored (same parsing as `.github/vuln-allow.txt`).

```
# integration tests with no fixture yet
TestNeedsLegacyReplica  needs the legacy replica
```

Each listed skip prints `ci-go: allowing skip <name>`; an unlisted one prints
`ci-go: skipped tests are not allowed on tier=release (list them in .github/allowed-skips.txt):`
followed by the test names, and fails. A failing `go test` exits with its own code.

### Release workflow

`.github/workflows/release-check.yml` is a reusable workflow for that tier: it starts PostgreSQL,
Redis and NATS (JetStream), then runs the gate with `stack: go` and `tier: release`, and passes
`TEST_DATABASE_URL`, `TEST_REDIS_URL` and `TEST_NATS_URL` to it. Call it from the bot's release
pull request into `main`, which is recognised by its head branch name (`changeset-release/main` for
Changesets, `release-please--*` for release-please); there is no `release` branch:

```yaml
name: release-check
on:
  pull_request:
    branches: [main]
permissions: { contents: read }
jobs:
  release-check:
    if: github.head_ref == 'changeset-release/main' || startsWith(github.head_ref, 'release-please--')
    uses: manovaspace/ci/.github/workflows/release-check.yml@v1
    secrets: inherit
```

Private repositories in the dev stage (ADR-076) trigger it on pushes to the release branches instead, so feature pull requests get no check row:

```yaml
name: release-check
on:
  push:
    branches: ["changeset-release/main", "release-please--**"]
permissions: { contents: read }
jobs:
  release-check:
    if: github.ref_name == 'changeset-release/main' || startsWith(github.ref_name, 'release-please--')
    uses: manovaspace/ci/.github/workflows/release-check.yml@v1
    secrets: inherit
```

It runs on `vars.CI_RUNNER` (the self-hosted GCP pool, which runs service containers) and falls back
to `ubuntu-latest` when the variable is unset. Service ports are random host ports read from
`job.services`, and NATS runs in a per-run container, because two jobs share one runner VM.

### Pinning

`uses: manovaspace/ci@v1` follows a moving tag, so a new release changes CI under every consumer at
once. Pin the kit by full commit SHA with a version comment instead:

```yaml
- uses: manovaspace/ci@<40-hex sha> # v1.0.7
```

A moved tag then cannot change CI under you, and Renovate keeps the pin current.

## Vercel deploy

`.github/workflows/vercel-deploy.yml` is a reusable workflow that builds a Next.js frontend on the
selected runner and uploads it to Vercel with the pinned CLI. Vercel's own Git integration stays off,
so nothing reaches Vercel without passing this workflow.

```yaml
name: Vercel
on:
  pull_request: { branches: [main, release] }
  push: { branches: [main, release] }
  workflow_dispatch:   # production: run from a v* tag only
permissions: { contents: read, pull-requests: write }
jobs:
  deploy:
    uses: manovaspace/ci/.github/workflows/vercel-deploy.yml@v1
    with:
      staging-alias: myapp.sta.manova.space
    secrets: inherit
```

The caller must grant `contents: read` (checkout) and `pull-requests: write` (the preview comment),
and must pass the repository secrets `VERCEL_TOKEN`, `VERCEL_ORG_ID` and `VERCEL_PROJECT_ID` with
`secrets: inherit`. They are declared `required: false` so a fork pull request, which receives no
secrets, prints a notice and skips instead of failing.

Inputs: `working-directory` (default `.`), `staging-alias` (default empty), `vercel-version`
(default `65.5.0`), `bun-version` (default `1.4.4`) and `node-version` (default `26.13.1`).

Modes, chosen from the caller's event and ref:

- **preview** — a pull request: `vercel pull` and `vercel build` for the preview environment, then
  `vercel deploy --prebuilt`, and `Preview: <url>` is commented on the PR (edited in place on a
  re-run).
- **preview** — a push on `main`: the preview environment, `vercel deploy --prebuilt`, no `--prod`.
  Preview values only; the production backend must not be reachable from it.
- **staging** — a push on `release` (ADR-090): a preview deploy followed by `vercel alias set` to the
  `staging-alias` input, so `<app>.sta.manova.space` is a stable host on the Hobby plan.
- **production** — a manual `workflow_dispatch` whose ref is a `v*` tag only: the production
  environment, then `vercel build --prod` and `vercel deploy --prebuilt --prod`. Nothing pushes
  production; the owner's open decision on the production trigger is tracked in
  manovaspace/handbook#280.

Any other ref, a fork pull request or a missing secret skips the job cleanly. Client repositories pin
this workflow by commit SHA, so a change here reaches a client only when its pin is bumped.

## Shared conventions

`conventions/core.md` holds the rules every Manova repository follows. `ci/conventions.sh` copies
them, stamped with `conventions/VERSION`, into a block in the repository's `AGENTS.md` between
`<!-- manova:conventions v1 ... -->` and `<!-- /manova:conventions -->` markers. Edit the rules here,
never the copy.

- `conventions` input of the action (default `warn`): `off` skips the check, `warn` prints a
  `::warning::` when the block is missing or stale, `require` fails the job. A stale block always
  fails when the block exists; `warn` only softens a missing block.
- Add the block once, from a checkout of this repository: `bash ci/conventions.sh sync <repo-dir>`.
  It appends the block when none exists and replaces it in place otherwise; re-running changes
  nothing. `bash ci/conventions.sh check <repo-dir>` reports whether the block is current.
- Keep the copy current with the weekly template `templates/conventions-sync.yml`: copy it to the
  repository's `.github/workflows/`. It calls the reusable `.github/workflows/conventions-sync.yml`,
  which runs `sync`, and opens or refreshes the `chore/conventions-sync` pull request when the
  block changed. Its `ci-ref` input picks the `manovaspace/ci` ref to read from (default `v1`).

Notes for the caller:

- A private repository needs Settings → Actions → General → "Allow GitHub Actions to create and
  approve pull requests", or `gh pr create` fails.
- A pull request opened with `GITHUB_TOKEN` does not start CI on its own: re-run the checks or push
  to the branch to trigger them.

## Tests

```bash
bash tests/run.sh
```

Runs every `tests/test-*.sh` against fixtures and stubs; no network (gitleaks and actionlint
excepted, they use the pinned releases). Prints `PASS <name>` / `FAIL <name>` and exits non-zero
on any failure.
