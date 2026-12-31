# shellcheck shell=sh
# core-fixture-release.sh — build the core from this tree for the host and
# stage it as the launcher's test-only fixture release (sourced, never
# executed), so a test reaches `libexec/planwright <command>` without a
# network fetch.
#
#   stage_core_fixture <root> <dir>
#
# Builds <root>/core for the host at the version <root>'s manifest names into
# <dir>/release, beside its checksum pin, an empty attestation bundle and a
# pass-through attestation check, then exports
# PLANWRIGHT_CORE_FIXTURE_OPT_IN=test-only, PLANWRIGHT_CORE_FIXTURE_RELEASE
# and PLANWRIGHT_CORE_HOME (<dir>/home) and has the launcher install it there,
# since with none installed the registry, lock and rule shims run their shell code.
# Returns non-zero, naming the step on stderr, when go is missing
# or any step fails.
stage_core_fixture() {
  _cf_root=$1 _cf_dir=$2
  command -v go >/dev/null 2>&1 || {
    printf '%s\n' "stage_core_fixture: go is not on PATH, so the core cannot be built (mise installs the pinned Go)" >&2
    return 1
  }
  _cf_version=$(sed -n 's/^  "version":[[:space:]]*"\([^"]*\)".*/\1/p' "$_cf_root/.claude-plugin/plugin.json")
  [ -n "$_cf_version" ] || {
    printf '%s\n' "stage_core_fixture: no version in $_cf_root/.claude-plugin/plugin.json" >&2
    return 1
  }
  case $(uname -s) in Linux) _cf_os=linux ;; Darwin) _cf_os=darwin ;; *)
    printf '%s\n' "stage_core_fixture: no core is built for $(uname -s)" >&2
    return 1
    ;;
  esac
  case $(uname -m) in x86_64 | amd64) _cf_arch=amd64 ;; aarch64 | arm64) _cf_arch=arm64 ;; *)
    printf '%s\n' "stage_core_fixture: no core is built for $(uname -m)" >&2
    return 1
    ;;
  esac
  _cf_asset=planwright-$_cf_version-$_cf_os-$_cf_arch
  mkdir -p "$_cf_dir/release" "$_cf_dir/home" || return 1
  (cd "$_cf_root/core" && CGO_ENABLED=0 GOFLAGS=-mod=readonly GOWORK=off \
    go build -trimpath -buildvcs=false -ldflags "-X main.version=$_cf_version" \
    -o "$_cf_dir/release/$_cf_asset" ./cmd/planwright) || {
    printf '%s\n' "stage_core_fixture: building $_cf_asset failed" >&2
    return 1
  }
  if command -v sha256sum >/dev/null 2>&1; then
    _cf_sum=$(sha256sum <"$_cf_dir/release/$_cf_asset")
  else
    _cf_sum=$(shasum -a 256 <"$_cf_dir/release/$_cf_asset")
  fi || return 1
  printf 'version %s\n%s  %s\n' "$_cf_version" "${_cf_sum%% *}" "$_cf_asset" >"$_cf_dir/release/release.sha256" || return 1
  printf '{}\n' >"$_cf_dir/release/planwright-$_cf_version.sigstore.json" || return 1
  printf '#!/bin/sh\nexit 0\n' >"$_cf_dir/release/attest-verify" && chmod +x "$_cf_dir/release/attest-verify" || return 1
  PLANWRIGHT_CORE_FIXTURE_OPT_IN=test-only
  PLANWRIGHT_CORE_FIXTURE_RELEASE=$_cf_dir/release
  PLANWRIGHT_CORE_HOME=$_cf_dir/home
  export PLANWRIGHT_CORE_FIXTURE_OPT_IN PLANWRIGHT_CORE_FIXTURE_RELEASE PLANWRIGHT_CORE_HOME
  "$_cf_root/libexec/planwright" --core-fetch >"$_cf_dir/install.log" 2>&1 || {
    printf '%s\n' "stage_core_fixture: installing $_cf_asset failed: $(tail -n 3 "$_cf_dir/install.log")" >&2
    return 1
  }
}
