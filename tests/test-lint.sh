#!/usr/bin/env bash
# Tests ci/lint.sh with offline fixtures: a clean Go module passes, unformatted Go fails,
# a package lint script runs, a failing script fails, a missing node_modules skips with a hint,
# and trees without a lint script or a known stack skip with exit 0.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIX="$ROOT/tests/fixtures/lint"
LINT_SH="$ROOT/ci/lint.sh"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

expect_fail() {
  local name="$1"
  shift
  if "$@" >"$tmp/$name.log" 2>&1; then
    cat "$tmp/$name.log" >&2
    fail "$name should fail"
  fi
}

# 1. Go module that is formatted and vets clean.
cp -R "$FIX/go-ok" "$tmp/go-ok"
bash "$LINT_SH" "$tmp/go-ok" >"$tmp/go-ok.log" 2>"$tmp/go-ok.err" \
  || { cat "$tmp/go-ok.log" "$tmp/go-ok.err" >&2; fail "go-ok should pass"; }
grep -q 'ci-lint: passed (go)' "$tmp/go-ok.log" || fail "go-ok did not report passed (go)"

# 2. Unformatted Go source: gofmt lists main.go and fails. main.go ships as main.go.bad so the
#    workspace pre-commit gofmt -w cannot silently format the fixture in the tree.
cp -R "$FIX/go-bad" "$tmp/go-bad"
mv "$tmp/go-bad/main.go.bad" "$tmp/go-bad/main.go"
expect_fail go-bad bash "$LINT_SH" "$tmp/go-bad"
grep -q 'ci-lint: gofmt' "$tmp/go-bad.log" || fail "go-bad should name the gofmt check"
grep -q 'main.go' "$tmp/go-bad.log" || fail "go-bad should list main.go"

# 3. Package with a lint script: the script runs. The package.json of each TS fixture ships as
#    package.json.bad so the workspace Biome pass leaves the fixture whitespace alone.
cp -R "$FIX/ts-ok" "$tmp/ts-ok"
mv "$tmp/ts-ok/package.json.bad" "$tmp/ts-ok/package.json"
bash "$LINT_SH" "$tmp/ts-ok" >"$tmp/ts-ok.log" 2>&1 \
  || { cat "$tmp/ts-ok.log" >&2; fail "ts-ok should pass"; }
[[ "$(cat "$tmp/ts-ok/ran.log")" == lint ]] || fail "ts-ok lint script did not run"

# 4. Lint script exits non-zero: the gate fails.
cp -R "$FIX/ts-bad" "$tmp/ts-bad"
mv "$tmp/ts-bad/package.json.bad" "$tmp/ts-bad/package.json"
expect_fail ts-bad bash "$LINT_SH" "$tmp/ts-bad"

# 5. Missing node_modules: skip without installing (CI still runs the full gate).
cp -R "$FIX/ts-nomodules" "$tmp/ts-nomodules"
mv "$tmp/ts-nomodules/package.json.bad" "$tmp/ts-nomodules/package.json"
bash "$LINT_SH" "$tmp/ts-nomodules" >"$tmp/ts-nomodules.log" 2>&1 \
  || { cat "$tmp/ts-nomodules.log" >&2; fail "ts-nomodules should skip"; }
grep -q 'node_modules missing, skipping' "$tmp/ts-nomodules.log" \
  || fail "ts-nomodules should report the skip"

# 6. No lint script and no Biome: skip with exit 0.
cp -R "$FIX/ts-nolint" "$tmp/ts-nolint"
mv "$tmp/ts-nolint/package.json.bad" "$tmp/ts-nolint/package.json"
bash "$LINT_SH" "$tmp/ts-nolint" >"$tmp/ts-nolint.log" 2>&1 \
  || { cat "$tmp/ts-nolint.log" >&2; fail "ts-nolint should skip"; }
grep -q 'no lint script, skipping' "$tmp/ts-nolint.log" || fail "ts-nolint should report the skip"

# 7. No go.mod or package.json: skip with exit 0.
cp -R "$FIX/none" "$tmp/none"
bash "$LINT_SH" "$tmp/none" >"$tmp/none.log" 2>&1 \
  || { cat "$tmp/none.log" >&2; fail "none should skip"; }
grep -q 'ci-lint: no stack detected, skipping' "$tmp/none.log" || fail "none should report no stack"

# 8. No argument: the current directory is linted.
cp -R "$FIX/go-ok" "$tmp/cwd"
(cd "$tmp/cwd" && bash "$LINT_SH") >"$tmp/cwd.log" 2>&1 \
  || { cat "$tmp/cwd.log" >&2; fail "no-argument run in a go module should pass"; }

# 9. Missing sibling replace: gofmt still runs, go vet is skipped cleanly with exit 0.
mkdir -p "$tmp/sib-missing/app"
printf 'module example.com/app\n\ngo 1.21\n\nrequire example.com/sib v0.0.0\n\nreplace example.com/sib => ../sib\n' \
  >"$tmp/sib-missing/app/go.mod"
printf 'package main\n\nimport _ "example.com/sib"\n\nfunc main() {}\n' >"$tmp/sib-missing/app/main.go"
bash "$LINT_SH" "$tmp/sib-missing/app" >"$tmp/sib-missing.log" 2>&1 \
  || { cat "$tmp/sib-missing.log" >&2; fail "sib-missing should pass"; }
grep -q "ci-lint: missing sibling replace \.\./sib (expected at $tmp/sib-missing/sib); skipping go vet" "$tmp/sib-missing.log" \
  || fail "sib-missing should report missing sibling skip"
if grep -q '==> go vet' "$tmp/sib-missing.log"; then
  fail "sib-missing must skip go vet"
fi

# 9b. Unformatted code with missing sibling replace still fails gofmt.
printf 'package main\nfunc main( ) {}\n' >"$tmp/sib-missing/app/main.go"
expect_fail sib-missing-badfmt bash "$LINT_SH" "$tmp/sib-missing/app"
grep -q 'ci-lint: gofmt' "$tmp/sib-missing-badfmt.log" \
  || fail "sib-missing-badfmt should still enforce gofmt"

# 10. Present sibling replace: go vet runs against the sibling on disk.
mkdir -p "$tmp/sib-present/sib" "$tmp/sib-present/app"
printf 'module example.com/sib\n\ngo 1.21\n' >"$tmp/sib-present/sib/go.mod"
printf 'package sib\n\nconst Value = 1\n' >"$tmp/sib-present/sib/sib.go"
printf 'module example.com/app\n\ngo 1.21\n\nrequire example.com/sib v0.0.0\n\nreplace example.com/sib => ../sib\n' \
  >"$tmp/sib-present/app/go.mod"
printf 'package main\n\nimport (\n\t"fmt"\n\n\t"example.com/sib"\n)\n\nfunc main() { fmt.Println(sib.Value) }\n' \
  >"$tmp/sib-present/app/main.go"
bash "$LINT_SH" "$tmp/sib-present/app" >"$tmp/sib-present.log" 2>&1 \
  || { cat "$tmp/sib-present.log" >&2; fail "sib-present should pass"; }
grep -q '==> go vet' "$tmp/sib-present.log" || fail "sib-present should run go vet"
grep -q 'ci-lint: passed (go)' "$tmp/sib-present.log" || fail "sib-present should report passed (go)"

# 10b. Present sibling replace catches go vet errors.
printf 'package main\n\nimport (\n\t"fmt"\n\n\t"example.com/sib"\n)\n\nfunc main() { fmt.Printf("%%d", sib.Value); fmt.Printf("%%d", "bad") }\n' \
  >"$tmp/sib-present/app/main.go"
expect_fail sib-present-vetfail bash "$LINT_SH" "$tmp/sib-present/app"
grep -q '==> go vet' "$tmp/sib-present-vetfail.log" || fail "sib-present-vetfail should run go vet"

echo "PASS: test-lint"
