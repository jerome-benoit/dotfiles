{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.modules.programs.himalaya;
  email = config.modules.core.email;
  inherit (config.programs.himalaya) package;
  globalSettings = config.programs.himalaya.settings;

  # Normalize explicit aliases before Home Manager overlays them on folders.sent.
  # Prefer explicit lowercase sent, then the first variant in attribute name order.
  normalizeSentAlias =
    settings:
    let
      aliases = settings.mailbox.alias or { };
      keys = builtins.filter (key: lib.toLower key == "sent") (builtins.attrNames aliases);
    in
    if keys == [ ] || keys == [ "sent" ] then
      settings
    else
      settings
      // {
        mailbox = settings.mailbox // {
          alias = builtins.removeAttrs aliases keys // {
            sent = aliases.sent or aliases.${builtins.head keys};
          };
        };
      };

  # Of the storage features tested here, only m2dir is not a Cargo default.
  hasFeature =
    feature:
    builtins.elem feature (package.buildFeatures or [ ])
    || (!(package.buildNoDefaultFeatures or false) && feature != "m2dir");

  addSentCopyDefault =
    account: settings:
    let
      sentAlias =
        settings.mailbox.alias.sent or (
          if account.folders.sent != null then
            account.folders.sent
          else
            globalSettings.mailbox.alias.sent or null
        );
      # Home Manager renders IMAP in preference to standard JMAP and Maildir
      # fields, but freeform settings can add storage Himalaya selects first.
      hasPreferredStorage =
        builtins.any (backend: hasFeature backend && (settings.${backend} or null) != null)
          [
            "maildir"
            "m2dir"
            "mbox"
            "pimdir"
            "jmap"
            "gmail"
            "msgraph"
          ];
    in
    if
      account.imap != null
      && account.smtp != null
      && hasFeature "imap"
      && hasFeature "smtp"
      && !hasPreferredStorage
      && builtins.isString sentAlias
      && sentAlias != ""
      && !(settings ? message.send.save-copy)
      && (globalSettings.message.send.save-copy or null) == null
    then
      lib.recursiveUpdate settings { message.send.save-copy = "sent"; }
    else
      settings;
in
{
  options = {
    modules.programs.himalaya.enable = lib.mkEnableOption "Himalaya configuration";
    programs.himalaya.settings = lib.mkOption {
      apply = settings: if cfg.enable then normalizeSentAlias settings else settings;
    };
    accounts.email.accounts = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule (
          { name, config, ... }:
          {
            options.himalaya.settings = lib.mkOption {
              # Read the merged input, not this option's applied value.
              apply =
                settings:
                if cfg.enable && config.enable && config.himalaya.enable then
                  let
                    normalized = normalizeSentAlias settings;
                  in
                  if builtins.elem name email.selectedAccounts then
                    addSentCopyDefault config normalized
                  else
                    normalized
                else
                  settings;
            };
          }
        )
      );
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = email.enable;
        message = "himalaya: shared email account configuration must be enabled";
      }
    ];

    accounts.email.accounts = lib.genAttrs email.selectedAccounts (
      name:
      let
        account = config.accounts.email.accounts.${name};
        enabled = account.enable && account.himalaya.enable;
      in
      {
        himalaya = {
          enable = true;
          settings = lib.mkMerge (
            lib.optional (enabled && account.address != null) {
              email = account.address;
              display-name = lib.mkIf (account.realName != null) account.realName;
            }
            ++ lib.optional (enabled && account.passwordCommand != null) (
              # Workaround: Home Manager joins credential argv without shell quoting.
              # Remove when its Himalaya renderer preserves command arguments.
              lib.genAttrs
                (builtins.filter (protocol: account.${protocol} != null) [
                  "imap"
                  "smtp"
                ])
                (_: {
                  sasl.login.password.command = lib.mkOptionDefault account.passwordCommand;
                })
            )
            ++
              map
                (
                  backend:
                  let
                    api = email.definitions.${name}.${backend};
                  in
                  {
                    ${backend} = {
                      "user-id" = api.userId;
                      auth.token.command = lib.mkOptionDefault api.tokenCommand;
                    };
                  }
                )
                (
                  lib.optionals enabled (
                    builtins.filter (backend: email.definitions.${name}.${backend} != null) [
                      "gmail"
                      "msgraph"
                    ]
                  )
                )
          );
        };
        # Override only the implicit Maildir (1500), below user defaults (1000).
        # Native API accounts need no implicit Maildir; explicit user storage wins.
        maildir = lib.mkIf (
          enabled
          && account.imap == null
          && account.jmap == null
          && (
            account.smtp != null
            || builtins.any (backend: email.definitions.${name}.${backend} != null) [
              "gmail"
              "msgraph"
            ]
          )
        ) (lib.mkOverride 1490 null);
      }
    );

    programs.himalaya = {
      enable = true;
      # Workaround: Himalaya 2.2.1 attempts a configured copy after SMTP-only delivery.
      package = lib.mkOverride 1490 (
        assert lib.assertMsg (
          pkgs.himalaya.version == "2.2.1"
        ) "Review himalaya-smtp-only-save-copy.patch for this Himalaya version.";
        pkgs.himalaya.overrideAttrs (previousAttrs: {
          patches = (previousAttrs.patches or [ ]) ++ [
            ../../../patches/himalaya-smtp-only-save-copy.patch
          ];
        })
      );
      settings = {
        downloads-dir = lib.mkDefault config.xdg.userDirs.download;
        envelope.list = {
          datetime-local-tz = lib.mkDefault true;
          page-size = lib.mkDefault 50;
        };
      };
    };
  };
}
