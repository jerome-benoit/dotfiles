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

  # Compare recipes, not names or passthru attributes: an overlay can replace
  # the source, patches, or effective Cargo flags without changing the version.
  stockPackage = pkgs.callPackage (pkgs.path + "/pkgs/by-name/hi/himalaya/package.nix") { };
  matchesPackage =
    actual: expected:
    lib.isDerivation actual
    && actual.drvPath == expected.drvPath
    && toString actual == toString expected;
  usesStockRecipe = matchesPackage pkgs.himalaya stockPackage;
  supportsPatch = stockPackage.version == "2.2.1";
  managedPackage = stockPackage.overrideAttrs (previousAttrs: {
    patches = (previousAttrs.patches or [ ]) ++ [
      ../../../patches/himalaya-smtp-only-save-copy.patch
    ];
  });
  usesManagedPackage =
    package != null && usesStockRecipe && supportsPatch && matchesPackage package managedPackage;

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
      # Home Manager prefers IMAP to standard JMAP and Maildir fields. Freeform
      # settings can select other storage; the managed build enables these
      # backends by default, but not m2dir.
      hasPreferredStorage = builtins.any (backend: (settings.${backend} or null) != null) [
        "maildir"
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
      && !hasPreferredStorage
      && builtins.isString sentAlias
      && sentAlias != ""
      && !(settings ? message.send.save-copy)
      && (globalSettings.message.send.save-copy or null) == null
      && usesManagedPackage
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
        if usesStockRecipe then
          assert lib.assertMsg supportsPatch
            "Review himalaya-smtp-only-save-copy.patch and Cargo defaults for this Himalaya version.";
          managedPackage
        else
          pkgs.himalaya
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
