{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.modules.programs.himalaya;
  email = config.modules.core.email;
  globalSettings = config.programs.himalaya.settings;
  sentAliases = lib.filterAttrs (key: _: lib.toLower key == "sent");
  globalSentAliases = sentAliases (globalSettings.mailbox.alias or { });
in
{
  options.modules.programs.himalaya = {
    enable = lib.mkEnableOption "Himalaya configuration";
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
        accountAliases =
          lib.optionalAttrs (account.folders.sent != null) { sent = account.folders.sent; }
          // (account.himalaya.settings.mailbox.alias or { });
        localSentAliases = sentAliases accountAliases;
        effectiveSentAliases = if localSentAliases == { } then globalSentAliases else localSentAliases;
        hasSentAlias =
          effectiveSentAliases != { }
          && lib.all (alias: builtins.isString alias && alias != "") (
            builtins.attrValues effectiveSentAliases
          );
      in
      {
        himalaya = {
          enable = true;
          settings = lib.mkMerge (
            lib.optional (enabled && account.address != null) {
              email = account.address;
              display-name = lib.mkIf (account.realName != null) account.realName;
            }
            ++ lib.optional (enabled && account.smtp != null && account.imap != null) {
              # Home Manager renders IMAP instead of JMAP or Maildir when IMAP is set.
              # Maildir stays opt-in because it requires a preexisting mailbox.
              # Resolve "sent" at runtime so explicit alias overrides stay effective.
              message.send.save-copy = lib.mkIf (
                hasSentAlias && (globalSettings.message.send.save-copy or null) == null
              ) (lib.mkOptionDefault "sent");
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
      package = lib.mkDefault (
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
