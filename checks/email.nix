{
  home-manager,
  pkgs,
  sops-nix,
  self,
}:

let
  lib = pkgs.lib;
  constants = import ../constants.nix;
  emailHomes = builtins.filter (home: home.config.modules.core.email.enable) (
    builtins.attrValues self.homeConfigurations
  );
  specialisationContracts = map (
    home:
    let
      config =
        (home.extendModules {
          modules = [
            {
              modules.programs.ortie.settings.accounts.msgraph.client-id = "approved-client";
              accounts.email.accounts.work = {
                enable = true;
                address = lib.mkForce "corporate@example.invalid";
                himalaya = {
                  enable = true;
                  settings.email = lib.mkForce "corporate@example.invalid";
                  settings.msgraph.auth.token.command = [
                    "ortie"
                    "token"
                    "show"
                    "-a"
                    "msgraph"
                  ];
                };
              };
            }
          ];
        }).config;
    in
    {
      personal = config.specialisation.personal.configuration;
      work = config.specialisation.work.configuration;
    }
  ) emailHomes;
  localEmailContracts = map (
    home:
    let
      child =
        spec:
        (home.extendModules {
          modules = [
            {
              modules.core.email.enable = lib.mkForce false;
              modules.programs.himalaya.enable = lib.mkForce false;
              specialisation.${spec}.configuration = {
                modules.core.email.enable = lib.mkOverride 10 true;
                modules.programs.himalaya.enable = lib.mkOverride 10 true;
              };
            }
          ];
        }).config.specialisation.${spec}.configuration;
    in
    {
      personal = child "personal";
      work = child "work";
    }
  ) emailHomes;
  inactiveBrokerConfigurations =
    map (module: approvedClientConfiguration.extendModules { modules = [ module ]; })
      [
        { accounts.email.accounts.work.enable = false; }
        {
          modules.core.email.selectedAccounts = lib.mkForce [
            "primary"
            "gmail"
          ];
        }
        { accounts.email.accounts.work.himalaya.settings.msgraph.auth.token.command = graphTokenCommand; }
      ];
  disabledApprovedConfiguration = approvedClientConfiguration.extendModules {
    modules = [ { programs.himalaya.enable = lib.mkForce false; } ];
  };
  manualBrokerConfiguration = disabledApprovedConfiguration.extendModules {
    modules = [
      {
        modules.programs.ortie.settings.accounts.manual = {
          client-id = "manual-client";
          storage.read.command = [ "false" ];
          storage.write.command = [ "false" ];
        };
      }
    ];
  };

  mkTransport = host: port: {
    inherit host port;
    authentication = "login";
    tls = {
      enable = true;
      useStartTls = false;
    };
  };

  mkAccount = folders: {
    identity = "personal";
    aliases = [ ];
    inherit folders;
    imap = mkTransport "imap.example.invalid" 993;
    smtp = mkTransport "smtp.example.invalid" 465;
    credential.type = "password";
  };

  privateConfig = {
    identity = {
      fullName = "Email Test";
      username = "email-test";
      gpg = {
        keyId = "0000000000000000";
        fingerprint = "0000000000000000000000000000000000000000";
      };
      telegram.userId = "0";
    };
    personal = {
      email = "email-test@example.invalid";
      domain = "example.invalid";
    };
    work = {
      email = "email-test-work@example.invalid";
      employer = "Test";
      jobTitle = "Test";
      gheHostname = "ghe.example.invalid";
      username = "email-test-work";
      tenantId = "00000000-0000-0000-0000-000000000000";
    };
    hosts.server = "server.example.invalid";
    email = {
      defaultAccount = "primary";
      oauth.gmail.clientId = "email-test.apps.googleusercontent.com";
      accounts = {
        primary = mkAccount {
          inbox = "INBOX";
          sent = null;
          drafts = null;
          trash = "Trash";
        };
        disabled = mkAccount {
          inbox = "INBOX";
          sent = "Sent";
          drafts = "Drafts";
          trash = "Trash";
        };
        secondary =
          lib.recursiveUpdate
            (mkAccount {
              inbox = "INBOX";
              sent = "Sent";
              drafts = "Drafts";
              trash = "Trash";
            })
            {
              identity = "work";
              imap = {
                host = "starttls.example.invalid";
                port = 143;
                authentication = "login";
                tls = {
                  enable = true;
                  useStartTls = true;
                };
              };
              smtp = null;
            };
        unselected = mkAccount {
          inbox = "INBOX";
          sent = "Sent";
          drafts = "Drafts";
          trash = "Trash";
        };
        gmail = {
          identity = "personal";
          address = "email-test-gmail@example.invalid";
          folders = {
            inbox = "INBOX";
            sent = "SENT";
            drafts = "DRAFT";
            trash = "TRASH";
          };
          gmail = {
            tokenCommand = [
              "ortie"
              "token"
              "show"
              "-a"
              "gmail"
            ];
          };
        };
        work = {
          identity = "work";
          folders = {
            inbox = "INBOX";
            sent = "Sent Items";
            drafts = "Drafts";
            trash = "Deleted Items";
          };
          msgraph = {
            userId = "me";
            tokenCommand = [
              "ortie"
              "token"
              "show"
              "-a"
              "msgraph"
            ];
          };
        };
      };
    };
  };

  configuration = home-manager.lib.homeManagerConfiguration {
    inherit pkgs;
    extraSpecialArgs = {
      inherit constants privateConfig;
    };
    modules = [
      sops-nix.homeManagerModules.sops
      ../home-manager/modules/core/constants.nix
      ../home-manager/modules/core/email.nix
      ../home-manager/modules/programs/himalaya.nix
      ../home-manager/modules/programs/ortie.nix
      {
        home = {
          username = "email-test";
          homeDirectory = "/home/email-test";
          stateVersion = "26.05";
        };

        modules = {
          core.email = {
            enable = true;
            selectedAccounts = [
              "primary"
              "secondary"
              "disabled"
              "work"
              "gmail"
            ];
          };
          programs.himalaya.enable = true;
          programs.ortie.enable = true;
        };

        programs.himalaya.settings.downloads-dir = "/home/email-test/Downloads";

        accounts.email.accounts.disabled.enable = false;
        sops = {
          age.keyFile = "/home/email-test/.config/sops/age/keys.txt";
          defaultSopsFile = ../secrets/credentials.enc.yaml;
        };
      }
    ];
  };
  insecureConfiguration = configuration.extendModules {
    modules = [
      {
        accounts.email.accounts.primary.imap.tls.enable = lib.mkForce false;
      }
    ];
  };
  noTransportConfiguration = configuration.extendModules {
    modules = [
      {
        accounts.email.accounts.primary = {
          imap = lib.mkForce null;
          smtp = lib.mkForce null;
        };
      }
    ];
  };
  authenticationConfiguration = configuration.extendModules {
    modules = [
      {
        accounts.email.accounts.primary.imap.authentication = lib.mkForce "plain";
      }
    ];
  };
  primaryConfiguration = configuration.extendModules {
    modules = [
      {
        accounts.email.accounts = {
          primary.primary = lib.mkForce false;
          secondary.primary = lib.mkForce true;
        };
      }
    ];
  };

  credentialConfiguration = configuration.extendModules {
    modules = [
      {
        accounts.email.accounts.primary.passwordCommand = lib.mkForce [
          "${pkgs.coreutils}/bin/printf"
          "%s"
          "synthetic space $HOME;literal"
        ];
      }
    ];
  };
  overrideCredentialConfiguration = credentialConfiguration.extendModules {
    modules = [
      {
        accounts.email.accounts.primary.himalaya.settings = lib.genAttrs [ "imap" "smtp" ] (_: {
          sasl.login.password.command = lib.mkDefault [
            "${pkgs.coreutils}/bin/printf"
            "%s"
            "override space $HOME;literal"
          ];
        });
      }
    ];
  };
  graphTokenCommand = [
    "${pkgs.coreutils}/bin/printf"
    "%s"
    "graph token with spaces $HOME;literal"
  ];
  overrideGraphConfiguration = configuration.extendModules {
    modules = [
      {
        accounts.email.accounts.work.himalaya.settings.msgraph.auth.token.command = graphTokenCommand;
      }
    ];
  };
  smtpOnlyConfiguration = configuration.extendModules {
    modules = [ { accounts.email.accounts.primary.imap = lib.mkForce null; } ];
  };
  explicitMaildirConfiguration = smtpOnlyConfiguration.extendModules {
    modules = [ { accounts.email.accounts.primary.maildir = lib.mkDefault { path = "explicit"; }; } ];
  };
  sentCopyMaildirConfiguration = explicitMaildirConfiguration.extendModules {
    modules = [
      { accounts.email.accounts.primary.himalaya.settings.message.send.save-copy = "Stored"; }
    ];
  };
  sentCopyJmapConfiguration = smtpOnlyConfiguration.extendModules {
    modules = [
      {
        accounts.email.accounts.primary = {
          folders.sent = lib.mkForce "Sent Items";
          jmap.sessionUrl = "https://jmap.example.invalid/.well-known/jmap";
        };
      }
    ];
  };
  sentFolderConfiguration = configuration.extendModules {
    modules = [ { accounts.email.accounts.primary.folders.sent = lib.mkForce "Sent Items"; } ];
  };
  sentAliasConfiguration = sentFolderConfiguration.extendModules {
    modules = [
      {
        accounts.email.accounts.primary.himalaya.settings.mailbox.alias = {
          SENT = "Archive/Envoyés";
          saved = "Archive/Saved";
        };
      }
    ];
  };
  canonicalSentAliasConfiguration = sentAliasConfiguration.extendModules {
    modules = [
      { accounts.email.accounts.primary.himalaya.settings.mailbox.alias.sent = "Canonical Sent"; }
    ];
  };
  withSentCopySettings =
    settings:
    sentFolderConfiguration.extendModules {
      modules = [ { accounts.email.accounts.primary.himalaya.settings = settings; } ];
    };
  preferredStorageConfigs =
    lib.mapAttrs (backend: settings: withSentCopySettings { ${backend} = settings; })
      {
        maildir.root = "/home/email-test/Maildir";
        mbox.root = "/home/email-test/Mbox";
        pimdir.root = "/home/email-test/Pimdir";
        jmap.server = "https://jmap.example.invalid/.well-known/jmap";
        gmail.auth.token.command = [ "false" ];
        msgraph.auth.token.command = [ "false" ];
      };
  stockM2dirConfiguration = withSentCopySettings { m2dir.root = "/home/email-test/M2dir"; };
  withHimalayaPackage =
    package:
    sentFolderConfiguration.extendModules {
      modules = [ { programs.himalaya.package = lib.mkDefault package; } ];
    };
  stockPackageConfiguration = withHimalayaPackage pkgs.himalaya;
  pathPackageConfiguration = withHimalayaPackage "${pkgs.himalaya}";
  explicitStockCopyConfiguration = stockPackageConfiguration.extendModules {
    modules = [
      { accounts.email.accounts.primary.himalaya.settings.message.send.save-copy = "Explicit Sent"; }
    ];
  };
  withHimalayaOverlay =
    base: override:
    base.extendModules {
      modules = [ { nixpkgs.overlays = [ (_: prev: { himalaya = override prev; }) ]; } ];
    };
  replacementPackageConfiguration = withHimalayaPackage pkgs.hello;
  replacementOverlayConfiguration = withHimalayaOverlay sentFolderConfiguration (prev: prev.hello);
  m2dirCargoOverrides = [
    { cargoBuildFeatures = [ "m2dir" ]; }
    { cargoBuildFlags = [ "--features=m2dir" ]; }
  ];
  primarySaveCopy =
    c: c.config.accounts.email.accounts.primary.himalaya.settings.message.send.save-copy or null;
  standardStorageConfiguration = sentFolderConfiguration.extendModules {
    modules = [
      {
        accounts.email.accounts.primary = {
          maildir.path = "unused-maildir";
          jmap.sessionUrl = "https://jmap.example.invalid/.well-known/jmap";
        };
      }
    ];
  };
  overriddenPackageConfiguration = withHimalayaPackage null;
  disabledSentCopyConfiguration = sentAliasConfiguration.extendModules {
    modules = [
      { accounts.email.accounts.primary.himalaya.settings.message.send.save-copy = lib.mkDefault false; }
    ];
  };
  globalSentAliasConfiguration = configuration.extendModules {
    modules = [ { programs.himalaya.settings.mailbox.alias.SENT = "Sent Items"; } ];
  };
  emptySentAliasConfiguration = globalSentAliasConfiguration.extendModules {
    modules = [
      { accounts.email.accounts.primary.himalaya.settings.mailbox.alias.sent = ""; }
    ];
  };
  globalSentCopyConfiguration = sentFolderConfiguration.extendModules {
    modules = [ { programs.himalaya.settings.message.send.save-copy = false; } ];
  };
  withGraphDefinition =
    definition:
    configuration.extendModules {
      specialArgs.privateConfig = privateConfig // {
        email = privateConfig.email // {
          accounts = privateConfig.email.accounts // {
            work = definition;
          };
        };
      };
    };
  ortieGraphConfiguration =
    (withGraphDefinition (
      privateConfig.email.accounts.work // { msgraph.tokenCommand = graphTokenCommand; }
    )).extendModules
      {
        modules = [
          {
            accounts.email.accounts.work.himalaya.settings.msgraph.auth.token.command = [
              "ortie"
              "token"
              "show"
              "-a"
              "msgraph"
            ];
          }
        ];
      };
  disabledGraphConfigurations = map (module: configuration.extendModules { modules = [ module ]; }) [
    { accounts.email.accounts.work.enable = false; }
    { accounts.email.accounts.work.himalaya.enable = lib.mkForce false; }
    { programs.himalaya.enable = lib.mkForce false; }
  ];
  invalidGraphConfigurations = [
    (withGraphDefinition (
      privateConfig.email.accounts.work
      // {
        msgraph = {
          tokenCommand = [ ];
        };
      }
    ))
    (withGraphDefinition (privateConfig.email.accounts.work // { msgraph = { }; }))
  ]
  ++
    lib.concatMap
      (protocol: [
        (withGraphDefinition (
          privateConfig.email.accounts.work
          // {
            ${protocol} = mkTransport "mixed.example.invalid" 993;
          }
        ))
        (configuration.extendModules {
          modules = [
            {
              accounts.email.accounts.work.${protocol} = lib.mkForce (mkTransport "mixed.example.invalid" 993);
            }
          ];
        })
      ])
      [
        "imap"
        "smtp"
      ];
  approvedClientConfiguration = configuration.extendModules {
    modules = [ { modules.programs.ortie.settings.accounts.msgraph.client-id = "approved-client"; } ];
  };
  approvedClient =
    approvedClientConfiguration.config.modules.programs.ortie.settings.accounts.msgraph;
  withoutGraphConfiguration = configuration.extendModules {
    modules = [ { modules.core.email.selectedAccounts = lib.mkForce [ "primary" ]; } ];
  };
  withGmailDefinition =
    definition:
    configuration.extendModules {
      specialArgs.privateConfig = privateConfig // {
        email = privateConfig.email // {
          accounts = privateConfig.email.accounts // {
            gmail = definition;
          };
        };
      };
    };
  gmailExternalConfiguration = configuration.extendModules {
    modules = [
      { accounts.email.accounts.gmail.himalaya.settings.gmail.auth.token.command = graphTokenCommand; }
    ];
  };
  gmailOrtieConfiguration =
    (withGmailDefinition (
      privateConfig.email.accounts.gmail // { gmail.tokenCommand = graphTokenCommand; }
    )).extendModules
      {
        modules = [
          {
            accounts.email.accounts.gmail.himalaya.settings.gmail.auth.token.command = [
              "ortie"
              "token"
              "show"
              "-a"
              "gmail"
            ];
          }
        ];
      };
  disabledGmailConfigurations = map (module: configuration.extendModules { modules = [ module ]; }) [
    { accounts.email.accounts.gmail.enable = false; }
    { accounts.email.accounts.gmail.himalaya.enable = lib.mkForce false; }
    { programs.himalaya.enable = lib.mkForce false; }
  ];
  invalidGmailConfigurations = [
    (withGmailDefinition (
      privateConfig.email.accounts.gmail
      // {
        gmail = {
          tokenCommand = [ ];
        };
      }
    ))
    (withGmailDefinition (privateConfig.email.accounts.gmail // { gmail = { }; }))
    (withGmailDefinition (
      privateConfig.email.accounts.gmail // { msgraph.tokenCommand = graphTokenCommand; }
    ))
    (withGmailDefinition (privateConfig.email.accounts.gmail // { credential.type = "password"; }))
    (configuration.extendModules {
      specialArgs.privateConfig = lib.recursiveUpdate privateConfig {
        email.accounts.primary.credential.type = null;
      };
    })
  ]
  ++
    map
      (
        protocol:
        configuration.extendModules {
          modules = [
            {
              accounts.email.accounts.gmail.${protocol} = lib.mkForce (mkTransport "mixed.example.invalid" 993);
            }
          ];
        }
      )
      [
        "imap"
        "smtp"
      ];
  workDefaultConfiguration = configuration.extendModules {
    modules = [ { modules.core.email.defaultAccount = "work"; } ];
  };
  canonicalGmailConfiguration = configuration.extendModules {
    modules = [
      { accounts.email.accounts.gmail.address = lib.mkForce "canonical-gmail@example.invalid"; }
    ];
  };
  explicitGmailMaildirConfiguration = configuration.extendModules {
    modules = [
      { accounts.email.accounts.gmail.maildir = lib.mkDefault { path = "explicit-gmail"; }; }
    ];
  };
  alternateAddressConfiguration = configuration.extendModules {
    specialArgs.privateConfig = lib.recursiveUpdate privateConfig {
      email.accounts.primary.address = "alternate-primary@example.invalid";
    };
  };
  explicitLoginConfiguration = configuration.extendModules {
    specialArgs.privateConfig = lib.recursiveUpdate privateConfig {
      email.accounts.primary = {
        address = "alternate-primary@example.invalid";
        userName = "server-login";
      };
    };
  };

  cfg = configuration.config;
  canonicalAccounts = builtins.attrNames cfg.accounts.email.accounts;
  emailSecrets = builtins.filter (lib.hasPrefix "email-") (builtins.attrNames cfg.sops.secrets);
  himalayaConfig = cfg.xdg.configFile."himalaya/config.toml".source;
  insecureEvaluation = builtins.tryEval insecureConfiguration.activationPackage;
  noTransportEvaluation = builtins.tryEval noTransportConfiguration.activationPackage;
  authenticationEvaluation = builtins.tryEval authenticationConfiguration.activationPackage;
  primaryEvaluation = builtins.tryEval primaryConfiguration.activationPackage;
in
assert
  canonicalAccounts == [
    "disabled"
    "gmail"
    "primary"
    "secondary"
    "work"
  ];
assert
  cfg.modules.core.email.activeAccounts == [
    "primary"
    "secondary"
    "work"
    "gmail"
  ];
assert
  emailSecrets == [
    "email-primary-password"
    "email-secondary-password"
  ];
assert !insecureEvaluation.success;
assert !noTransportEvaluation.success;
assert !authenticationEvaluation.success;
assert !primaryEvaluation.success;
assert builtins.all (
  c: !(builtins.tryEval c.activationPackage.drvPath).success
) invalidGraphConfigurations;
assert builtins.all (
  c: !(builtins.tryEval c.activationPackage.drvPath).success
) invalidGmailConfigurations;
assert approvedClient.client-id == "approved-client";
assert approvedClient.auto-refresh && builtins.elem "offline_access" approvedClient.scopes;
assert lib.hasSuffix "/approved-client" (lib.last approvedClient.storage.read.command);
assert lib.hasSuffix "/approved-client" (lib.last approvedClient.storage.write.command);
assert !(withoutGraphConfiguration.config.xdg.configFile ? "ortie/config.toml");
assert
  overrideGraphConfiguration.config.accounts.email.accounts.work.himalaya.settings.msgraph.auth.token.command
  == graphTokenCommand;
assert ortieGraphConfiguration.config.modules.programs.ortie.settings.accounts ? "msgraph";
assert !(overrideGraphConfiguration.config.modules.programs.ortie.settings.accounts ? "msgraph");
assert builtins.all (
  c: !(c.config.modules.programs.ortie.settings.accounts ? "msgraph")
) disabledGraphConfigurations;
assert gmailOrtieConfiguration.config.modules.programs.ortie.settings.accounts ? "gmail";
assert !(gmailExternalConfiguration.config.modules.programs.ortie.settings.accounts ? "gmail");
assert builtins.all (
  c: !(c.config.modules.programs.ortie.settings.accounts ? "gmail")
) disabledGmailConfigurations;
assert workDefaultConfiguration.config.accounts.email.accounts.work.primary;
assert !workDefaultConfiguration.config.accounts.email.accounts.gmail.primary;
assert !workDefaultConfiguration.config.accounts.email.accounts.primary.primary;
assert
  canonicalGmailConfiguration.config.modules.programs.ortie.settings.accounts.gmail.extras.login_hint
  == "canonical-gmail@example.invalid";
assert lib.hasInfix "/canonical-gmail@example.invalid/" (
  lib.last canonicalGmailConfiguration.config.modules.programs.ortie.settings.accounts.gmail.storage.read.command
);
assert
  lib.last cfg.modules.programs.ortie.settings.accounts.gmail.storage.read.command
  != lib.last cfg.modules.programs.ortie.settings.accounts.msgraph.storage.read.command;
assert
  explicitGmailMaildirConfiguration.config.accounts.email.accounts.gmail.maildir.path
  == "explicit-gmail";
assert specialisationContracts != [ ];
assert builtins.all (
  specs:
  !specs.personal.accounts.email.accounts.work.enable
  && !(builtins.elem "work" specs.personal.modules.core.email.selectedAccounts)
  && specs.personal.accounts.email.accounts.piment-noir.primary
  && (specs.personal.accounts.email.accounts ? gmail)
  && (specs.personal.modules.programs.ortie.settings.accounts ? gmail)
  && specs.work.accounts.email.accounts.work.primary
  && (specs.work.accounts.email.accounts ? piment-noir)
  && (specs.work.accounts.email.accounts ? gmail)
  && (specs.work.modules.programs.ortie.settings.accounts ? msgraph)
  &&
    specs.personal.modules.programs.ortie.settings.accounts.gmail.storage.read.command
    == specs.work.modules.programs.ortie.settings.accounts.gmail.storage.read.command
) specialisationContracts;
assert builtins.all (
  specs:
  !specs.personal.accounts.email.accounts.work.enable
  && specs.personal.modules.core.email.defaultAccount == "piment-noir"
  && !(specs.personal.modules.programs.ortie.settings.accounts ? msgraph)
  && specs.work.modules.core.email.defaultAccount == "work"
  && specs.work.accounts.email.accounts.work.primary
) localEmailContracts;
assert !(disabledApprovedConfiguration.config.xdg.configFile ? "ortie/config.toml");
assert primarySaveCopy sentFolderConfiguration == "sent";
assert primarySaveCopy stockM2dirConfiguration == "sent";
assert primarySaveCopy disabledSentCopyConfiguration == false;
assert primarySaveCopy globalSentCopyConfiguration == null;
assert overriddenPackageConfiguration.config.programs.himalaya.package == null;
assert primarySaveCopy overriddenPackageConfiguration == null;
assert stockPackageConfiguration.config.programs.himalaya.package.drvPath == pkgs.himalaya.drvPath;
assert primarySaveCopy stockPackageConfiguration == null;
assert pathPackageConfiguration.config.programs.himalaya.package == "${pkgs.himalaya}";
assert primarySaveCopy pathPackageConfiguration == null;
assert primarySaveCopy explicitStockCopyConfiguration == "Explicit Sent";
assert
  replacementPackageConfiguration.config.programs.himalaya.package.drvPath == pkgs.hello.drvPath;
assert primarySaveCopy replacementPackageConfiguration == null;
assert
  replacementOverlayConfiguration.config.programs.himalaya.package.drvPath == pkgs.hello.drvPath;
assert primarySaveCopy replacementOverlayConfiguration == null;
assert lib.all (
  cargoArgs:
  let
    override = prev: prev.himalaya.overrideAttrs (_: cargoArgs);
    c = withHimalayaOverlay stockM2dirConfiguration override;
  in
  c.config.programs.himalaya.package.drvPath == (override pkgs).drvPath && primarySaveCopy c == null
) m2dirCargoOverrides;
pkgs.runCommandLocal "check-email-accounts"
  {
    __darwinAllowLocalNetworking = pkgs.stdenv.hostPlatform.isDarwin;
    inherit himalayaConfig;
    brokerConfigs = map (
      c: c.config.xdg.configFile."ortie/config.toml".source
    ) inactiveBrokerConfigurations;
    manualBrokerConfig = manualBrokerConfiguration.config.xdg.configFile."ortie/config.toml".source;
    workDefaultConfig = workDefaultConfiguration.config.xdg.configFile."himalaya/config.toml".source;
    gmailExternalConfig =
      gmailExternalConfiguration.config.xdg.configFile."himalaya/config.toml".source;
    gmailMaildirConfig =
      explicitGmailMaildirConfiguration.config.xdg.configFile."himalaya/config.toml".source;
    alternateAddressConfig =
      alternateAddressConfiguration.config.xdg.configFile."himalaya/config.toml".source;
    explicitLoginConfig =
      explicitLoginConfiguration.config.xdg.configFile."himalaya/config.toml".source;
    canonicalGmailConfig =
      canonicalGmailConfiguration.config.xdg.configFile."himalaya/config.toml".source;
    credentialConfig = credentialConfiguration.config.xdg.configFile."himalaya/config.toml".source;
    overrideCredentialConfig =
      overrideCredentialConfiguration.config.xdg.configFile."himalaya/config.toml".source;
    smtpOnlyConfig = smtpOnlyConfiguration.config.xdg.configFile."himalaya/config.toml".source;
    explicitMaildirConfig =
      explicitMaildirConfiguration.config.xdg.configFile."himalaya/config.toml".source;
    sentCopyConfigs = builtins.toJSON (
      lib.mapAttrs (_: c: c.config.xdg.configFile."himalaya/config.toml".source) (
        {
          maildir = sentCopyMaildirConfiguration;
          jmap = sentCopyJmapConfiguration;
          folder = sentFolderConfiguration;
          alias = sentAliasConfiguration;
          canonicalAlias = canonicalSentAliasConfiguration;
          disabled = disabledSentCopyConfiguration;
          globalAlias = globalSentAliasConfiguration;
          emptyAlias = emptySentAliasConfiguration;
          globalCopy = globalSentCopyConfiguration;
          standardStorage = standardStorageConfiguration;
          stockM2dir = stockM2dirConfiguration;
        }
        // lib.mapAttrs' (backend: lib.nameValuePair "preferred-${backend}") preferredStorageConfigs
      )
    );
    nativeBuildInputs = [
      cfg.programs.himalaya.package
      pkgs.ortie
      pkgs.python3
    ];
  }
  ''
    himalaya -c "$himalayaConfig" --json account list >/dev/null
    for broker in $brokerConfigs; do
      ortie -c "$broker" -a gmail --json auth get >/dev/null
    done
    python - $brokerConfigs "$manualBrokerConfig" <<'BROKERS'
    import sys, tomllib
    for path in sys.argv[1:-1]:
        with open(path, "rb") as handle:
            assert set(tomllib.load(handle)["accounts"]) == {"gmail"}
    with open(sys.argv[-1], "rb") as handle:
        assert set(tomllib.load(handle)["accounts"]) == {"manual"}
    BROKERS
    python - "$himalayaConfig" "$smtpOnlyConfig" "$explicitMaildirConfig" "$workDefaultConfig" "$gmailExternalConfig" "$gmailMaildirConfig" "$alternateAddressConfig" "$explicitLoginConfig" "$canonicalGmailConfig" <<'PY'
    import json
    import subprocess
    import sys
    import tomllib

    with open(sys.argv[1], "rb") as config_file:
        config = tomllib.load(config_file)

    assert config["downloads-dir"] == "/home/email-test/Downloads"
    assert config["envelope"]["list"] == {
        "datetime-local-tz": True,
        "page-size": 50,
    }
    assert set(config["accounts"]) == {"primary", "secondary", "work", "gmail"}

    primary = config["accounts"]["primary"]
    assert primary["default"] is True
    assert primary["email"] == "email-test@example.invalid"
    assert primary["display-name"] == "Email Test"
    secondary = config["accounts"]["secondary"]
    assert secondary["email"] == "email-test-work@example.invalid"
    assert secondary["display-name"] == "Email Test"
    assert secondary["mailbox"]["alias"] == {
        "inbox": "INBOX",
        "sent": "Sent",
        "drafts": "Drafts",
        "trash": "Trash",
    }
    assert primary["mailbox"]["alias"] == {
        "inbox": "INBOX",
        "trash": "Trash",
    }
    assert primary["imap"]["server"] == "imaps://imap.example.invalid:993"
    assert primary["imap"]["starttls"] is False
    assert primary["smtp"]["server"] == "smtps://smtp.example.invalid:465"
    assert primary["smtp"]["starttls"] is False
    assert "save-copy" not in primary.get("message", {}).get("send", {})

    assert secondary["default"] is False
    assert secondary["imap"]["server"] == "imap://starttls.example.invalid:143"
    assert secondary["imap"]["starttls"] is True
    assert secondary["imap"]["sasl"]["login"]["username"] == "email-test-work@example.invalid"
    assert secondary["imap"]["sasl"]["login"]["password"]["command"] == [
        "cat",
        "/home/email-test/.config/sops-nix/secrets/email-secondary-password",
    ]
    assert "smtp" not in secondary
    assert "save-copy" not in secondary.get("message", {}).get("send", {})

    work = config["accounts"]["work"]
    assert work["default"] is False
    assert work["email"] == "email-test-work@example.invalid"
    assert work["display-name"] == "Email Test"
    assert work["mailbox"]["alias"] == {
        "inbox": "INBOX",
        "sent": "Sent Items",
        "drafts": "Drafts",
        "trash": "Deleted Items",
    }
    assert work["msgraph"] == {
        "user-id": "me",
        "auth": {
            "token": {
                "command": [
                    "ortie",
                    "token",
                    "show",
                    "-a",
                    "msgraph",
                ],
            },
        },
    }
    assert "imap" not in work
    assert "smtp" not in work
    assert "maildir" not in work
    assert "save-copy" not in work.get("message", {}).get("send", {})
    gmail = config["accounts"]["gmail"]
    assert gmail["email"] == "email-test-gmail@example.invalid"
    assert gmail["email"] != primary["email"]
    assert gmail["default"] is False
    assert gmail["mailbox"]["alias"] == {"inbox": "INBOX", "sent": "SENT", "drafts": "DRAFT", "trash": "TRASH"}
    assert gmail["gmail"]["user-id"] == "me"
    assert gmail["gmail"]["auth"]["token"]["command"] == ["ortie", "token", "show", "-a", "gmail"]
    assert not any(backend in gmail for backend in ("imap", "smtp", "maildir"))
    assert "save-copy" not in gmail.get("message", {}).get("send", {})
    with open(sys.argv[4], "rb") as handle:
        work_config = tomllib.load(handle)
    assert {name for name, account in work_config["accounts"].items() if account.get("default")} == {"work"}
    assert work_config["accounts"]["gmail"]["default"] is False
    with open(sys.argv[5], "rb") as handle:
        external = tomllib.load(handle)["accounts"]["gmail"]["gmail"]["auth"]["token"]["command"]
    assert len(external) == 3 and external[1:] == ["%s", "graph token with spaces $HOME;literal"]
    native_report = json.loads(subprocess.check_output(["himalaya", "-c", sys.argv[6], "--json", "account", "list"], text=True))
    native_account = next(account for account in native_report["accounts"] if account["name"] == "gmail")
    assert set(native_account["backends"]) == {"gmail", "maildir"}
    for path, login in [(sys.argv[7], "alternate-primary@example.invalid"), (sys.argv[8], "server-login")]:
        with open(path, "rb") as handle:
            account = tomllib.load(handle)["accounts"]["primary"]
        assert account["email"] == "alternate-primary@example.invalid"
        assert all(account[protocol]["sasl"]["login"]["username"] == login for protocol in ("imap", "smtp"))
    with open(sys.argv[9], "rb") as handle:
        assert tomllib.load(handle)["accounts"]["gmail"]["email"] == "canonical-gmail@example.invalid"

    for path, expected in [
        (sys.argv[2], {"smtp"}),
        (sys.argv[3], {"maildir", "smtp"}),
    ]:
        report = json.loads(subprocess.check_output(
            ["himalaya", "-c", path, "--json", "account", "list"], text=True
        ))
        account = next(a for a in report["accounts"] if a["name"] == "primary")
        assert set(account["backends"]) == expected, account
        with open(path, "rb") as handle:
            settings = tomllib.load(handle)["accounts"]["primary"]
        assert "save-copy" not in settings.get("message", {}).get("send", {})
        print("SMTP_STORAGE_OK:", ",".join(sorted(expected)))
    PY
    python - "$explicitMaildirConfig" "$sentCopyConfigs" <<'PY'
    import json
    import socketserver
    import subprocess
    import sys
    import tempfile
    import threading
    import tomllib
    from pathlib import Path

    def load(path):
        return tomllib.loads(Path(path).read_text())

    def save_copy(account):
        return account.get("message", {}).get("send", {}).get("save-copy")

    configs = {name: load(path) for name, path in json.loads(sys.argv[2]).items()}
    accounts = {name: cfg["accounts"]["primary"] for name, cfg in configs.items()}
    for name, folder in [
        ("folder", "Sent Items"),
        ("alias", "Archive/Envoyés"),
        ("canonicalAlias", "Canonical Sent"),
    ]:
        aliases = accounts[name]["mailbox"]["alias"]
        assert {k: v for k, v in aliases.items() if k.lower() == "sent"} == {"sent": folder}
        assert save_copy(accounts[name]) == "sent"
    assert accounts["alias"]["mailbox"]["alias"]["saved"] == "Archive/Saved"
    assert save_copy(accounts["disabled"]) is False
    assert configs["globalAlias"]["mailbox"]["alias"] == {"sent": "Sent Items"}
    assert save_copy(accounts["globalAlias"]) == "sent"
    assert save_copy(accounts["emptyAlias"]) is None
    assert save_copy(configs["globalCopy"]) is False
    assert save_copy(accounts["globalCopy"]) is None
    assert set(accounts["jmap"]) >= {"jmap", "smtp"}
    assert "maildir" not in accounts["jmap"]
    assert save_copy(accounts["jmap"]) is None
    for backend in ("maildir", "mbox", "pimdir", "jmap", "gmail", "msgraph"):
        account = accounts[f"preferred-{backend}"]
        assert {"imap", "smtp", backend} <= set(account)
        assert save_copy(account) is None, backend
    assert not ({"maildir", "jmap"} & set(accounts["standardStorage"]))
    assert save_copy(accounts["standardStorage"]) == "sent"
    assert save_copy(accounts["stockM2dir"]) == "sent"

    deliveries = []

    class SmtpSink(socketserver.StreamRequestHandler):
        def handle(self):
            self.connection.settimeout(5)
            self.wfile.write(b"220 localhost synthetic SMTP\r\n")
            while line := self.rfile.readline():
                command = line.split()[0].upper()
                if command in (b"EHLO", b"HELO", b"MAIL", b"RCPT"):
                    self.wfile.write(b"250 OK\r\n")
                elif command == b"DATA":
                    self.wfile.write(b"354 End with a dot\r\n")
                    message = []
                    while (line := self.rfile.readline()) not in (b".\r\n", b""):
                        message.append(line)
                    if not line:
                        return
                    deliveries.append(b"".join(message))
                    self.wfile.write(b"250 Delivered\r\n")
                elif command == b"QUIT":
                    self.wfile.write(b"221 Bye\r\n")
                    return
                else:
                    self.wfile.write(b"500 Unsupported\r\n")

    with socketserver.TCPServer(("127.0.0.1", 0), SmtpSink) as server, tempfile.TemporaryDirectory() as directory:
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        root = Path(directory) / "mail"
        config_path = Path(directory) / "himalaya.toml"

        def send(account, subject, *args, succeeds=True):
            copy = save_copy(account)
            header = "" if copy is None else f"message.send.save-copy = {json.dumps(copy)}\n"
            port = server.server_address[1]
            config_path.write_text(
                "[accounts.primary]\ndefault = true\nemail = 'sender@example.invalid'\n"
                f"{header}maildir.root = {json.dumps(str(root))}\n"
                f"smtp.server = 'smtp://127.0.0.1:{port}'\n"
            )
            result = subprocess.run(
                ["himalaya", "-c", str(config_path), "message", "send", *args],
                input=f"From: sender@example.invalid\r\nTo: receiver@example.invalid\r\n"
                      f"Subject: {subject}\r\n\r\nSynthetic mail.\r\n",
                text=True, capture_output=True, timeout=10,
            )
            if succeeds:
                assert result.returncode == 0, (result.stdout, result.stderr)
            else:
                assert result.returncode != 0, (result.stdout, result.stderr)
                assert "No storage backend is configured" in result.stdout + result.stderr, result
            assert f"Subject: {subject}\r\n".encode() in deliveries[-1], deliveries

        def maildir(path):
            for folder in ("cur", "new", "tmp"):
                (path / folder).mkdir(parents=True)

        def subjects(path):
            return [
                next(line for line in message.read_text().splitlines() if line.startswith("Subject: "))
                for subdir in ("cur", "new") for message in (path / subdir).iterdir()
            ]

        try:
            maildir(root)
            send(load(sys.argv[1])["accounts"]["primary"], "Missing Sent is safe")
            assert set(p.name for p in root.iterdir()) == {"cur", "new", "tmp"}
            maildir(root / "Stored")
            maildir(root / "Manual")
            copy = accounts["maildir"]
            send(copy, "Configured copy")
            send(copy, "Copy skipped", "--no-save")
            send(copy, "CLI destination", "--save", "Manual")
            send(copy, "Impossible explicit copy", "--backend", "smtp", "--save", "Manual", succeeds=False)
            assert subjects(root / "Stored") == ["Subject: Configured copy"]
            assert subjects(root / "Manual") == ["Subject: CLI destination"]
            send(copy, "Forced SMTP", "--backend", "smtp")
        finally:
            server.shutdown()
            thread.join()
    print("SMTP_COPY_OK: only configured and explicitly requested copies stored")
    PY
    python ${./email-credentials.py} "$credentialConfig" 'synthetic space $HOME;literal'
    python ${./email-credentials.py} "$overrideCredentialConfig" 'override space $HOME;literal'
    touch "$out"
  ''
