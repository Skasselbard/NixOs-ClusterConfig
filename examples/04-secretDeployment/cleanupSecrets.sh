#!/usr/bin/env bash
# Reset the example's tracked secret material and remove generated files.
# This script is example-only; it is not a secret-service package.
set -euo pipefail

cd "$(dirname "$0")"

all=0
fresh=0
yes=0
usage() {
  cat <<'EOF'
Usage: cleanupSecrets.sh [--all] [--fresh] [--yes]

Reset the example's secret material.

  --fresh      simulate an uninitialized secret root instead of restoring the
               checked-in example: remove generated age keys, the root marker,
               .sops.yaml, generated sops files and the generated KeePass entry.
               Keep Passwords.kdbx and the tracked support files.
  --all        also remove ignored build outputs such as result, build and .direnv
  --yes, -y    do not ask for confirmation
EOF
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --all)
      all=1
      ;;
    --fresh)
      fresh=1
      ;;
    --yes | -y)
      yes=1
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

repo_root="$(git -C "$PWD" rev-parse --show-toplevel)"
example_root="$repo_root/examples/04-secretDeployment"
secret_root="$example_root/secrets"
config_secret_root="$repo_root/examples/00-exampleConfigs/secrets"
kdbx="$config_secret_root/Passwords.kdbx"
keepass_pass_file="$config_secret_root/keepass.pass"
keepass_entry="clusterConfig/example/machines/vm1"

restore_paths=(
  examples/04-secretDeployment/secrets
  examples/00-exampleConfigs/secrets
)
support_paths=(
  examples/00-exampleConfigs/secrets/default.nix
  examples/00-exampleConfigs/secrets/keepass.pass
  examples/00-exampleConfigs/secrets/sshKey
  examples/00-exampleConfigs/secrets/sshKey.pub
)
ignored_paths=(
  examples/04-secretDeployment/result
  examples/04-secretDeployment/build
  examples/04-secretDeployment/.direnv
)

clear_keepass_entry() {
  if [ ! -f "$kdbx" ]; then
    return 0
  fi
  if [ ! -f "$keepass_pass_file" ]; then
    echo "ERROR: missing KeePass password file: $keepass_pass_file" >&2
    exit 1
  fi

  local -a keepassxc_cmd
  if command -v keepassxc-cli >/dev/null 2>&1; then
    keepassxc_cmd=(keepassxc-cli)
  elif command -v nix >/dev/null 2>&1; then
    keepassxc_cmd=(nix shell --inputs-from "$example_root" nixpkgs#keepassxc -c keepassxc-cli)
  else
    echo "ERROR: keepassxc-cli is required to reset the example KeePass entry." >&2
    echo "Install keepassxc-cli or make Nix available so the script can run it with nix shell." >&2
    exit 1
  fi

  local password
  password="$(cat "$keepass_pass_file")"

  if ! printf '%s\n' "$password" | "${keepassxc_cmd[@]}" ls -q "$kdbx" >/dev/null 2>&1; then
    echo "ERROR: cannot open KeePass database: $kdbx" >&2
    exit 1
  fi

  if printf '%s\n' "$password" \
    | "${keepassxc_cmd[@]}" show -q -s -a Password "$kdbx" "$keepass_entry" >/dev/null 2>&1; then
    if ! printf '%s\n' "$password" \
      | "${keepassxc_cmd[@]}" rm -q "$kdbx" "$keepass_entry"; then
      echo "ERROR: failed to remove KeePass entry: $keepass_entry" >&2
      exit 1
    fi
    echo "Removed KeePass entry: $keepass_entry"
  fi

  # keepassxc-cli moves removed entries into the Recycle Bin. Remove the
  # recycled copy too so the example database has no leftover generated key.
  recycle_entry="Recycle Bin/${keepass_entry##*/}"
  if printf '%s\n' "$password" \
    | "${keepassxc_cmd[@]}" show -q -s -a Password "$kdbx" "$recycle_entry" >/dev/null 2>&1; then
    if ! printf '%s\n' "$password" \
      | "${keepassxc_cmd[@]}" rm -q "$kdbx" "$recycle_entry"; then
      echo "ERROR: failed to remove recycled KeePass entry: $recycle_entry" >&2
      exit 1
    fi
    echo "Removed recycled KeePass entry: $recycle_entry"
  fi
}

if [ "$fresh" -eq 1 ]; then
  cat <<'EOF'
This resets the example to an uninitialized secret root (fresh mode).

It removes generated age keys, the root marker, .sops.yaml, generated sops files
and the generated KeePass entry:
  clusterConfig/example/machines/vm1

It keeps the tracked support files, Passwords.kdbx and the empty secrets
directory. Use cleanupSecrets.sh without --fresh to restore committed fixtures.
EOF
else
  cat <<'EOF'
This resets the example's tracked sops files, age keys, KeePass database and
test key material from HEAD.

It discards local staged and working-tree changes under:
  examples/04-secretDeployment/secrets
  examples/00-exampleConfigs/secrets
EOF
fi

if [ "$all" -eq 1 ]; then
  echo
  echo "It also removes ignored build outputs under the example directory."
else
  echo
  echo "Use --all to also remove ignored build outputs such as result."
fi

if [ "$yes" -eq 0 ]; then
  read -r -p "Continue? [y/N] " answer
  case "$answer" in
    y | Y) ;;
    *)
      echo "Aborted."
      exit 1
      ;;
  esac
fi

if [ "$fresh" -eq 0 ]; then
  git -C "$repo_root" restore --source=HEAD --staged --worktree -- \
    "${restore_paths[@]}" \
    ":(exclude)examples/04-secretDeployment/secrets/.gitkeep"

  # Remove generated placeholders and temporary files. This does not touch the
  # cleanup script itself, even before it has been committed.
  for path in "${restore_paths[@]}"; do
    if [ -e "$repo_root/$path" ] || [ -L "$repo_root/$path" ]; then
      git -C "$repo_root" clean -fd -- "$path"
    fi
  done

  if [ "$all" -eq 1 ]; then
    # Include ignored outputs such as the result symlink and build directories.
    for path in "${restore_paths[@]}" "${ignored_paths[@]}"; do
      if [ -e "$repo_root/$path" ] || [ -L "$repo_root/$path" ]; then
        git -C "$repo_root" clean -fdx -- "$path"
      fi
    done
  fi

  mkdir -p "$secret_root"
  [ -e "$secret_root/.gitkeep" ] || : > "$secret_root/.gitkeep"
  echo "Example secrets and tracked key material reset."
else
  # Restore only the support files that are not generated by the secret
  # service; generated material is removed below.
  git -C "$repo_root" restore --source=HEAD --staged --worktree -- "${support_paths[@]}"

  mkdir -p "$secret_root"
  [ -e "$secret_root/.gitkeep" ] || : > "$secret_root/.gitkeep"
  find "$secret_root" -mindepth 1 -maxdepth 1 ! -name .gitkeep -exec rm -rf -- {} +
  rm -rf "$config_secret_root/age"

  # Remove untracked leftovers under the secret roots without touching tracked
  # support files.
  for path in "${restore_paths[@]}"; do
    if [ -e "$repo_root/$path" ] || [ -L "$repo_root/$path" ]; then
      git -C "$repo_root" clean -fd -- "$path"
    fi
  done

  if [ "$all" -eq 1 ]; then
    for path in "${restore_paths[@]}" "${ignored_paths[@]}"; do
      if [ -e "$repo_root/$path" ] || [ -L "$repo_root/$path" ]; then
        git -C "$repo_root" clean -fdx -- "$path"
      fi
    done
  fi

  mkdir -p "$secret_root"
  [ -e "$secret_root/.gitkeep" ] || : > "$secret_root/.gitkeep"
  clear_keepass_entry

  echo "Example reset to a fresh secret root."
  echo "Run:"
  echo "  mkdir -p secrets && touch secrets/.gitkeep && git add secrets/.gitkeep"
  echo "  nix run .#example.secrets.secretsInitRoot"
  echo "  nix run .#example.secrets.secretsKeyGenerateAll"
  echo "  nix run .#example.secrets.secretsSyncKeyHolders"
fi
