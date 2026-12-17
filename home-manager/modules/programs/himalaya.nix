{
  config,
  lib,
  ...
}:

let
  cfg = config.modules.programs.himalaya;
  email = config.modules.core.email;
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
        sent = account.folders.sent;
      in
      {
        himalaya = {
          enable = true;
          settings = lib.mkMerge (
            lib.optional (enabled && account.address != null) {
              email = account.address;
              display-name = lib.mkIf (account.realName != null) account.realName;
            }
            ++
              lib.optional (enabled && account.smtp != null && (account.imap != null || account.maildir != null))
                {
                  # Gmail and Microsoft Graph already file sent mail.
                  message.send.save-copy = lib.mkDefault (
                    if sent != null then
                      sent
                    else if account.imap != null then
                      true
                    else
                      "Sent"
                  );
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
