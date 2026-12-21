{
  lib,
  pkgs,
  secretLib,
}:

let
  inherit (builtins)
    attrNames
    concatMap
    filter
    ;

  inherit (lib)
    concatStringsSep
    escapeShellArg
    mapAttrsToList
    optionalString
    unique
    ;

  sops = "${pkgs.sops}/bin/sops";
  ssh = "${pkgs.openssh}/bin/ssh";
  ageKeygen = "${pkgs.age}/bin/age-keygen";
  jq = "${pkgs.jq}/bin/jq";
  yq = "${pkgs.yq-go}/bin/yq";
  keepassxc = "${pkgs.keepassxc}/bin/keepassxc-cli";
  git = "${pkgs.git}/bin/git";
  realpath = "${pkgs.coreutils}/bin/realpath";
  targetResolver = import ../../network/deploymentTarget.nix { inherit lib; };

  targetHostOf =
    { machine, machineName, clusterName, clusterConfig }:
    targetResolver.resolve {
      inherit clusterConfig clusterName;
      nodeName = machine.name or machineName;
      targetHost = machine.deployment.targetHost or null;
    };

  shellList = values: concatStringsSep " " (map escapeShellArg values);

  sopsRootResolve =
    service:
    let
      spec = secretLib.sopsRootSpec service;
      osPath = if spec.osPath == null then "" else spec.osPath;
    in
    ''
      sops_root_store=${escapeShellArg spec.nixPath}
      sops_root_source=${escapeShellArg spec.sourcePath}
      sops_root_os=${escapeShellArg osPath}
      export PATH="${pkgs.coreutils}/bin:${pkgs.git}/bin:${pkgs.gnugrep}/bin:${pkgs.gnused}/bin:$PATH"

      # Find the nearest enclosing flake without requiring Git. This is enough
      # for explicit osPath configurations, which may be used outside a repo.
      find_flake_root() {
        flake_root="$PWD"
        while [ "$flake_root" != "/" ] && [ ! -f "$flake_root/flake.nix" ]; do
          flake_root="$(dirname "$flake_root")"
        done
        if [ ! -f "$flake_root/flake.nix" ]; then
          flake_root=""
        fi
      }

      find_git_root() {
        repo_root="$(${git} -C "$PWD" rev-parse --show-toplevel 2>/dev/null)" || return 1
      }

      # Only expand the forms documented in sopsRoot.osPath. Do not use eval:
      # it would execute arbitrary shell text from the configuration.
      expand_os_path() {
        local expanded="$1"
        case "$expanded" in
          "~") expanded="$HOME" ;;
          "~/"*) expanded="$HOME/''${expanded:2}" ;;
          '$HOME'|'$HOME/'*) expanded="$HOME''${expanded:5}" ;;
        esac
        printf '%s' "$expanded"
      }

      resolve_sops_root() {
        find_flake_root
        if [ -n "$sops_root_os" ]; then
          expanded="$(expand_os_path "$sops_root_os")"
          case "$expanded" in
            /*) sops_root="$expanded" ;;
            *)
              if [ -n "$flake_root" ]; then
                sops_root="$flake_root/$expanded"
              else
                sops_root="$PWD/$expanded"
              fi
              ;;
          esac
          sops_root="$(${realpath} -m -- "$sops_root")"
        else
          if ! find_git_root; then
            echo "ERROR: cannot determine the Git repository root for the sops root." >&2
            echo "Run this helper from inside the flake, or configure sopsRoot.osPath." >&2
            exit 1
          fi
          if [ -z "$flake_root" ]; then
            echo "ERROR: cannot find an enclosing flake.nix." >&2
            echo "Run this helper from inside the flake, or configure sopsRoot.osPath." >&2
            exit 1
          fi
          case "$flake_root" in
            "$repo_root"|"$repo_root"/*) ;;
            *)
              echo "ERROR: the enclosing flake is outside the current Git repository." >&2
              exit 1
              ;;
          esac
          if [ "$flake_root" = "$repo_root" ]; then
            flake_prefix=""
          else
            flake_prefix="''${flake_root#"$repo_root"/}/"
          fi
          # `sops_root_store` is a copied store path (for example
          # /nix/store/<hash>-secrets), so map the source-layout path back to
          # the working tree instead of slicing the store path directly.
          case "$sops_root_source" in
            /nix/store/*)
              sops_root_rel="''${sops_root_source#/nix/store/*/}"
              case "$sops_root_rel" in
                "$flake_prefix"*) sops_root_rel="''${sops_root_rel#"$flake_prefix"}" ;;
              esac
              sops_root="$sops_root_rel"
              ;;
            *) sops_root="$sops_root_source" ;;
          esac
        fi
        if [ -n "$flake_root" ]; then
          cd "$flake_root"
        fi
        sops_config="$sops_root/.sops.yaml"
      }

      resolve_sops_root

      sops_path() {
        case "$1" in
          /*) printf '%s' "$1" ;;
          *) printf '%s/%s' "$sops_root" "$1" ;;
        esac
      }
    '';

  sopsRootPreamble =
    { service, clusterName }:
    let
      clusterArg = escapeShellArg clusterName;
    in
    sopsRootResolve service
    + ''
      marker="$sops_root/.secret-service-root"
      if [ ! -f "$sops_root_store/.secret-service-root" ]; then
        echo "ERROR: missing secret-service root marker in the evaluated sops root:" >&2
        echo "  $sops_root_store/.secret-service-root" >&2
        echo "" >&2
        echo "Run the root initializer first:" >&2
        echo "  nix run .#${clusterName}.secrets.secretsInitRoot" >&2
        exit 1
      fi
      if [ ! -f "$marker" ]; then
        echo "ERROR: missing secret-service root marker in the working tree:" >&2
        echo "  $marker" >&2
        echo "" >&2
        echo "Commit the marker and re-run Nix so the evaluated sops root contains it." >&2
        exit 1
      fi
      marker_schema="$(${yq} -r '.schema // ""' "$marker" 2>/dev/null || true)"
      marker_root_id="$(${yq} -r '.rootId // ""' "$marker" 2>/dev/null || true)"
      marker_clusters="$(${yq} -r '.clusters[]?' "$marker" 2>/dev/null || true)"
      if [ "$marker_schema" != "1" ] || [ -z "$marker_root_id" ]; then
        echo "ERROR: malformed secret-service root marker: $marker" >&2
        echo "Expected schema 1 and a non-empty rootId." >&2
        exit 1
      fi
      if ! printf '%s\n' "$marker_clusters" | grep -qxF ${clusterArg}; then
        echo "ERROR: secret-service root marker does not list cluster '${clusterName}'." >&2
        echo "  marker: $marker" >&2
        exit 1
      fi
      if ! cmp -s "$sops_root_store/.secret-service-root" "$marker"; then
        echo "ERROR: secret-service root marker mismatch." >&2
        echo "  evaluated: $sops_root_store/.secret-service-root" >&2
        echo "  working:   $marker" >&2
        echo "" >&2
        echo "Run this helper from inside the flake, commit the marker, or configure:" >&2
        echo "  sopsRoot = { nixPath = ./secrets; osPath = 'secrets'; };" >&2
        exit 1
      fi
    '';

  sopsRootPreambleOptional =
    { service, clusterName }:
    sopsRootResolve service
    + ''
      if [ ! -f "$sops_root_store/.secret-service-root" ] || [ ! -f "$sops_root/.secret-service-root" ]; then
        echo "WARNING: secret-service root marker is missing; run:" >&2
        echo "  nix run .#${clusterName}.secrets.secretsInitRoot" >&2
      fi
    '';

  keySourceManagedInSync =
    keySource:
    keySource.type != "native"
    || keySource.native.publicKey != null
    || keySource.native.publicKeyFile != null;

  secretEntries =
    {
      service,
      clusterName,
      machine,
      machineName,
      includeAllClusterSecrets ? false,
    }:
    let
      clusterSecrets = service.secrets or { };
      machineSecrets = builtins.removeAttrs (machine.secrets or { }) [ "templates" ];
      mk = scope: user: secretName: secret: {
        sopsFile = secretLib.secretSopsFileCommand {
          inherit
            service
            clusterName
            scope
            secret
            ;
          machineName = if scope == "machine" then machineName else null;
        };
        key = if secret.key != null then secret.key else "${user}/${secretName}";
        format = secret.format;
      };
    in
    concatMap (
      user:
      map (
        secretName:
        mk "cluster" user secretName clusterSecrets.${user}.${secretName}
      ) (
        filter (
          secretName:
          includeAllClusterSecrets
          || secretLib.clusterSecretVisibleToMachine {
            inherit service machineName;
            secret = clusterSecrets.${user}.${secretName};
          }
        ) (attrNames clusterSecrets.${user})
      )
    ) (attrNames clusterSecrets)
    ++ concatMap (
      user:
      mapAttrsToList (secretName: secret: mk "machine" user secretName secret) machineSecrets.${user}
    ) (attrNames machineSecrets);

  uniqueFiles = entries: unique (map (entry: entry.sopsFile) entries);

  sshTargetOf =
    { machine, machineName, clusterName, clusterConfig }:
    let
      user = machine.deployment.targetUser or "root";
      host = targetHostOf { inherit machine machineName clusterName clusterConfig; };
    in
    if host == null || host == "" then
      ""
    else
      "${optionalString (user != null && user != "") "${user}@"}${host}";

  sshArgsOf =
    machine:
    let
      port = machine.deployment.targetPort or null;
    in
    "-o BatchMode=yes -o StrictHostKeyChecking=accept-new"
    + optionalString (port != null) " -p ${toString port}";

  mkCheckBody =
    {
      service,
      clusterName,
      machine,
      machineName,
      clusterConfig,
    }:
    let
      entries = secretEntries {
        inherit
          service
          clusterName
          machine
          machineName
          ;
      };
      files = uniqueFiles entries;
      keySource = machine.deployment.secrets.keySource;
      targetHost = let resolved = targetHostOf { inherit machine machineName clusterName clusterConfig; }; in if resolved == null then "" else resolved;
      target = sshTargetOf { inherit machine machineName clusterName clusterConfig; };
      sshArgs = sshArgsOf machine;
      targetKeyFile = escapeShellArg keySource.targetKeyFile;
      expectedKeyCommand = secretLib.keySourcePublicKeyCommand keySource;
      checkCommands = map (
        entry:
        secretLib.keyCheck {
          inherit sops;
          file = entry.sopsFile;
          fileShell = "$(sops_path ${escapeShellArg entry.sopsFile})";
          key = entry.key;
          format = entry.format;
        }
      ) entries;
      keyEnv = secretLib.keySourceEnv keySource;
      selected = secretLib.selectedNodes service;
      fileRecipients = managedFileRecipients {
        inherit service clusterName clusterConfig;
      };
      nodeCommand = nodeName: {
        name = nodeName;
        command = secretLib.keySourcePublicKeyCommand (
          secretLib.keySourceOf (secretLib.nodeByName clusterConfig nodeName)
        );
      };
      nodeCommands = map nodeCommand selected;
      adminCommand = secretLib.keySourcePublicKeyCommand (secretLib.adminKeySourceOf clusterConfig);
      publicKeyCase = concatStringsSep "\n" (
        [ ''
          "admin") key="$(
            ${adminCommand}
          )" ;;
        '' ]
        ++ map (
          node:
          ''
            ${escapeShellArg node.name}) key="$(
              ${node.command}
            )" ;;
          ''
        ) nodeCommands
      );
      expectedRecipientNames = file: [ "admin" ] ++ (fileRecipients.${file} or [ ]);
      recipientCases = concatStringsSep "\n" (
        map (
          file:
          "${escapeShellArg file}) expected_names=(${shellList (expectedRecipientNames file)}) ;;"
        ) files
      );
    in
    ''
      set -euo pipefail
      ${sopsRootPreambleOptional { inherit service clusterName; }}
      echo "Checking sops files for ${machineName}..."

      for file in ${shellList files}; do
        sops_file="$(sops_path "$file")"
        [ -f "$sops_file" ] || {
          echo "ERROR: sops file does not exist: $sops_file" >&2
          exit 1
        }
        if [ ! -s "$sops_file" ]; then
          echo "ERROR: sops file is empty: $sops_file" >&2
          echo "It is an empty placeholder with no recipient metadata or declared keys." >&2
          echo "Populate declared secrets with secretSet or secretEdit before deployment:" >&2
          echo "  nix run .#${clusterName}.secretSet -- --key <user>/<secret>" >&2
          echo "  nix run .#${clusterName}.${machineName}.secretSet -- --key <user>/<secret>" >&2
          exit 1
        fi
      done

      ${keyEnv}
      export SOPS_CONFIG="$sops_config"

      if [ "${keySource.type}" = "age" ] || [ "${keySource.type}" = "keepass" ]; then
        if [ -n ${escapeShellArg targetHost} ]; then
          ${ssh} ${sshArgs} ${escapeShellArg target} "test -s ${targetKeyFile}" || {
            echo "ERROR: age key file is missing on ${machineName}: ${keySource.targetKeyFile}" >&2
            exit 1
          }
        elif [ ! -s ${targetKeyFile} ]; then
          echo "ERROR: age key file is missing: ${keySource.targetKeyFile}" >&2
          exit 1
        fi
      fi

      expected_key=""
      ${
        if expectedKeyCommand == "" then
          ""
        else
          ''
            expected_key="$(
              ${expectedKeyCommand}
            )"
          ''
      }

      if [ -z "$expected_key" ] && [ "${keySource.type}" != "native" ]; then
        echo "ERROR: could not derive the public key for ${machineName}" >&2
        exit 1
      fi

      if [ -n "$expected_key" ]; then
        target_key_tmp="$(mktemp)"
        trap 'rm -f "$target_key_tmp" "''${__secret_service_key_file:-}"' EXIT
        if [ -n ${escapeShellArg targetHost} ]; then
          ${ssh} ${sshArgs} ${escapeShellArg target} "cat -- ${targetKeyFile}" > "$target_key_tmp" || {
            echo "ERROR: could not read age key file on ${machineName}: ${keySource.targetKeyFile}" >&2
            exit 1
          }
          actual_key="$(${ageKeygen} -y "$target_key_tmp" 2>/dev/null || true)"
        elif [ -s ${targetKeyFile} ]; then
          actual_key="$(${ageKeygen} -y ${targetKeyFile} 2>/dev/null || true)"
        else
          actual_key=""
        fi
        if [ -z "$actual_key" ] || [ "$actual_key" != "$expected_key" ]; then
          echo "ERROR: target age key does not match the configured source" >&2
          echo "  expected: $expected_key" >&2
          echo "  actual:   $actual_key" >&2
          echo "" >&2
          echo "Install the expected key with:" >&2
          echo "  nix run .#${clusterName}.${machineName}.secretsInstallKey" >&2
          exit 1
        fi

        for file in ${shellList files}; do
          sops_file="$(sops_path "$file")"
          ${pkgs.gnugrep}/bin/grep -qF "$expected_key" "$sops_file" || {
            echo "ERROR: $sops_file is not encrypted to the current machine key." >&2
            echo "  expected: $expected_key" >&2
            echo "" >&2
            echo "This usually means the key was rotated but sops files were not updated." >&2
            echo "Run:" >&2
            echo "  nix run .#${clusterName}.secrets.secretsSyncKeyHolders" >&2
            echo "" >&2
            echo "Then install the new target key:" >&2
            echo "  nix run .#${clusterName}.${machineName}.secretsInstallKey" >&2
            exit 1
          }
        done
      fi

      public_key_for() {
        local name="$1"
        local key=""
        case "$name" in
      ${publicKeyCase}
          *)
            echo "ERROR: no public key available for '$name'" >&2
            return 1
            ;;
        esac
        if [ -z "$key" ]; then
          echo "ERROR: no public key available for '$name'" >&2
          return 1
        fi
        printf '%s\n' "$key"
      }

      echo "Checking recipients..."
      for file in ${shellList files}; do
        sops_file="$(sops_path "$file")"
        case "$file" in
          *.yaml|*.yml|*.json)
            expected_names=()
            case "$file" in
      ${recipientCases}
            esac
            expected_recipients=""
            for name in "''${expected_names[@]}"; do
              expected_recipients="$expected_recipients$(public_key_for "$name")"$'\n'
            done
            expected_recipients="$(printf '%s' "$expected_recipients" | sort -u)"
            actual_recipients="$(${yq} -r '.sops.age[]?.recipient' "$sops_file" 2>/dev/null | sort -u)"
            if [ "$actual_recipients" != "$expected_recipients" ]; then
              echo "ERROR: unexpected recipient set in $sops_file" >&2
              echo "  expected:" >&2
              printf '%s\n' "$expected_recipients" | sed 's/^/    /' >&2
              echo "  actual:" >&2
              printf '%s\n' "$actual_recipients" | sed 's/^/    /' >&2
              echo "Run:" >&2
              echo "  nix run .#${clusterName}.secrets.secretsSyncKeyHolders" >&2
              exit 1
            fi
            ;;
          *)
            echo "WARNING: skipping recipient check for non-structured sops file: $file" >&2
            ;;
        esac
      done

      echo "Checking declared keys..."
      ${concatStringsSep "\n" checkCommands}

      echo "Secret check passed for ${machineName}."
    '';

  mkInstallKeyBody =
    {
      machine,
      clusterName,
      machineName,
      clusterConfig,
    }:
    let
      keySource = machine.deployment.secrets.keySource;
      keepassEntry = secretLib.keepassEntry {
        inherit clusterName machineName;
        keepass = keySource.keepass;
      };
      target = sshTargetOf { inherit machine machineName clusterName clusterConfig; };
      sshArgs = sshArgsOf machine;
      keyFile = escapeShellArg keySource.targetKeyFile;
      installFromStdin = if target == "" then
        "umask 077; mkdir -p \"$(dirname ${keyFile})\"; cat > ${keyFile}; chmod 600 ${keyFile}"
      else
        "${ssh} ${sshArgs} ${escapeShellArg target} \"umask 077; mkdir -p \\\"$(dirname ${keyFile})\\\"; cat > ${keyFile}; chmod 600 ${keyFile}\"";
      verifyInstalledKey = ''
        expected_key="$(
          ${secretLib.keySourcePublicKeyCommand keySource}
        )"
        target_key_tmp="$(mktemp)"
        ${if target == "" then "cat -- ${keyFile}" else "${ssh} ${sshArgs} ${escapeShellArg target} \"cat -- ${keyFile}\""} > "$target_key_tmp"
        actual_key="$(${ageKeygen} -y "$target_key_tmp" 2>/dev/null || true)"
        rm -f "$target_key_tmp"
        if [ -z "$actual_key" ] || [ "$actual_key" != "$expected_key" ]; then
          echo "ERROR: installed key does not match the configured source" >&2
          echo "  expected: $expected_key" >&2
          echo "  actual:   $actual_key" >&2
          exit 1
        fi
        echo "Verified installed key: $actual_key"
      '';
    in
    if keySource.type == "age" then
      ''
        echo "Installing age key from ${keySource.age.sourceKeyFile}..."
        test -s ${escapeShellArg (toString keySource.age.sourceKeyFile)} || {
          echo "ERROR: age source key is missing: ${keySource.age.sourceKeyFile}" >&2
          exit 1
        }
        ${installFromStdin} < ${escapeShellArg (toString keySource.age.sourceKeyFile)}
        ${verifyInstalledKey}
      ''
    else if keySource.type == "keepass" then
      ''
        echo "Extracting age key from KeePass entry ${keepassEntry}..."
        tmp_key="$(mktemp)"
        trap 'rm -f "$tmp_key"' EXIT
        ${secretLib.keepassExtractCommand (keySource.keepass // { entry = keepassEntry; })} > "$tmp_key"
        test -s "$tmp_key" || { echo "ERROR: KeePass entry did not yield an age key" >&2; exit 1; }
        ${installFromStdin} < "$tmp_key"
        ${verifyInstalledKey}
      ''
    else
      ''
        echo "Key source type '${keySource.type}' needs no key installation."
      '';

  mkInstallKeyScript =
    {
      clusterConfig,
      machineName,
    }:
    let
      machine = secretLib.machineOf clusterConfig;
      clusterName = secretLib.clusterNameOf clusterConfig;
      service = secretLib.serviceOf clusterConfig;
      installBody = mkInstallKeyBody { inherit machine clusterName machineName clusterConfig; };
    in
    ''
      set -euo pipefail
      ${sopsRootResolve service}

      ${installBody}

      echo "Key installation/check complete for ${machineName}."
      echo "Deploy secret changes through the normal system deployment."
    '';

  mkKeyGenerateScript =
    {
      clusterConfig,
      keySource,
      keyName,
      nextCommands ? "",
    }:
    let
      clusterName = secretLib.clusterNameOf clusterConfig;
      service = secretLib.serviceOf clusterConfig;
      keepass = keySource.keepass;
      keepassEntryValue = secretLib.keepassEntry {
        inherit clusterName keepass;
        machineName = keyName;
      };
      keepassWithEntry = keepass // { entry = keepassEntryValue; };
      keySourceWithEntry =
        if keySource.type == "keepass" then
          keySource // { keepass = keepassWithEntry; }
        else
          keySource;
      keyFileArg = secretLib.keepassKeyFileArg keepassWithEntry;
      passwordCommand = secretLib.keepassPasswordCommand keepassWithEntry;
      passwordSetup = optionalString (passwordCommand != "") ''
        password="$(${passwordCommand})"
      '';
      keepassExtract =
        if keySource.type == "keepass" then
          secretLib.keepassExtractCommand keepassWithEntry
        else
          "";
      keepassDb = escapeShellArg (if keepass.databasePath == null then "" else toString keepass.databasePath);
      keepassCreateKeyFileArg = optionalString (keepass.keyFilePath != null) (
        "--set-key-file ${escapeShellArg keepass.keyFilePath}"
      );
      keepassEntry = escapeShellArg keepassEntryValue;
      publicCommand = secretLib.keySourcePublicKeyCommand keySourceWithEntry;
    in
    ''
      set -euo pipefail
      ${sopsRootResolve service}

      force=0
      if [ "${"$"}{1:-}" = "--force" ]; then
        force=1
      fi

      case "${keySource.type}" in
        age)
          source=${escapeShellArg (if keySource.age.sourceKeyFile == null then "" else keySource.age.sourceKeyFile)}
          if [ -e "$source" ] && [ "$force" -ne 1 ]; then
            echo "ERROR: $source already exists; pass --force to overwrite it." >&2
            exit 1
          fi
          if [ -e "$source" ]; then
            echo "WARNING: overwriting existing age key: $source" >&2
          fi
          mkdir -p "$(dirname "$source")"
          tmp_key="$(mktemp)"
          trap 'rm -f "$tmp_key"' EXIT
          rm -f "$tmp_key"
          ${ageKeygen} -o "$tmp_key" >/dev/null 2>&1
          install -m 600 "$tmp_key" "$source"
          public_key="$(${ageKeygen} -y "$source")"
          printf 'Wrote age key: %s\nPublic key: %s\n' "$source" "$public_key"
          ;;
        keepass)
          tmp_key="$(mktemp)"
          trap 'rm -f "$tmp_key"' EXIT
          rm -f "$tmp_key"
          ${ageKeygen} -o "$tmp_key" >/dev/null 2>&1
          ${passwordSetup}
          entry_key="$(grep '^AGE-SECRET' "$tmp_key")"
          test -n "$entry_key" || { echo "ERROR: generated age key has no private identity line" >&2; exit 1; }
          if [ ! -e ${keepassDb} ]; then
            if [ -z "''${password:-}" ]; then
              echo "ERROR: KeePass database does not exist: ${keepassDb}" >&2
              echo "Configure keepass.passwordFile or keepass.passwordCommand so it can be created." >&2
              exit 1
            fi
            mkdir -p "$(dirname ${keepassDb})"
            printf '%s\n%s\n' "$password" "$password" \
              | ${keepassxc} db-create -q -p ${keepassCreateKeyFileArg} ${keepassDb}
          fi
          if [ "$force" -ne 1 ] && ${keepassExtract} >/dev/null 2>&1; then
            echo "ERROR: KeePass entry already exists: ${keepassEntryValue}; pass --force to overwrite it." >&2
            exit 1
          fi
          ensure_keepass_group() {
            local group="$1"
            local current=""
            local part
            IFS='/' read -ra parts <<< "$group"
            for part in "''${parts[@]}"; do
              [ -z "$part" ] && continue
              current="''${current:+$current/}$part"
              if [ -n "''${password:-}" ]; then
                if ! printf '%s\n' "$password" | ${keepassxc} ls -q ${keyFileArg} ${keepassDb} "$current" >/dev/null 2>&1; then
                  printf '%s\n' "$password" | ${keepassxc} mkdir -q ${keyFileArg} ${keepassDb} "$current"
                fi
              else
                if ! ${keepassxc} ls -q ${keyFileArg} ${keepassDb} "$current" >/dev/null 2>&1; then
                  ${keepassxc} mkdir -q ${keyFileArg} ${keepassDb} "$current"
                fi
              fi
            done
          }
          entry_group="$(dirname ${keepassEntry})"
          [ "$entry_group" != "." ] && ensure_keepass_group "$entry_group"
          if [ -n "${"$"}{password:-}" ]; then
            if ${keepassExtract} >/dev/null 2>&1; then
              printf '%s\n%s\n' "$password" "$entry_key" | ${keepassxc} edit -q -p ${keyFileArg} ${keepassDb} ${keepassEntry}
              echo "WARNING: overwrote existing KeePass entry: ${keepassEntryValue}" >&2
            else
              printf '%s\n%s\n' "$password" "$entry_key" | ${keepassxc} add -q -p ${keyFileArg} ${keepassDb} ${keepassEntry}
            fi
          else
            if ${keepassExtract} >/dev/null 2>&1; then
              ${keepassxc} edit -q -p ${keyFileArg} ${keepassDb} ${keepassEntry}
              echo "WARNING: overwrote existing KeePass entry: ${keepassEntryValue}" >&2
            else
              ${keepassxc} add -q -p ${keyFileArg} ${keepassDb} ${keepassEntry}
            fi
          fi
          public_key="$(
            ${publicCommand}
          )"
          printf 'Wrote KeePass entry: %s\nPublic key: %s\n' ${keepassEntry} "$public_key"
          ;;
        ssh)
          public_key="$(
            ${publicCommand}
          )"
          printf 'SSH key sources are verify-only. Public key: %s\n' "$public_key"
          ;;
        native)
          echo "ERROR: native key sources are not generated by this service." >&2
          exit 1
          ;;
      esac

      ${nextCommands}
    '';

  mkSecretsKeyGenerateScript =
    {
      clusterConfig,
      machineName,
    }:
    let
      machine = secretLib.machineOf clusterConfig;
      clusterName = secretLib.clusterNameOf clusterConfig;
      keySource = machine.deployment.secrets.keySource;
    in
    mkKeyGenerateScript {
      inherit clusterConfig keySource;
      keyName = machineName;
      nextCommands = optionalString (keySource.type == "age" || keySource.type == "keepass") ''
        echo ""
        echo "Next:"
        echo "  nix run .#${clusterName}.secrets.secretsSyncKeyHolders"
        echo "  nix run .#${clusterName}.${machineName}.secretsInstallKey"
      '';
    };

  mkAdminKeyGenerateScript =
    { clusterConfig }:
    let
      clusterName = secretLib.clusterNameOf clusterConfig;
      keySource = secretLib.adminKeySourceOf clusterConfig;
    in
    mkKeyGenerateScript {
      inherit clusterConfig keySource;
      keyName = "admin";
      nextCommands = optionalString (keySource.type == "age" || keySource.type == "keepass") ''
        echo ""
        echo "Next:"
        echo "  nix run .#${clusterName}.secrets.secretsSyncKeyHolders"
      '';
    };

  mkSecretsKeyGenerateAllScript =
    { clusterConfig }:
    let
      service = secretLib.serviceOf clusterConfig;
      clusterName = secretLib.clusterNameOf clusterConfig;
      adminTarget = {
        name = "admin";
        keySource = secretLib.adminKeySourceOf clusterConfig;
      };
      machineTargets = map (
        name:
        let
          machine = secretLib.nodeByName clusterConfig name;
        in
        {
          inherit name;
          keySource = machine.deployment.secrets.keySource;
        }
      ) (secretLib.selectedNodes service);
      managedTargets = filter (
        target: target.keySource.type == "age" || target.keySource.type == "keepass"
      ) ([ adminTarget ] ++ machineTargets);
      managedFiles = attrNames (managedFileRecipients {
        inherit service clusterName clusterConfig;
      });
      commands = map (
        target:
        "${pkgs.writeShellScriptBin "secretsKeyGenerate-${target.name}" (
          mkKeyGenerateScript {
            inherit clusterConfig;
            inherit (target) keySource;
            keyName = target.name;
          }
        )}/bin/secretsKeyGenerate-${target.name}"
      ) managedTargets;
    in
    ''
      set -euo pipefail
      ${sopsRootResolve service}

      existing_sops=0
      for file in ${shellList managedFiles}; do
        sops_file="$(sops_path "$file")"
        if [ -s "$sops_file" ]; then
          if [ "$existing_sops" -eq 0 ]; then
            echo "ERROR: refusing to regenerate all keys because managed sops files already contain data:" >&2
          fi
          echo "  $sops_file" >&2
          existing_sops=1
        fi
      done
      if [ "$existing_sops" -eq 1 ]; then
        echo "" >&2
        echo "Replacing every key holder at once would leave no identity able to decrypt and re-wrap these files." >&2
        echo "Restore the previous key material, reset to an empty root, or replace one host key while keeping the admin key available." >&2
        exit 1
      fi

      ${optionalString (managedTargets == [ ]) ''
        echo "No managed age or KeePass key sources to generate."
      ''}
      for command in ${shellList commands}; do
        echo "=== $command ==="
        "$command" "$@"
      done
    '';

  mkSecretEditScript =
    {
      clusterConfig,
      machineName ? null,
      scope,
      group ? null,
    }:
    let
      service = secretLib.serviceOf clusterConfig;
      clusterName = secretLib.clusterNameOf clusterConfig;
      file = secretLib.resolveSopsFileCommand {
        inherit
          service
          clusterName
          scope
          ;
        machineName = if scope == "machine" then machineName else null;
        value = if group == null then null else "cluster/${group}";
      };
      keyEnv = secretLib.keySourceEnv (
        if scope == "machine" then
          (secretLib.machineOf clusterConfig).deployment.secrets.keySource
        else
          secretLib.adminKeySourceOf clusterConfig
      );
    in
    ''
      set -euo pipefail
      ${sopsRootPreamble { inherit service clusterName; }}
      export SOPS_CONFIG="$sops_config"
      ${keyEnv}
      sops_file="$(sops_path ${escapeShellArg file})"
      if [ ! -s "$sops_file" ]; then
        mkdir -p "$(dirname "$sops_file")"
        printf '%s\n' '{}' \
          | ${sops} --encrypt --filename-override "$sops_file" --output "$sops_file" /dev/stdin
      fi
      ${sops} edit "$sops_file" "$@"
    '';

  mkSecretSetScript =
    {
      clusterConfig,
      machineName ? null,
      scope,
      group ? null,
    }:
    let
      service = secretLib.serviceOf clusterConfig;
      clusterName = secretLib.clusterNameOf clusterConfig;
      defaultFile = secretLib.resolveSopsFileCommand {
        inherit
          service
          clusterName
          scope
          ;
        machineName = if scope == "machine" then machineName else null;
        value = if group == null then null else "cluster/${group}";
      };
      includeAllClusterSecrets = scope == "cluster";
      entries = secretEntries {
        inherit
          service
          clusterName
          includeAllClusterSecrets
          ;
        machine = if scope == "machine" then secretLib.machineOf clusterConfig else { secrets = { }; };
        machineName = if scope == "machine" then machineName else "";
      };
      selectedEntries = if group == null then entries else filter (entry: entry.sopsFile == defaultFile) entries;
      fileCase = concatStringsSep "\n" (
        map (entry: "    ${escapeShellArg entry.key}) file=${escapeShellArg entry.sopsFile} ;;") selectedEntries
      );
      declaredKeys = unique (map (entry: entry.key) selectedEntries);
      declaredKeyLines = optionalString (declaredKeys != [ ]) ''
            echo "Declared keys:" >&2
            printf '  %s\n' ${shellList declaredKeys} >&2
            echo "" >&2
      '';
      secretKey = user: secretName: secret: if secret.key != null then secret.key else "${user}/${secretName}";
      groupOfSopsFile =
        secret:
        let
          value = secret.sopsFile or null;
        in
        if value != null && lib.isString value && lib.hasPrefix "cluster/" value then
          let
            groupName = lib.removePrefix "cluster/" value;
          in
          if groupName != "" && !(lib.hasInfix "/" groupName) then groupName else null
        else
          null;
      clusterHintEntries = concatMap (
        user:
        map (
          secretName:
          let
            secret = service.secrets.${user}.${secretName};
            key = secretKey user secretName secret;
            groupName = groupOfSopsFile secret;
            groupCommand =
              lib.optional (groupName != null && builtins.hasAttr groupName (service.groups or { })) (
                "${clusterName}.secrets.${secretLib.groupPackageName "Set" groupName}"
              );
          in
          {
            inherit key;
            commands = [ "${clusterName}.secrets.secretSet" ] ++ groupCommand;
          }
        ) (attrNames service.secrets.${user})
      ) (attrNames (service.secrets or { }));
      machineHintEntries = concatMap (
        nodeName:
        let
          node = secretLib.nodeByName clusterConfig nodeName;
        in
        if node == null then
          [ ]
        else
          let
            machineSecrets = builtins.removeAttrs (node.secrets or { }) [ "templates" ];
          in
          concatMap (
            user:
            map (
              secretName:
              {
                key = secretKey user secretName machineSecrets.${user}.${secretName};
                commands = [ "${clusterName}.${nodeName}.secretSet" ];
              }
            ) (attrNames machineSecrets.${user})
          ) (attrNames machineSecrets)
      ) (secretLib.selectedNodes service);
      hintCommandsByKey = builtins.foldl' (
        acc: entry:
        let
          existing = acc.${entry.key} or [ ];
        in
        acc // { ${entry.key} = unique (existing ++ entry.commands); }
      ) { } (clusterHintEntries ++ machineHintEntries);
      hintCase = concatStringsSep "\n" (
        map (
          key:
          let
            commandLines = map (command: "  nix run .#${command} -- --key ${key}") hintCommandsByKey.${key};
          in
          "    ${escapeShellArg key}) hint=${escapeShellArg (concatStringsSep "\n  or:\n" commandLines)} ;;"
        ) (attrNames hintCommandsByKey)
      );
      genericHint =
        if scope == "machine" then
          "Declare the secret under machines.${machineName}.secrets.<user>.<secret>, then run:\n  nix run .#${clusterName}.secrets.secretsSyncKeyHolders"
        else if group != null then
          "Declare the secret under services.secrets.secrets.<user>.<secret> with sopsFile = \"cluster/${group}\", then run:\n  nix run .#${clusterName}.secrets.secretsSyncKeyHolders"
        else
          "Declare the secret under services.secrets.secrets.<user>.<secret>, then run:\n  nix run .#${clusterName}.secrets.secretsSyncKeyHolders";
      keyEnv = secretLib.keySourceEnv (
        if scope == "machine" then
          (secretLib.machineOf clusterConfig).deployment.secrets.keySource
        else
          secretLib.adminKeySourceOf clusterConfig
      );
    in
    ''
            set -euo pipefail
            ${sopsRootPreamble { inherit service clusterName; }}
            export SOPS_CONFIG="$sops_config"
            key=""
            if [ "${"$"}{1:-}" = "--key" ]; then
              shift
              key="${"$"}{1:-}"
            else
              key="${"$"}{1:-}"
            fi
            if [ -z "$key" ]; then
              echo "Usage: secretSet --key <user>/<secret> < value" >&2
              exit 1
            fi
            file=""
            case "$key" in
      ${fileCase}
            esac
            if [ -z "$file" ]; then
              echo "ERROR: secret '$key' is not declared for this command." >&2
              echo "" >&2
      ${declaredKeyLines}
              hint=""
              case "$key" in
      ${hintCase}
              esac
              if [ -n "$hint" ]; then
                printf 'Hint:\n%s\n' "$hint" >&2
              else
                echo "Hint:" >&2
                printf '  %s\n' ${escapeShellArg genericHint} >&2
              fi
              exit 1
            fi
            ${keyEnv}
            key_path="$(printf '%s' "$key" | ${jq} -Rr 'split("/") | if any(. == "") then error("secret key contains an empty path segment") else map("[" + @json + "]") | join("") end')"
            sops_file="$(sops_path "$file")"
            if [ ! -s "$sops_file" ]; then
              mkdir -p "$(dirname "$sops_file")"
              printf '%s\n' '{}' | ${sops} --encrypt --filename-override "$sops_file" --output "$sops_file" /dev/stdin
            fi
            value_json="$(cat | ${jq} -Rs .)"
            printf '%s' "$value_json" | ${sops} set --value-stdin "$sops_file" "$key_path"
    '';

  mergeFileRecipients =
    entries:
    builtins.foldl' (
      acc: entry:
      if builtins.hasAttr entry.file acc then
        acc // { ${entry.file} = unique (acc.${entry.file} ++ entry.recipients); }
      else
        acc // { ${entry.file} = unique entry.recipients; }
    ) { } entries;

  managedFileRecipients =
    {
      service,
      clusterName,
      clusterConfig,
    }:
    let
      selected = secretLib.selectedNodes service;
      managedNode =
        nodeName:
        keySourceManagedInSync (
          secretLib.keySourceOf (secretLib.nodeByName clusterConfig nodeName)
        );
      managedSelected = filter managedNode selected;
      groups = attrNames (service.groups or { });
      machineFile = nodeName: {
        file = secretLib.resolveSopsFileCommand {
          inherit service clusterName;
          scope = "machine";
          machineName = nodeName;
        };
        recipients = [ nodeName ];
      };
      groupFile = group: {
        file = secretLib.resolveSopsFileCommand {
          inherit service clusterName;
          scope = "cluster";
          value = "cluster/${group}";
        };
        recipients = filter managedNode service.groups.${group};
      };
      clusterFile = {
        file = secretLib.resolveSopsFileCommand {
          inherit service clusterName;
          scope = "cluster";
        };
        recipients = managedSelected;
      };
      entriesForNode =
        nodeName:
        if !(managedNode nodeName) then
          [ ]
        else
          let
            machine = secretLib.nodeByName clusterConfig nodeName;
          in
          map (
            entry:
            {
              file = entry.sopsFile;
              recipients = [ nodeName ];
            }
          ) (secretEntries {
            inherit service clusterName;
            machineName = nodeName;
            machine = machine;
          });
    in
    mergeFileRecipients (
      [ clusterFile ]
      ++ map machineFile managedSelected
      ++ map groupFile groups
      ++ concatMap entriesForNode selected
    );

  mkSyncKeyHoldersScript =
    { clusterConfig }:
    let
      service = secretLib.serviceOf clusterConfig;
      clusterName = secretLib.clusterNameOf clusterConfig;
      selected = secretLib.selectedNodes service;
      managedSelected = filter (
        nodeName: keySourceManagedInSync (secretLib.keySourceOf (secretLib.nodeByName clusterConfig nodeName))
      ) selected;
      nativeSkipped = filter (
        nodeName: !(keySourceManagedInSync (secretLib.keySourceOf (secretLib.nodeByName clusterConfig nodeName)))
      ) selected;
      fileRecipients = managedFileRecipients {
        inherit service clusterName clusterConfig;
      };
      managedFiles = attrNames fileRecipients;
      nodeCommand = nodeName: {
        name = nodeName;
        command = secretLib.keySourcePublicKeyCommand (
          secretLib.keySourceOf (secretLib.nodeByName clusterConfig nodeName)
        );
      };
      nodeCommands = map nodeCommand managedSelected;
      adminCommand = secretLib.keySourcePublicKeyCommand (secretLib.adminKeySourceOf clusterConfig);
      publicKeyCase = concatStringsSep "\n" (
        [ ''
          "admin") key="$(
            ${adminCommand}
          )" ;;
        '' ]
        ++ map (
          node:
          ''
            ${escapeShellArg node.name}) key="$(
              ${node.command}
            )" ;;
          ''
        ) nodeCommands
      );
      fileRules = map (
        file:
        "append_rule_file ${escapeShellArg file} ${shellList fileRecipients.${file}}"
      ) managedFiles;
      declaredFiles = unique (
        concatMap (
          nodeName:
          map (entry: entry.sopsFile) (
            secretEntries {
              inherit service clusterName;
              machineName = nodeName;
              machine = secretLib.nodeByName clusterConfig nodeName;
              includeAllClusterSecrets = true;
            }
          )
        ) (secretLib.selectedNodes service)
      );
      adminKeyEnv = secretLib.keySourceEnv (secretLib.adminKeySourceOf clusterConfig);
    in
    ''
      set -euo pipefail
      ${sopsRootPreamble { inherit service clusterName; }}
      ${optionalString (nativeSkipped != [ ]) ''
        echo "WARNING: skipping unmanaged native key sources: ${concatStringsSep " " nativeSkipped}" >&2
      ''}
      public_key_cache="$(mktemp -d)"
      config_tmp="$(mktemp "$sops_config.XXXXXX")"
      backup_dir="$(mktemp -d)"
      backup_index="$backup_dir/index"
      : > "$backup_index"
      cleanup() {
        status=$?
        if [ "$status" -ne 0 ]; then
          while IFS=$'\t' read -r original backup; do
            [ -n "$original" ] && cp -a "$backup" "$original"
          done < "$backup_index"
        fi
        rm -rf "$public_key_cache" "$backup_dir"
        [ -e "$config_tmp" ] && rm -f "$config_tmp"
        [ -n "''${__secret_service_key_file:-}" ] && rm -f "$__secret_service_key_file"
        exit "$status"
      }
      trap cleanup EXIT

      public_key_for() {
        local name="$1"
        local cache="$public_key_cache/$name"
        if [ -f "$cache" ]; then
          cat "$cache"
          return 0
        fi
        local key=""
        case "$name" in
      ${publicKeyCase}
          *)
            echo "ERROR: no public key available for '$name'. Configure its key source or native.publicKey." >&2
            return 1
            ;;
        esac
        if [ -z "$key" ]; then
          echo "ERROR: no public key available for '$name'. Configure its key source or native.publicKey." >&2
          return 1
        fi
        printf '%s\n' "$key" > "$cache"
        printf '%s\n' "$key"
      }

      regex_escape() {
        local input="$1"
        local output=""
        local char
        local i
        for ((i=0; i<''${#input}; i++)); do
          char="''${input:i:1}"
          case "$char" in
            '['|']'|'\'|'.'|'^'|'$'|'*'|'+'|'?'|'('|')'|'{'|'}'|'|') output="''${output}\\''${char}" ;;
            *) output="''${output}''${char}" ;;
          esac
        done
        printf '%s' "$output"
      }
      append_rule_file() {
        local file="$1"
        local regex
        shift
        # The sops configuration lives in sopsRoot, so sops matches path_regex
        # against paths relative to that directory.
        regex="$(regex_escape "$file")"
        append_rule "^$regex$" "$@"
      }

      append_rule() {
        local regex="$1"
        shift
        printf '  - path_regex: %s\n' "$regex" >> "$config_tmp"
        printf '    key_groups:\n' >> "$config_tmp"
        printf '      - age:\n' >> "$config_tmp"
        local used=" "
        local name key
        for name in admin "$@"; do
          case "$used" in
            *" $name "*) continue ;;
          esac
          used="$used$name "
          key="$(public_key_for "$name")" || return 1
          if [ -z "$key" ]; then
            echo "ERROR: key source for '$name' did not produce a public key." >&2
            return 1
          fi
          printf '          - %s\n' "$key" >> "$config_tmp"
        done
      }

      printf 'creation_rules:\n' >> "$config_tmp"
      ${concatStringsSep "\n" fileRules}

      if [ -f "$sops_config" ] && cmp -s "$config_tmp" "$sops_config"; then
        config_changed=0
      else
        config_changed=1
      fi

      export SOPS_CONFIG="$config_tmp"
      ${adminKeyEnv}
      trap cleanup EXIT
      if [ -z "${"$"}{SOPS_AGE_KEY_FILE:-}" ] && [ -z "${"$"}{SOPS_AGE_SSH_PRIVATE_KEY_FILE:-}" ]; then
        echo "ERROR: configure services.secrets.adminKeySource, or export SOPS_AGE_KEY_FILE/SOPS_AGE_SSH_PRIVATE_KEY_FILE." >&2
        exit 1
      fi

      backup_file() {
        local file="$1"
        local backup
        backup="$(mktemp "$backup_dir/file.XXXXXX")"
        cp -a "$file" "$backup"
        printf '%s\t%s\n' "$file" "$backup" >> "$backup_index"
      }

      empty_files=()
      for file in ${shellList declaredFiles}; do
        sops_file="$(sops_path "$file")"
        if [ ! -s "$sops_file" ]; then
          empty_files+=("$sops_file")
        fi
      done

      echo "Updating file keys..."
      for file in ${shellList managedFiles}; do
        sops_file="$(sops_path "$file")"
        [ -s "$sops_file" ] || continue
        echo "  $sops_file"
        backup_file "$sops_file"
        if ! ${sops} updatekeys --yes "$sops_file"; then
          echo "ERROR: could not update key holders for $sops_file." >&2
          echo "The current admin key must decrypt the existing data key before it can re-wrap it." >&2
          echo "If all keys were regenerated on an existing root, restore the previous key material or use an old admin key to re-wrap the files." >&2
          exit 1
        fi
      done

      if [ "$config_changed" -eq 1 ]; then
        echo "Recipient configuration changed; rotating data keys..."
        for file in ${shellList managedFiles}; do
          sops_file="$(sops_path "$file")"
          [ -s "$sops_file" ] || continue
          ${sops} rotate --in-place "$sops_file"
        done
      fi

      mv "$config_tmp" "$sops_config"
      echo "Wrote $sops_config"
      echo "Key-holder files updated. Review the changed sops files and $sops_config."
      if [ "''${#empty_files[@]}" -gt 0 ]; then
        echo "WARNING: ''${#empty_files[@]} managed sops file(s) are still empty:" >&2
        for sops_file in "''${empty_files[@]}"; do
          echo "  $sops_file" >&2
        done
        echo "Empty files are placeholders; they have no recipient metadata or declared keys." >&2
        echo "Populate declared secrets with secretSet or secretEdit before deployment:" >&2
        echo "  nix run .#${clusterName}.secretSet -- --key <user>/<secret>" >&2
        echo "  nix run .#${clusterName}.<machine>.secretSet -- --key <user>/<secret>" >&2
      fi
    '';

  sopsMutationPreamble = ''
    backup_dir="$(mktemp -d)"
    backup_index="$backup_dir/index"
    : > "$backup_index"
    cleanup() {
      status=$?
      if [ "$status" -ne 0 ]; then
        while IFS=$'\t' read -r original backup; do
          [ -n "$original" ] && cp -a "$backup" "$original"
        done < "$backup_index"
      fi
      rm -rf "$backup_dir"
      [ -n "''${__secret_service_key_file:-}" ] && rm -f "$__secret_service_key_file"
      exit "$status"
    }
    trap cleanup EXIT
    backup_file() {
      local file="$1"
      local backup
      backup="$(mktemp "$backup_dir/file.XXXXXX")"
      cp -a "$file" "$backup"
      printf '%s\t%s\n' "$file" "$backup" >> "$backup_index"
    }
  '';

  mkUpdateKeysScript =
    {
      clusterConfig,
      rotate ? false,
      group ? null,
    }:
    let
      service = secretLib.serviceOf clusterConfig;
      clusterName = secretLib.clusterNameOf clusterConfig;
      adminKeyEnv = secretLib.keySourceEnv (secretLib.adminKeySourceOf clusterConfig);
      command = if rotate then "rotate --in-place" else "updatekeys --yes";
      fileRecipients = managedFileRecipients {
        inherit service clusterName clusterConfig;
      };
      files =
        if group == null then
          attrNames fileRecipients
        else
          [
            (secretLib.resolveSopsFileCommand {
              inherit service clusterName;
              scope = "cluster";
              value = "cluster/${group}";
            })
          ];
    in
    ''
      set -euo pipefail
      ${sopsRootPreamble { inherit service clusterName; }}
      export SOPS_CONFIG="$sops_config"
      ${adminKeyEnv}
      if [ -z "${"$"}{SOPS_AGE_KEY_FILE:-}${"$"}{SOPS_AGE_SSH_PRIVATE_KEY_FILE:-}" ]; then
        echo "ERROR: configure services.secrets.adminKeySource, or export SOPS_AGE_KEY_FILE/SOPS_AGE_SSH_PRIVATE_KEY_FILE." >&2
        exit 1
      fi
      ${sopsMutationPreamble}
      for file in ${shellList files}; do
        sops_file="$(sops_path "$file")"
        [ -s "$sops_file" ] || continue
        echo "  $sops_file"
        backup_file "$sops_file"
        ${sops} ${command} "$sops_file"
      done
    '';

  mkInitRootScript =
    { clusterConfig }:
    let
      service = secretLib.serviceOf clusterConfig;
      clusterName = secretLib.clusterNameOf clusterConfig;
      fqdn = clusterConfig.clusters.this.fqdn or "";
      files = attrNames (managedFileRecipients {
        inherit service clusterName clusterConfig;
      });
    in
    ''
      set -euo pipefail
      force=0
      if [ "''${1:-}" = "--force" ]; then
        force=1
      fi
      ${sopsRootResolve service}
      marker="$sops_root/.secret-service-root"
      mkdir -p "$sops_root"
      for file in ${shellList files}; do
        sops_file="$(sops_path "$file")"
        mkdir -p "$(dirname "$sops_file")"
        [ -e "$sops_file" ] || : > "$sops_file"
      done
      if [ -f "$marker" ] && [ "$force" -ne 1 ]; then
        echo "Root marker already exists: $marker"
        echo "Placeholder sops files ensured."
        echo "Populate declared secrets with secretSet or secretEdit before deployment."
        exit 0
      fi
      root_id="$(cat /proc/sys/kernel/random/uuid)"
      cat > "$marker" <<EOF
schema: 1
rootId: $root_id
clusters:
  - ${clusterName}
fqdn:
  - ${fqdn}
EOF
      echo "Wrote root marker: $marker"
      echo ""
      echo "Populate declared secrets with secretSet or secretEdit before deployment."
      echo ""
      echo "Add it to Git and re-run Nix:"
      git_root_hint="$flake_root"
      [ -n "$git_root_hint" ] || git_root_hint="$PWD"
      echo "  git -C '$git_root_hint' add -- '$marker'"
    '';

  mkCheckScript =
    { clusterConfig, machineName }:
    let
      service = secretLib.serviceOf clusterConfig;
      clusterName = secretLib.clusterNameOf clusterConfig;
      machine = secretLib.machineOf clusterConfig;
    in
    pkgs.writeShellScriptBin "secretsCheck" (mkCheckBody {
      inherit
        service
        clusterName
        clusterConfig
        machine
        machineName
        ;
    });

in
{
  inherit
    mkAdminKeyGenerateScript
    mkCheckScript
    mkInitRootScript
    mkSecretsKeyGenerateAllScript
    mkSecretEditScript
    mkSecretsKeyGenerateScript
    mkSecretSetScript
    mkSyncKeyHoldersScript
    mkUpdateKeysScript
    mkInstallKeyScript
    ;
}
