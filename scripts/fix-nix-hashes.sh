#!/usr/bin/env bash
set -euo pipefail

PIN_DIR_REL=home-manager/modules/development/pins
OMP_PIN_REL=$PIN_DIR_REL/omp.json
PRIME_PIN_REL=$PIN_DIR_REL/prime-agent.json
CAVEMAN_PIN_REL=$PIN_DIR_REL/caveman.json
AOE_PIN_REL=$PIN_DIR_REL/aoe-plugins.json
CB365_PIN_REL=$PIN_DIR_REL/cb365.json
FIX_WORKFLOW_REL=.github/workflows/fix-nix-hashes.yml
CHECK_WORKFLOW_REL=.github/workflows/check.yml

PIN_MANAGER_PATTERN='/^home-manager/modules/development/pins/(cb365|omp|prime-agent)\.json$/'
PIN_MANAGER_MATCH='"renovate"\s*:\s*"datasource=(?<datasource>\S+)\s+depName=(?<depName>\S+)(\s+versioning=(?<versioning>\S+))?"[^{]*\n\s*"version"\s*:\s*"(?<currentValue>[^"]+)"'
VERSIONING_TEMPLATE='{{#if versioning}}{{{versioning}}}{{else}}semver{{/if}}'
HASH_PATTERN='^sha256-[A-Za-z0-9+/=]+$'

fail() {
  echo "ERROR: $1" >&2
  exit 1
}

require_command() {
  command -v "$1" >/dev/null || fail "$1 is required"
}

render_url() {
  local template=$1 version=$2 key=${3:-} name=${4:-} platform=${5:-}
  local rendered=${template//\{version\}/$version}
  rendered=${rendered//\{key\}/$key}
  rendered=${rendered//\{name\}/$name}
  rendered=${rendered//\{platform\}/$platform}
  printf '%s\n' "$rendered"
}

validate_pin_files() {
  local omp=$1 prime=$2 caveman=$3 cb365=$4

  jq -e --arg hash "$HASH_PATTERN" '
    type == "object"
    and (keys == ["hashes", "renovate", "urlTemplate", "version"])
    and (.renovate == "datasource=github-releases depName=can1357/oh-my-pi")
    and (.version | type == "string" and length > 0)
    and (.urlTemplate == "https://github.com/can1357/oh-my-pi/releases/download/v{version}/omp-{key}")
    and (.hashes | keys == ["darwin-arm64", "linux-arm64", "linux-x64"])
    and ([.hashes[] | test($hash)] | all)
  ' "$omp" >/dev/null || fail "invalid OMP pin contract"

  jq -e --arg hash "$HASH_PATTERN" '
    type == "object"
    and (keys == ["cargoHash", "python", "renovate", "rlmExtraPackages", "snapshotRequirement", "src", "version"])
    and (.renovate == "datasource=github-releases depName=PrimeIntellect-ai/prime-agent")
    and (.version | type == "string" and length > 0)
    and (.snapshotRequirement | type == "string" and length > 0)
    and (.src | keys == ["hash", "urlTemplate"])
    and (.src.hash | test($hash))
    and (.src.urlTemplate == "https://github.com/PrimeIntellect-ai/prime-agent/releases/download/v{version}/prime-agent-{version}-src.tar.gz")
    and (.cargoHash | test($hash))
    and (.python | keys == ["httpcore2", "httpx2", "mcp", "mcp-types", "opentelemetry-api"])
    and ([.python[] | keys == ["hash", "url", "version"]] | all)
    and ([.python[].hash | test($hash)] | all)
    and ([.python[].url | test("^https://files\\.pythonhosted\\.org/.+\\.whl$")] | all)
    and ([.python[].version | type == "string" and length > 0] | all)
    and (.rlmExtraPackages | type == "array" and length > 0)
    and ([.rlmExtraPackages[] | type == "string" and test("^[a-z0-9-]+$")] | all)
    and (.rlmExtraPackages == (.rlmExtraPackages | sort | unique))
  ' "$prime" >/dev/null || fail "invalid Prime Agent pin contract"

  jq -e --arg hash "$HASH_PATTERN" '
    type == "object"
    and (keys == ["blocks", "licenses", "pnpmDepsHash", "proxyVendorHash", "runtime"])
    and (.pnpmDepsHash | test($hash))
    and (.proxyVendorHash | test($hash))
    and (.blocks | keys == ["src", "vendorHash", "version"])
    and (.blocks.version | type == "string" and test("^[0-9]+\\.[0-9]+\\.[0-9]+(-[0-9A-Za-z.-]+)?$"))
    and (.blocks.src | keys == ["hash", "urlTemplate"])
    and (.blocks.src.urlTemplate == "https://github.com/caveman-ai/blocks/archive/refs/tags/v{version}.tar.gz")
    and (.blocks.src.hash | test($hash))
    and (.blocks.vendorHash | test($hash))
    and (.runtime | keys == ["hashes", "urlTemplate", "version"])
    and (.runtime.version | type == "string" and test("^[0-9]+\\.[0-9]+\\.[0-9]+(-[0-9A-Za-z.-]+)?$"))
    and (.runtime.urlTemplate == "https://github.com/JuliusBrussee/caveman/releases/download/bin-v{version}/{name}_{platform}")
    and (.runtime.hashes | keys == ["darwin_arm64", "linux_amd64", "linux_arm64"])
    and ([.runtime.hashes[] | keys == [
      "caveman-browse", "caveman-engine", "caveman-mcp", "caveman-shrink", "cavemem"
    ]] | all)
    and ([.runtime.hashes[][] | test($hash)] | all)
    and (.licenses | keys == ["hashes", "urlTemplate"])
    and (.licenses.urlTemplate == "https://github.com/JuliusBrussee/caveman/releases/download/bin-v{version}/{name}")
    and (.licenses.hashes | keys == [
      "COPYRIGHT.musl", "LICENSE.zig", "NOTICE.browse",
      "NOTICE.engine-pixel", "SPLEEN_LICENSE.txt", "THIRD_PARTY_GO_LICENSES.tar.gz",
      "UNIFONT_LICENSE.txt"
    ])
    and ([.licenses.hashes[] | test($hash)] | all)
  ' "$caveman" >/dev/null || fail "invalid Caveman pin contract"

  jq -e --arg hash "$HASH_PATTERN" '
    type == "object"
    and (keys == ["hashes", "renovate", "urlTemplate", "version"])
    and (.renovate == "datasource=github-releases depName=nz365guy/cb365")
    and (.version | type == "string" and test("^[0-9]+\\.[0-9]+\\.[0-9]+(-[0-9A-Za-z.-]+)?$"))
    and (.urlTemplate == "https://github.com/nz365guy/cb365/releases/download/v{version}/cb365_{version}_{platform}.tar.gz")
    and (.hashes | keys == ["darwin_arm64", "linux_amd64", "linux_arm64"])
    and ([.hashes[] | test($hash)] | all)
  ' "$cb365" >/dev/null || fail "invalid cb365 pin contract"
}

validate_effective_contract() {
  local root=$1 effective=$2
  local omp=$root/$OMP_PIN_REL prime=$root/$PRIME_PIN_REL caveman=$root/$CAVEMAN_PIN_REL
  local cb365=$root/$CB365_PIN_REL
  local version template key expected actual platform name

  version=$(jq -r .version "$omp")
  jq -e --slurpfile pin "$omp" \
    '.omp.version == $pin[0].version' "$effective" >/dev/null \
    || fail "OMP effective version does not consume its pin"
  while IFS= read -r key; do
    template=$(jq -r .urlTemplate "$omp")
    expected=$(render_url "$template" "$version" "$key")
    actual=$(jq -r --arg key "$key" '.omp.sources[$key].url' "$effective")
    [ "$actual" = "$expected" ] || fail "OMP effective URL does not consume pin key $key"
    jq -e --arg key "$key" --slurpfile pin "$omp" \
      '.omp.sources[$key].hash == $pin[0].hashes[$key]' "$effective" >/dev/null \
      || fail "OMP effective hash does not consume pin key $key"
  done < <(jq -r '.hashes | keys[]' "$omp")

  version=$(jq -r .version "$cb365")
  template=$(jq -r .urlTemplate "$cb365")
  while IFS= read -r platform; do
    expected=$(render_url "$template" "$version" "" "" "$platform")
    actual=$(jq -r --arg platform "$platform" '.cb365.sources[$platform].url' "$effective")
    [ "$actual" = "$expected" ] || fail "cb365 effective URL does not consume pin platform $platform"
    jq -e --arg platform "$platform" --slurpfile pin "$cb365" \
      '.cb365.sources[$platform].hash == $pin[0].hashes[$platform]' "$effective" >/dev/null \
      || fail "cb365 effective hash does not consume pin platform $platform"
  done < <(jq -r '.hashes | keys[]' "$cb365")
  jq -e --slurpfile pin "$cb365" '.cb365.version == $pin[0].version' "$effective" >/dev/null \
    || fail "cb365 effective version does not consume its pin"

  version=$(jq -r .version "$prime")
  template=$(jq -r .src.urlTemplate "$prime")
  expected=$(render_url "$template" "$version")
  actual=$(jq -r .primeAgent.src.url "$effective")
  [ "$actual" = "$expected" ] || fail "Prime Agent effective source URL does not consume its pin"
  jq -e --slurpfile pin "$prime" '
    .primeAgent.version == $pin[0].version
    and .primeAgent.src.hash == $pin[0].src.hash
    and .primeAgent.cargoHash == $pin[0].cargoHash
    and .primeAgent.src.stripRoot == false
    and .primeAgent.rlmExtraPackages == $pin[0].rlmExtraPackages
    and .primeAgent.snapshotRequirement == $pin[0].snapshotRequirement
  ' "$effective" >/dev/null || fail "Prime Agent effective values do not consume their pin"

  while IFS= read -r key; do
    jq -e --arg key "$key" --slurpfile pin "$prime" '
      .primeAgent.python[$key].version == $pin[0].python[$key].version
      and .primeAgent.python[$key].src.url == $pin[0].python[$key].url
      and .primeAgent.python[$key].src.hash == $pin[0].python[$key].hash
    ' "$effective" >/dev/null || fail "Prime Agent Python values do not consume pin key $key"
  done < <(jq -r '.python | keys[]' "$prime")

  jq -e --slurpfile pin "$caveman" --slurpfile lock "$root/flake.lock" '
    ($lock[0] | .nodes[.nodes[.root].inputs.caveman]) as $input
    | $input.flake == false
    and $input.original == {type: "github", owner: "JuliusBrussee", repo: "caveman", ref: "main"}
    and .caveman.src == {rev: $input.locked.rev, narHash: $input.locked.narHash}
    and .caveman.pnpmDepsHash == $pin[0].pnpmDepsHash
    and .caveman.proxyVendorHash == $pin[0].proxyVendorHash
    and .caveman.runtimeVersion == $pin[0].runtime.version
    and (.caveman | keys == ["blocks", "licenses", "pnpmDepsHash", "proxyVendorHash", "runtime", "runtimeVersion", "src"])
    and (.caveman.licenses | keys) == ($pin[0].licenses.hashes | keys)
    and (.caveman.runtime | keys) == ($pin[0].runtime.hashes | keys)
  ' "$effective" >/dev/null || fail "Caveman effective values differ from its pin or locked input"
  version=$(jq -r .runtime.version "$caveman")
  expected=$(render_url "$(jq -r .blocks.src.urlTemplate "$caveman")" "$(jq -r .blocks.version "$caveman")")
  actual=$(jq -r .caveman.blocks.src.url "$effective")
  [ "$actual" = "$expected" ] || fail "Blocks effective source URL does not consume its pin"
  jq -e --slurpfile pin "$caveman" '
    .caveman.blocks.version == $pin[0].blocks.version
    and .caveman.blocks.src.hash == $pin[0].blocks.src.hash
    and .caveman.blocks.vendorHash == $pin[0].blocks.vendorHash
  ' "$effective" >/dev/null || fail "Blocks effective build metadata differs from its pin"
  template=$(jq -r .runtime.urlTemplate "$caveman")
  while IFS= read -r platform; do
    jq -e --arg platform "$platform" --slurpfile pin "$caveman" \
      '(.caveman.runtime[$platform] | keys) == ($pin[0].runtime.hashes[$platform] | keys)' \
      "$effective" >/dev/null || fail "Caveman effective runtime names differ for $platform"
    while IFS= read -r name; do
      expected=$(render_url "$template" "$version" "" "$name" "$platform")
      actual=$(jq -r --arg platform "$platform" --arg name "$name" \
        '.caveman.runtime[$platform][$name].url' "$effective")
      [ "$actual" = "$expected" ] || fail "Caveman effective URL does not consume $name/$platform"
      jq -e --arg platform "$platform" --arg name "$name" --slurpfile pin "$caveman" \
        '.caveman.runtime[$platform][$name].hash == $pin[0].runtime.hashes[$platform][$name]' \
        "$effective" >/dev/null || fail "Caveman effective hash does not consume $name/$platform"
    done < <(jq -r --arg platform "$platform" '.runtime.hashes[$platform] | keys[]' "$caveman")
  done < <(jq -r '.runtime.hashes | keys[]' "$caveman")
  template=$(jq -r .licenses.urlTemplate "$caveman")
  while IFS= read -r name; do
    expected=$(render_url "$template" "$version" "" "$name")
    actual=$(jq -r --arg name "$name" '.caveman.licenses[$name].url' "$effective")
    [ "$actual" = "$expected" ] || fail "Caveman effective license URL does not consume $name"
    jq -e --arg name "$name" --slurpfile pin "$caveman" \
      '.caveman.licenses[$name].hash == $pin[0].licenses.hashes[$name]' "$effective" >/dev/null \
      || fail "Caveman effective license hash does not consume $name"
  done < <(jq -r '.licenses.hashes | keys[]' "$caveman")
}

sorted_workflow_paths() {
  local workflow=$1 query=$2
  yq -r "$query" "$workflow" | LC_ALL=C sort
}

validate_action_ref() {
  local ref=$1 action=$2 digest
  digest=${ref#"$action@"}
  [ "$digest" != "$ref" ] && [[ $digest =~ ^[0-9a-f]{40}$ ]] \
    || fail "$action must be pinned to a full commit SHA"
}

validate_workflows() {
  local root=$1
  local fix=$root/$FIX_WORKFLOW_REL check=$root/$CHECK_WORKFLOW_REL
  local expected_paths actual condition run base_ref push_run
  local fix_checkout fix_nix check_checkout check_disk check_nix check_cache

  actionlint "$fix" "$check"

  [ "$(yq -r '[.jobs.fix-hashes.steps[] | select(has("uses"))] | length' "$fix")" -eq 2 ] \
    || fail "fix workflow must use exactly two actions"
  fix_checkout=$(yq -r '.jobs.fix-hashes.steps[] | select(.uses | test("^actions/checkout@")) | .uses' "$fix")
  fix_nix=$(yq -r '.jobs.fix-hashes.steps[] | select(.uses | test("^nixbuild/nix-quick-install-action@")) | .uses' "$fix")
  validate_action_ref "$fix_checkout" actions/checkout
  validate_action_ref "$fix_nix" nixbuild/nix-quick-install-action

  expected_paths=$(printf '%s\n' "$OMP_PIN_REL" "$PRIME_PIN_REL" "$CB365_PIN_REL" flake.lock | LC_ALL=C sort)
  actual=$(sorted_workflow_paths "$fix" '.on.pull_request.paths[]')
  if [ "$actual" != "$expected_paths" ]; then
    printf '%s\n' "Missing paths:" >&2
    LC_ALL=C comm -23 <(printf '%s\n' "$expected_paths") <(printf '%s\n' "$actual") >&2
    printf '%s\n' "Unexpected paths:" >&2
    LC_ALL=C comm -13 <(printf '%s\n' "$expected_paths") <(printf '%s\n' "$actual") >&2
    fail "$FIX_WORKFLOW_REL pull_request paths do not match dependency inputs"
  fi
  [ "$(yq -r '.on.pull_request.branches[]' "$fix")" = main ] \
    || fail "fix workflow must target main"
  condition=$(yq -r '.jobs.fix-hashes.if' "$fix")
  [ "$condition" = "startsWith(github.head_ref, 'renovate/')" ] \
    || fail "fix workflow Renovate branch guard changed"

  [ "$(yq -r '.jobs.fix-hashes.steps[] | select(.uses | test("^actions/checkout@")) | .with.ref' "$fix")" = '${{ github.head_ref }}' ] \
    || fail "fix workflow checkout must use the PR head"
  [ "$(yq -r '.jobs.fix-hashes.steps[] | select(.uses | test("^actions/checkout@")) | .with.fetch-depth' "$fix")" = 0 ] \
    || fail "fix workflow checkout must fetch history"
  [ "$(yq -r '.jobs.fix-hashes.steps[] | select(.uses | test("^actions/checkout@")) | .with.persist-credentials' "$fix")" = false ] \
    || fail "fix workflow checkout must not persist credentials"
  [ "$(yq -r '.jobs.fix-hashes.steps[] | select(.uses | test("^actions/checkout@")) | .with.token // ""' "$fix")" = "" ] \
    || fail "fix workflow checkout must not receive an explicit token"
  [ -n "$fix_nix" ] || fail "fix workflow must install Nix"
  [ "$(yq -r '.jobs.fix-hashes.steps[] | select(.uses | test("^nixbuild/nix-quick-install-action@")) | .with.github_access_token' "$fix")" = "" ] \
    || fail "fix workflow Nix installer must not persist the GitHub token"

  run=$(yq -r '.jobs.fix-hashes.steps[] | select(.name == "Fix Nix hashes") | .run' "$fix")
  base_ref=$(yq -r '.jobs.fix-hashes.steps[] | select(.name == "Fix Nix hashes") | .env.BASE_REF' "$fix")
  [ "$run" = 'bash scripts/fix-nix-hashes.sh update "origin/$BASE_REF"' ] \
    || fail "fix workflow must invoke the shared updater exactly once"
  [ "$base_ref" = '${{ github.base_ref }}' ] || fail "fix workflow base ref changed"
  actual=$(yq -r '.jobs.fix-hashes.steps[] | select(.name == "Fix Nix hashes") | .env | keys | .[]' "$fix")
  [ "$actual" = BASE_REF ] || fail "fix workflow updater must not receive push credentials"

  push_run=$(yq -r '.jobs.fix-hashes.steps[] | select(.name == "Push Nix hash fix") | .run' "$fix")
  [ "$push_run" = 'bash scripts/fix-nix-hashes.sh push "$GITHUB_REPOSITORY" "$HEAD_REF"' ] \
    || fail "fix workflow must isolate the authenticated push"
  [ "$(yq -r '.jobs.fix-hashes.steps[] | select(.name == "Push Nix hash fix") | .env.PUSH_TOKEN' "$fix")" = '${{ github.token }}' ] \
    || fail "fix workflow push token changed"
  [ "$(yq -r '.jobs.fix-hashes.steps[] | select(.name == "Push Nix hash fix") | .env.GITHUB_REPOSITORY' "$fix")" = '${{ github.repository }}' ] \
    || fail "fix workflow push repository changed"
  [ "$(yq -r '.jobs.fix-hashes.steps[] | select(.name == "Push Nix hash fix") | .env.HEAD_REF' "$fix")" = '${{ github.head_ref }}' ] \
    || fail "fix workflow push branch changed"
  expected_paths=$(printf '%s\n' GITHUB_REPOSITORY HEAD_REF PUSH_TOKEN | LC_ALL=C sort)
  actual=$(yq -r '.jobs.fix-hashes.steps[] | select(.name == "Push Nix hash fix") | .env | keys | .[]' "$fix" | LC_ALL=C sort)
  [ "$actual" = "$expected_paths" ] || fail "fix workflow push environment differs from its contract"

  expected_paths=$(printf '%s\n' \
    flake.nix flake.lock constants.nix \
    'home-manager/**' 'checks/**' 'patches/**' 'scripts/**' 'secrets/**' \
    "$CHECK_WORKFLOW_REL" "$FIX_WORKFLOW_REL" \
    .sops.yaml .gitignore Makefile renovate.json statix.toml \
    | LC_ALL=C sort)
  for query in '.on.push.paths[]' '.on.pull_request.paths[]'; do
    actual=$(sorted_workflow_paths "$check" "$query")
    [ "$actual" = "$expected_paths" ] || fail "check workflow $query paths differ from its contract"
  done

  [ "$(yq -r '[.jobs.check.steps[] | select(has("uses"))] | length' "$check")" -eq 4 ] \
    || fail "check workflow must use exactly four actions"
  check_checkout=$(yq -r '.jobs.check.steps[] | select(.uses | test("^actions/checkout@")) | .uses' "$check")
  check_disk=$(yq -r '.jobs.check.steps[] | select(.uses | test("^wimpysworld/nothing-but-nix@")) | .uses' "$check")
  check_nix=$(yq -r '.jobs.check.steps[] | select(.uses | test("^nixbuild/nix-quick-install-action@")) | .uses' "$check")
  check_cache=$(yq -r '.jobs.check.steps[] | select(.uses | test("^nix-community/cache-nix-action@")) | .uses' "$check")
  validate_action_ref "$check_checkout" actions/checkout
  validate_action_ref "$check_disk" wimpysworld/nothing-but-nix
  validate_action_ref "$check_nix" nixbuild/nix-quick-install-action
  validate_action_ref "$check_cache" nix-community/cache-nix-action
  [ "$(yq -r '.jobs.check.steps[] | select(.uses | test("^nixbuild/nix-quick-install-action@")) | .with.github_access_token' "$check")" = "" ] \
    || fail "check workflow Nix installer must not persist the GitHub token"
  [ "$(yq -r '.jobs.check.steps[] | select(.uses | test("^actions/checkout@")) | .with.persist-credentials' "$check")" = false ] \
    || fail "check workflow checkout must not persist credentials"
}

validate_renovate() {
  local root=$1 manager_count tmp logs
  local config=$root/renovate.json

  renovate-config-validator --strict "$config" >/dev/null
  manager_count=$(jq --arg files "$PIN_MANAGER_PATTERN" --arg match "$PIN_MANAGER_MATCH" \
    --arg versioning "$VERSIONING_TEMPLATE" '[.customManagers[]? | select(
      .customType == "regex"
      and .managerFilePatterns == [$files]
      and .matchStrings == [$match]
      and .versioningTemplate == $versioning
    )] | length' "$config")
  [ "$manager_count" -eq 1 ] || fail "expected one complete pin custom manager"

  tmp=$(mktemp -d)
  mkdir -p "$tmp/$PIN_DIR_REL"
  cp "$root/$OMP_PIN_REL" "$tmp/$OMP_PIN_REL"
  cp "$root/$PRIME_PIN_REL" "$tmp/$PRIME_PIN_REL"
  cp "$root/$CB365_PIN_REL" "$tmp/$CB365_PIN_REL"
  cp "$config" "$tmp/renovate.json"
  logs=$tmp/renovate.log
  (
    cd "$tmp"
    LOG_LEVEL=debug LOG_FORMAT=json renovate --platform=local --dry-run=extract > "$logs"
  )
  jq -s -e \
    --arg ompVersion "$(jq -r .version "$root/$OMP_PIN_REL")" \
    --arg primeVersion "$(jq -r .version "$root/$PRIME_PIN_REL")" \
    --arg cb365Version "$(jq -r .version "$root/$CB365_PIN_REL")" '
      [
        .[]
        | select(.msg == "Extracted dependencies")
        | .packageFiles.regex[]?
        | . as $file
        | .deps[]?
        | {
            packageFile: $file.packageFile,
            datasource,
            depName,
            currentValue,
            versioning
          }
      ]
      | sort_by(.packageFile)
      == [
        {
          packageFile: "home-manager/modules/development/pins/cb365.json",
          datasource: "github-releases",
          depName: "nz365guy/cb365",
          currentValue: $cb365Version,
          versioning: "semver"
        },
        {
          packageFile: "home-manager/modules/development/pins/omp.json",
          datasource: "github-releases",
          depName: "can1357/oh-my-pi",
          currentValue: $ompVersion,
          versioning: "semver"
        },
        {
          packageFile: "home-manager/modules/development/pins/prime-agent.json",
          datasource: "github-releases",
          depName: "PrimeIntellect-ai/prime-agent",
          currentValue: $primeVersion,
          versioning: "semver"
        }
      ]
    ' "$logs" >/dev/null || fail "Renovate pin extraction differs from the effective contract"
  rm -rf "$tmp"
}

validate_contract() {
  local root=$1 effective=$2
  require_command actionlint
  require_command jq
  require_command renovate
  require_command renovate-config-validator
  require_command yq
  validate_pin_files "$root/$OMP_PIN_REL" "$root/$PRIME_PIN_REL" "$root/$CAVEMAN_PIN_REL" \
    "$root/$CB365_PIN_REL"
  validate_effective_contract "$root" "$effective"
  validate_workflows "$root"
  validate_renovate "$root"
}

set_json() {
  local file=$1
  shift
  local output
  output=$(mktemp)
  jq "$@" "$file" > "$output"
  mv "$output" "$file"
}

path_changed_since() {
  local commit=$1 path=$2 status

  if git diff --quiet "$commit" HEAD -- "$path"; then
    return 1
  else
    status=$?
  fi
  [ "$status" -eq 1 ] || fail "cannot compare $path between $commit and HEAD"
}

caveman_locked_source() {
  jq -cS '.nodes[.root].inputs.caveman as $input
    | if $input == null then null else .nodes[$input].locked end'
}

aoe_locked_rev() {
  jq -er '
    .nodes[.root].inputs["agent-of-empires"] as $input
    | if ($input | type) == "string" then .nodes[$input].locked else null end
    | select(.type == "github" and .owner == "agent-of-empires" and .repo == "agent-of-empires")
    | .rev | select(type == "string" and test("^[0-9a-f]{40}$"))
  '
}

require_clean_tracked_tree() {
  git diff --quiet && git diff --cached --quiet \
    || fail "hash repair requires a clean tracked working tree and index"
}

update_omp() {
  local pin=$1 version template key url hash
  version=$(jq -r .version "$pin")
  template=$(jq -r .urlTemplate "$pin")
  while IFS= read -r key; do
    url=$(render_url "$template" "$version" "$key")
    hash=$(nix store prefetch-file --json "$url" | jq -r .hash)
    [[ $hash == sha256-* ]] || fail "invalid OMP hash for $key: $hash"
    set_json "$pin" --arg key "$key" --arg hash "$hash" '.hashes[$key] = $hash'
  done < <(jq -r '.hashes | keys[]' "$pin")
}

update_cb365() {
  local pin=$1 version template platform url hash
  version=$(jq -r .version "$pin")
  template=$(jq -r .urlTemplate "$pin")
  while IFS= read -r platform; do
    url=$(render_url "$template" "$version" "" "" "$platform")
    hash=$(nix store prefetch-file --json "$url" | jq -r .hash)
    [[ $hash =~ $HASH_PATTERN ]] || fail "invalid cb365 hash for $platform: $hash"
    set_json "$pin" --arg platform "$platform" --arg hash "$hash" '.hashes[$platform] = $hash'
  done < <(jq -r '.hashes | keys[]' "$pin")
}

update_caveman() {
  local root=$1 pin=$2 version template url hash platform name source blocks_version blocks_hash
  source=$(NIX_HASH_FIX_ROOT="$root" nix eval --impure --raw --no-update-lock-file --expr '
    (builtins.getFlake ("git+file://" + builtins.getEnv "NIX_HASH_FIX_ROOT")).inputs.caveman.outPath
  ')
  hash=$(caveman_pnpm_hash "$root")
  set_json "$pin" --arg hash "$hash" '.pnpmDepsHash = $hash'
  hash=$(caveman_proxy_vendor_hash "$root")
  set_json "$pin" --arg hash "$hash" '.proxyVendorHash = $hash'
  version=$(jq -Rser '
    capture("^bin-v(?<version>[0-9]+\\.[0-9]+\\.[0-9]+(?:-[0-9A-Za-z.-]+)?)\\n?$").version
  ' "$source/packages/cli/BINARY_RELEASE") || fail "invalid upstream binary release"
  set_json "$pin" --arg version "$version" '.runtime.version = $version'
  blocks_version=$(jq -Rser '
    capture("^v(?<version>[0-9]+\\.[0-9]+\\.[0-9]+(?:-[0-9A-Za-z.-]+)?) [0-9a-f]{64}\\n?$").version
  ' "$source/packages/cli/BLOCKS_RELEASE") || fail "invalid upstream Blocks release"
  url=$(render_url "$(jq -r .blocks.src.urlTemplate "$pin")" "$blocks_version")
  blocks_hash=$(nix store prefetch-file --unpack --json "$url" | jq -r .hash)
  [[ $blocks_hash =~ $HASH_PATTERN ]] || fail "invalid Blocks source hash"
  hash=$(blocks_vendor_hash "$url" "$blocks_hash")
  set_json "$pin" --arg version "$blocks_version" --arg source "$blocks_hash" --arg vendor "$hash" \
    '.blocks.version = $version | .blocks.src.hash = $source | .blocks.vendorHash = $vendor'
  template=$(jq -r .runtime.urlTemplate "$pin")
  while IFS= read -r platform; do
    while IFS= read -r name; do
      url=$(render_url "$template" "$version" "" "$name" "$platform")
      hash=$(nix store prefetch-file --json "$url" | jq -r .hash)
      [[ $hash =~ $HASH_PATTERN ]] || fail "invalid Caveman hash for $name/$platform: $hash"
      set_json "$pin" --arg platform "$platform" --arg name "$name" --arg hash "$hash" \
        '.runtime.hashes[$platform][$name] = $hash'
    done < <(jq -r --arg platform "$platform" '.runtime.hashes[$platform] | keys[]' "$pin")
  done < <(jq -r '.runtime.hashes | keys[]' "$pin")
  template=$(jq -r .licenses.urlTemplate "$pin")
  while IFS= read -r name; do
    url=$(render_url "$template" "$version" "" "$name")
    hash=$(nix store prefetch-file --json "$url" | jq -r .hash)
    [[ $hash =~ $HASH_PATTERN ]] || fail "invalid Caveman license hash for $name: $hash"
    set_json "$pin" --arg name "$name" --arg hash "$hash" '.licenses.hashes[$name] = $hash'
  done < <(jq -r '.licenses.hashes | keys[]' "$pin")
}

caveman_pnpm_hash() {
  local root=$1 log hash
  log=$(mktemp)
  if NIX_HASH_FIX_ROOT="$root" \
    nix build --impure --no-link --expr '
      let
        flake = builtins.getFlake ("git+file://" + builtins.getEnv "NIX_HASH_FIX_ROOT");
        pkgs = import flake.inputs.nixpkgs { system = builtins.currentSystem; };
      in pkgs.fetchPnpmDeps {
        pname = "caveman";
        src = flake.inputs.caveman;
        pnpm = pkgs.pnpm_10;
        pnpmWorkspaces = [ "@caveman-ai/cli" ];
        fetcherVersion = 5;
        hash = pkgs.lib.fakeHash;
      }
    ' > /dev/null 2> "$log"; then
    rm -f "$log"
    fail "Caveman pnpm fake-hash probe unexpectedly succeeded"
  fi
  if ! hash=$(jq -Rser '
    [match("hash mismatch in fixed-output derivation \u0027[^\u0027\\n]*/[^/\u0027\\n]+-caveman-pnpm-deps\\.drv\u0027:\\s+specified:\\s+sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\\s+got:\\s+(sha256-[A-Za-z0-9+/]{43}=)"; "g") | .captures[0].string]
    | if length == 1 then .[0] else error("expected exactly one Caveman pnpm mismatch") end
  ' "$log"); then
    cat "$log" >&2
    rm -f "$log"
    fail "cannot determine Caveman pnpm hash"
  fi
  rm -f "$log"
  printf '%s\n' "$hash"
}

caveman_proxy_vendor_hash() {
  local root=$1 log hash
  log=$(mktemp)
  if NIX_HASH_FIX_ROOT="$root" \
    nix build --impure --no-link --file "$root/scripts/caveman-proxy-vendor-probe.nix" \
      > /dev/null 2> "$log"; then
    rm -f "$log"
    fail "Caveman proxy vendor fake-hash probe unexpectedly succeeded"
  fi
  if ! hash=$(jq -Rser '
    . as $log
    | [match("hash mismatch in fixed-output derivation \u0027[^\u0027\\n]*/[^/\u0027\\n]+-caveman-proxy-vendor-go-modules\\.drv\u0027:\\s+specified:\\s+sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\\s+got:\\s+(sha256-[A-Za-z0-9+/]{43}=)"; "g") | .captures[0].string]
    | if length == 1 and ([$log | scan("got:\\s+sha256-[A-Za-z0-9+/=]+") ] | length) == 1
      then .[0] else error("not a unique Caveman proxy Go module fixed-output mismatch") end
  ' "$log"); then
    cat "$log" >&2
    rm -f "$log"
    fail "cannot determine Caveman proxy vendor hash"
  fi
  rm -f "$log"
  printf '%s\n' "$hash"
}


blocks_vendor_hash() {
  local url=$1 source_hash=$2 log hash
  log=$(mktemp)
  if NIX_HASH_FIX_BLOCKS_URL="$url" NIX_HASH_FIX_BLOCKS_SOURCE_HASH="$source_hash" \
    nix build --impure --no-link --expr '
      let
        flake = builtins.getFlake ("git+file://" + toString ./.);
        pkgs = import flake.inputs.nixpkgs { system = builtins.currentSystem; };
        src = pkgs.fetchzip {
          url = builtins.getEnv "NIX_HASH_FIX_BLOCKS_URL";
          hash = builtins.getEnv "NIX_HASH_FIX_BLOCKS_SOURCE_HASH";
        };
      in (pkgs.buildGoModule {
        pname = "caveman-blocks";
        version = "vendor";
        inherit src;
        vendorHash = pkgs.lib.fakeHash;
      }).goModules
    ' > /dev/null 2> "$log"; then
    rm -f "$log"
    fail "Blocks vendor fake-hash probe unexpectedly succeeded"
  fi
  if ! hash=$(jq -Rser '
    . as $log
    | [match("hash mismatch in fixed-output derivation \u0027[^\u0027\\n]*/[^/\u0027\\n]+-caveman-blocks-vendor-go-modules\\.drv\u0027:\\s+specified:\\s+sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\\s+got:\\s+(sha256-[A-Za-z0-9+/]{43}=)"; "g") | .captures[0].string]
    | if length == 1 and ([$log | scan("got:\\s+sha256-[A-Za-z0-9+/=]+") ] | length) == 1
      then .[0] else error("not a unique Blocks Go module fixed-output mismatch") end
  ' "$log"); then
    cat "$log" >&2
    rm -f "$log"
    fail "cannot determine Blocks vendor hash"
  fi
  rm -f "$log"
  printf '%s\n' "$hash"
}

prime_bootstrap_packages() {
  jq -Rsec '
    capture("(?s)DEFAULT_RLM_EXTRA_PACKAGES\\s*:\\s*\\[\\s*\\(&str,\\s*&str,\\s*&str\\)\\s*;\\s*(?<count>[0-9]+)\\s*\\]\\s*=\\s*\\[(?<tuples>.*?)\\];")
    | . as $declaration
    | [.tuples | match("\\(\\s*\"([^\"]+)\"\\s*,\\s*\"[^\"]+\"\\s*,\\s*\"[^\"]+\"\\s*\\)"; "g") | .captures[0].string]
    | if length > 0 and length == ($declaration.count | tonumber)
      then sort | unique else error("cannot parse Rust bootstrap tuples") end
  ' "$1"
}

prime_snapshot_requirement() {
  jq -Rser '
    [match("STATE_SNAPSHOT_REQUIREMENT\\s*:\\s*&str\\s*=\\s*\"([^\"]+)\"\\s*;"; "g") | .captures[0].string]
    | if length == 1 then .[0] else error("cannot parse Rust snapshot requirement") end
  ' "$1"
}

prime_cargo_hash() {
  local root=$1 source=$2 log hash
  log=$(mktemp)
  # Only the pinned fetchCargoVendor staging output is fixed-output. Probe it
  # directly so the fake hash never builds the Cargo package or final vendor tree.
  if NIX_HASH_FIX_ROOT="$root" NIX_HASH_FIX_SOURCE="$source" \
    nix build --impure --no-link --expr '
      let
        flake = builtins.getFlake ("git+file://" + builtins.getEnv "NIX_HASH_FIX_ROOT");
        pkgs = import flake.inputs.nixpkgs { system = builtins.currentSystem; };
        src = builtins.storePath (builtins.getEnv "NIX_HASH_FIX_SOURCE");
      in (pkgs.rustPlatform.fetchCargoVendor {
        name = "prime-agent";
        inherit src;
        hash = pkgs.lib.fakeHash;
      }).vendorStaging
    ' > /dev/null 2> "$log"; then
    rm -f "$log"
    fail "Prime Agent Cargo fake-hash probe unexpectedly succeeded"
  fi
  if ! hash=$(jq -Rser '
    . as $log
    | [match("hash mismatch in fixed-output derivation \u0027[^\u0027\\n]*/[^/\u0027\\n]+-prime-agent-vendor-staging\\.drv\u0027:\\s+specified:\\s+sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\\s+got:\\s+(sha256-[A-Za-z0-9+/]{43}=)"; "g") | .captures[0].string]
    | if length == 1 and ([$log | scan("got:\\s+sha256-[A-Za-z0-9+/=]+") ] | length) == 1
      then .[0] else error("not a unique Prime Agent Cargo fixed-output mismatch") end
  ' "$log"); then
    cat "$log" >&2
    rm -f "$log"
    fail "cannot determine Prime Agent Cargo hash"
  fi
  rm -f "$log"
  printf '%s\n' "$hash"
}

update_prime_agent() {
  local root=$1 pin=$2 version template url hash key new_version dependency_url dependency_hash
  local prefetch runtime_dir runtime_lock runtime_json wheel wheel_hash cargo_hash
  local bootstrap upstream expected snapshot
  version=$(jq -r .version "$pin")
  template=$(jq -r .src.urlTemplate "$pin")
  url=$(render_url "$template" "$version")
  prefetch=$(nix store prefetch-file --unpack --json "$url") \
    || fail "cannot download Prime Agent $version source"
  hash=$(jq -er .hash <<<"$prefetch")
  runtime_dir=$(jq -er .storePath <<<"$prefetch")
  [[ $hash =~ $HASH_PATTERN ]] || fail "invalid Prime Agent source hash: $hash"
  [ -f "$runtime_dir/Cargo.toml" ] && [ -f "$runtime_dir/Cargo.lock" ] \
    || fail "Prime Agent $version Cargo workspace metadata missing"
  [ -s "$runtime_dir/models.bundled.json" ] && [ -s "$runtime_dir/mcp-services.bundled.json" ] \
    || fail "Prime Agent $version release archive is missing bundled catalogs"

  bootstrap=$runtime_dir/crates/pa-core/src/kernel/bootstrap
  upstream=$(prime_bootstrap_packages "$bootstrap/mod.rs") \
    || fail "cannot read Prime Agent $version Rust bootstrap packages"
  expected=$(jq -c .rlmExtraPackages "$pin")
  [ "$upstream" = "$expected" ] \
    || fail "Prime Agent RLM package drift: upstream=$upstream pinned=$expected"
  snapshot=$(prime_snapshot_requirement "$bootstrap/venv/version.rs") \
    || fail "cannot read Prime Agent $version Rust snapshot requirement"
  [ "$snapshot" = "$(jq -r .snapshotRequirement "$pin")" ] \
    || fail "Prime Agent snapshot requirement drift: upstream=$snapshot"

  cargo_hash=$(prime_cargo_hash "$root" "$runtime_dir")
  set_json "$pin" --arg hash "$hash" --arg cargo "$cargo_hash" \
    '.src.hash = $hash | .cargoHash = $cargo'
  runtime_lock=$runtime_dir/prime-agent-runtime/uv.lock
  [ -f "$runtime_lock" ] || fail "Prime Agent $version runtime uv.lock missing"
  [ -f "$runtime_dir/prime-agent-runtime/pyproject.toml" ] \
    || fail "Prime Agent $version runtime pyproject.toml missing"
  runtime_json=$(nix eval --impure --json --expr "builtins.fromTOML (builtins.readFile $runtime_lock)")
  while IFS= read -r key; do
    new_version=$(jq -r --arg key "$key" '
      [.package[] | select(.name == $key)] | if length == 1 then .[0].version else empty end
    ' <<<"$runtime_json")
    wheel=$(jq -r --arg key "$key" '
      [.package[] | select(.name == $key)][0].wheels
      | map(select(.url | endswith("-py3-none-any.whl")))
      | if length == 1 then .[0] else empty end
    ' <<<"$runtime_json")
    [ -n "$new_version" ] && [ -n "$wheel" ] \
      || fail "$key has no unique py3-none-any wheel in Prime Agent $version runtime lock"
    dependency_url=$(jq -r .url <<<"$wheel")
    wheel_hash=$(jq -r .hash <<<"$wheel")
    [[ $wheel_hash == sha256:* ]] || fail "invalid uv hash for $key@$new_version"
    dependency_hash=$(nix hash convert --hash-algo sha256 --to sri "${wheel_hash#sha256:}")
    set_json "$pin" \
      --arg key "$key" \
      --arg version "$new_version" \
      --arg url "$dependency_url" \
      --arg hash "$dependency_hash" \
      '.python[$key].version = $version | .python[$key].url = $url | .python[$key].hash = $hash'
  done < <(jq -r '.python | keys[]' "$pin")
}

update_contract() (
  base=$1
  omp_changed=false prime_changed=false caveman_changed=false aoe_changed=false cb365_changed=false
  candidates=() changed_pins=()
  root=$(git rev-parse --show-toplevel)
  cd "$root"
  require_command jq
  git rev-parse --verify --quiet "${base}^{commit}" >/dev/null \
    || fail "base ref does not resolve to a commit: $base"
  merge_base=$(git merge-base "$base" HEAD) \
    || fail "cannot determine merge base between $base and HEAD"
  validate_pin_files "$OMP_PIN_REL" "$PRIME_PIN_REL" "$CAVEMAN_PIN_REL" "$CB365_PIN_REL"

  if path_changed_since "$merge_base" "$OMP_PIN_REL"; then
    omp_changed=true
  fi
  if path_changed_since "$merge_base" "$PRIME_PIN_REL"; then
    prime_changed=true
  fi
  if path_changed_since "$merge_base" "$CB365_PIN_REL"; then
    cb365_changed=true
  fi
  if path_changed_since "$merge_base" flake.lock; then
    if [ "$(git show "$merge_base:flake.lock" | caveman_locked_source)" != \
      "$(git show HEAD:flake.lock | caveman_locked_source)" ]; then
      caveman_changed=true
    fi
    previous_aoe_rev=$(git show "$merge_base:flake.lock" | aoe_locked_rev) \
      || fail "invalid locked AoE source at the merge base"
    aoe_rev=$(git show HEAD:flake.lock | aoe_locked_rev) \
      || fail "invalid locked AoE source at HEAD"
    if [ "$previous_aoe_rev" != "$aoe_rev" ]; then
      aoe_changed=true
    fi
  fi
  if ! $omp_changed && ! $prime_changed && ! $caveman_changed && ! $aoe_changed && ! $cb365_changed; then
    echo "No OMP, Prime Agent, cb365, Caveman, or AoE dependency change since the merge base"
    return
  fi

  require_clean_tracked_tree
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  cp "$OMP_PIN_REL" "$work/omp.json"
  cp "$PRIME_PIN_REL" "$work/prime-agent.json"
  cp "$CAVEMAN_PIN_REL" "$work/caveman.json"
  cp "$CB365_PIN_REL" "$work/cb365.json"
  if $cb365_changed; then
    update_cb365 "$work/cb365.json"
    candidates+=("$CB365_PIN_REL")
  fi
  if $omp_changed; then
    update_omp "$work/omp.json"
    candidates+=("$OMP_PIN_REL")
  fi
  if $prime_changed; then
    update_prime_agent "$root" "$work/prime-agent.json"
    candidates+=("$PRIME_PIN_REL")
  fi
  if $caveman_changed; then
    update_caveman "$root" "$work/caveman.json"
    candidates+=("$CAVEMAN_PIN_REL")
  fi
  if $aoe_changed; then
    cp "$AOE_PIN_REL" "$work/aoe-plugins.json"
    nix shell --impure --file "$root/scripts/aoe-refresh-python.nix" \
      --command python3 -B "$root/scripts/refresh-aoe-plugins.py" --update \
      --previous-aoe-rev "$previous_aoe_rev" --aoe-rev "$aoe_rev" --pins "$work/aoe-plugins.json"
    candidates+=("$AOE_PIN_REL")
  fi
  validate_pin_files "$work/omp.json" "$work/prime-agent.json" "$work/caveman.json" \
    "$work/cb365.json"

  require_clean_tracked_tree
  for pin in "${candidates[@]}"; do
    if ! cmp -s "$work/${pin##*/}" "$pin"; then
      changed_pins+=("$pin")
    fi
  done
  if [ "${#changed_pins[@]}" -eq 0 ]; then
    return
  fi

  # Commit only the generated paths without populating the normal index first.
  # Restore their tracked contents if publication to the local branch fails.
  trap '
    status=$?
    if [ "$status" -ne 0 ]; then
      for pin in "${changed_pins[@]}"; do
        git show "HEAD:$pin" > "$pin"
      done
    fi
    rm -rf "$work"
    exit "$status"
  ' EXIT
  for pin in "${changed_pins[@]}"; do
    cp "$work/${pin##*/}" "$pin"
  done
  git -c user.name="github-actions[bot]" \
    -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
    commit --only -m "fix: refresh Nix dependency pins and hashes" -- "${changed_pins[@]}"
)

push_hash_fix() {
  local repository=$1 head_ref=$2 askpass status
  [ -n "${PUSH_TOKEN:-}" ] || fail "PUSH_TOKEN is required"
  [[ $repository =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] \
    || fail "invalid GitHub repository: $repository"
  git check-ref-format --branch "$head_ref" >/dev/null 2>&1 \
    || fail "invalid GitHub head ref: $head_ref"

  umask 077
  askpass=$(mktemp)
  cat > "$askpass" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
case ${1:-} in
  Password*) printf '%s\n' "$PUSH_TOKEN" ;;
  *) exit 1 ;;
esac
EOF
  chmod 700 "$askpass"
  if GIT_ASKPASS="$askpass" GIT_TERMINAL_PROMPT=0 \
    git -c credential.helper= -c core.hooksPath=/dev/null push \
      "https://x-access-token@github.com/${repository}.git" \
      "HEAD:refs/heads/${head_ref}"; then
    rm -f "$askpass"
  else
    status=$?
    rm -f "$askpass"
    return "$status"
  fi
}

case ${1:-} in
  validate)
    [ "$#" -eq 3 ] || fail "usage: $0 validate <root> <effective-contract.json>"
    validate_contract "$2" "$3"
    ;;
  update)
    [ "$#" -eq 2 ] || fail "usage: $0 update <base-ref>"
    update_contract "$2"
    ;;
  push)
    [ "$#" -eq 3 ] || fail "usage: $0 push <repository> <head-ref>"
    require_command git
    push_hash_fix "$2" "$3"
    ;;
  *)
    fail "usage: $0 {validate <root> <effective-contract.json>|update <base-ref>|push <repository> <head-ref>}"
    ;;
esac
