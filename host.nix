{
  config,
  pkgs,
  lib,
  inputs,
  comin,
  ...
}:
let
  user = "toxx";
  sshPort = 22;
  hostName = "oracle-vps";
  flakeName = "vps-arm";

  # --- WEB CONTENT ---
  webRoot = "/run/web";

  htmlGeneratorSecret = {
    owner = config.users.users.html-generator.name;
    group = config.users.groups.html-generator.name;
    mode = "0400";
  };

  # --- DOMAIN CONFIGURATION ---
  domains = {
    bgsBackend = "bgsearch.toxx.dev";
    vaultwarden = "vault.toxx.dev";
    ntfySh = "ntfy.toxx.dev";
  };

  # --- CONTAINER NAMES ---
  containerNames = {
    nannuoBot = "nannuo-bot";
    bgsBackend = "bgs-backend";
    vaultwarden = "vaultwarden";
    ntfySh = "ntfy-sh";
  };

  # --- SERVICE TOGGLES ---
  enableNannuoBot = true;
  enableBgsBackend = true;
  enableVaultwarden = true;
  enableNtfysh = true;

  # --- SCHEDULES ---
  schedule = {
    reboot = "Sun *-*-* 03:00:00"; # Automatic git flake update is Saturday at 03:00
    nixGc = "weekly";
    borgBackup = "daily"; # vaultwarden
    pgBackup = "*-*-* 01:15:00"; # bgs-backend
  };

  # --- NETWORK CONFIGURATION ---
  networkBridgeName = "br0";
  gatewayIp = "10.0.0.1";

  # --- OAUTH2 PROXY ---
  oauth2ProxyIp = "127.0.0.1";
  oauth2ProxyPort = "4180";
  oauth2ProxyAddress = "${oauth2ProxyIp}:${oauth2ProxyPort}";

  # --- CONTAINER REGISTRY ---
  containerRegistry = {
    ${containerNames.nannuoBot} = {
      ip = "10.0.0.11";
      proxyDomain = "";
      proxyPort = 0;
    };
    ${containerNames.bgsBackend} = {
      ip = "10.0.0.12";
      proxyDomain = domains.bgsBackend;
      proxyPort = 8080;
    };
    ${containerNames.vaultwarden} = {
      ip = "10.0.0.13";
      proxyDomain = domains.vaultwarden;
      proxyPort = 8222;
    };
    ${containerNames.ntfySh} = {
      ip = "10.0.0.14";
      proxyDomain = domains.ntfySh;
      proxyPort = 8080;
    };
  };

  # Helper to define a NixOS Container with standard boilerplate
  mkContainer =
    {
      name,
      address, # e.g., "10.0.0.10"
      module,
      packageArg ? null,
      package ? null,
      proxyDomain ? "",
      proxyPort ? 0,
      extraImports ? [ ],
    }:
    {
      autoStart = true;
      privateNetwork = true;
      hostBridge = networkBridgeName;
      localAddress = "${address}/24";

      config =
        { ... }:
        {
          imports = [
            ./containers/common.nix
            module
            inputs.sops-nix.nixosModules.sops
          ]
          ++ extraImports;

          networking.defaultGateway = {
            address = gatewayIp;
            interface = "eth0";
          };

          sops.age.keyFile = "/var/lib/sops-nix/key.txt";

          _module.args = {
            inherit inputs schedule;
            containerGateway = gatewayIp;
            containerName = name;
            containerDomain = proxyDomain;
            containerPort = proxyPort;
          }
          // (lib.optionalAttrs (packageArg != null) { ${packageArg} = package; });
        };

      bindMounts = {
        "sops-key" = {
          hostPath = config.sops.secrets."container-age-key-${name}".path;
          mountPoint = "/var/lib/sops-nix/key.txt";
          isReadOnly = true;
        };
      };
    };

in
{
  networking.hostName = hostName;
  time.timeZone = "Europe/Berlin";

  boot.loader.systemd-boot.enable = true;
  boot.loader.systemd-boot.bootCounting.enable = true; # auto-rollback a generation that fails to boot
  boot.loader.systemd-boot.configurationLimit = 3; # per profile; ESP fits ~5 kernels
  boot.loader.efi.canTouchEfiVariables = true;
  boot.initrd.availableKernelModules = [
    "virtio_pci"
    "virtio_blk"
    "virtio_scsi"
    "virtio_net"
  ];
  boot.kernelParams = [ "console=ttyS0" ];

  environment.systemPackages = with pkgs; [
    micro
    btop
    tree
    git
    uwufetch
  ];

  programs.nh = {
    enable = true;
    clean.enable = true;
    clean.dates = schedule.nixGc;
    clean.extraArgs = "--keep 3 --keep-since 3d";
  };

  nix = {
    settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];

      auto-optimise-store = true;

      trusted-users = [
        "root"
        user
      ];
    };
  };

  sops = {
    defaultSopsFile = ./secrets.yaml;
    age.sshKeyPaths = [
      "/persistent/etc/ssh/ssh_host_ed25519_key"
      "/etc/ssh/ssh_host_ed25519_key"
    ];
    secrets = {
      user-password.neededForUsers = true;
      root-password.neededForUsers = true;
      impressum-email = htmlGeneratorSecret;
      impressum-phone = htmlGeneratorSecret;
      impressum-name = htmlGeneratorSecret;
      proton_privkey = { };
      oauth2-proxy-env = { };
      container-age-key-bgs-backend = { };
      container-age-key-nannuo-bot = { };
      container-age-key-ntfy-sh = { };
      container-age-key-vaultwarden = { };
    };
  };

  # Persistent storage - neededForBoot ensures mounts happen in initrd
  fileSystems."/persistent".neededForBoot = true;

  environment.persistence."/persistent" = {
    hideMounts = true;
    enableWarnings = false;
    directories = [
      "/var/log" # System logs
      "/var/lib/nixos" # UID/GID maps (prevents permission issues)
      "/var/lib/systemd/coredump"
      "/var/lib/systemd/timers" # Persisted timers fire on reboot if no file is found
      "/var/lib/comin" # comin deployment history + gc roots
      "/var/lib/containers" # Podman/Docker containers
      "/var/lib/nixos-containers" # Persist all native NixOS container root filesystems
      "/var/lib/caddy" # SSL certificates
      "/var/lib/fail2ban" # Ban history
      {
        directory = "/etc/ssh";
        mode = "u=rwx,g=rx,o=rx";
        user = "root";
      }
    ];
    files = [
      "/etc/machine-id" # Stable identifier for logs and networking
    ];
  };

  users = {
    mutableUsers = false; # recommended when managing passwords via sops & nix
    users = {
      ${user} = {
        isNormalUser = true;
        extraGroups = [ "wheel" ];
        hashedPasswordFile = config.sops.secrets.user-password.path;
        openssh.authorizedKeys.keys = [
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEdkWwiBoThxsipUqiK6hPXLn4KxI5GstfLJaE4nbjMO"
        ];
      };
      root = {
        hashedPasswordFile = config.sops.secrets.root-password.path;
      };
      html-generator = {
        isSystemUser = true;
        group = "html-generator";
      };
    };
    groups.html-generator = { };
  };

  services.comin = {
    enable = true;
    hostname = flakeName;
    remotes = [
      {
        name = "origin";
        url = "https://github.com/toxx1220/nix-vps.git";
        branches.main.name = "main";
      }
    ];
  };

  services.openssh = {
    enable = true;
    ports = [ sshPort ];
    settings = {
      AllowUsers = [
        "root"
        user
      ];
      PermitRootLogin = "no";
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
    };
    hostKeys = [
      {
        path = "/persistent/etc/ssh/ssh_host_ed25519_key";
        type = "ed25519";
      }
    ];
  };

  systemd.services.sshd.preStart = lib.mkBefore ''
    mkdir -p /persistent/etc/ssh
    chmod 755 /persistent/etc/ssh
    if [ -f /persistent/etc/ssh/ssh_host_ed25519_key ]; then
      chmod 600 /persistent/etc/ssh/ssh_host_ed25519_key
    fi
  '';

  services.fail2ban = {
    enable = true;
    maxretry = 5;
    ignoreIP = [
      "127.0.0.1/8"
      "::1"
      "10.0.0.0/24" # Trust the internal bridge
    ];
    bantime = "1h";
    bantime-increment = {
      enable = true;
      factor = "2";
      maxtime = "168h";
    };
  };

  networking = {
    useDHCP = true;
    networkmanager.enable = false;
    firewall = {
      enable = true;
      allowedTCPPorts = [
        sshPort
        80
        443
      ];
    };

    # Bridge for Containers
    bridges.${networkBridgeName}.interfaces = [ ];
    interfaces.${networkBridgeName}.ipv4.addresses = [
      {
        address = gatewayIp;
        prefixLength = 24;
      }
    ];
    nat = {
      enable = true;
      internalInterfaces = [ networkBridgeName ];
      externalInterface = "enp0s6";
    };

    # WireGuard Split-Tunnel for framagit.org
    wireguard.interfaces = {
      wg0-proton = {
        ips = [ "10.2.0.2/32" ];
        privateKeyFile = config.sops.secrets.proton_privkey.path;
        peers = [
          {
            publicKey = "E+bqV5VyoZ35D3IMdlqdTovZ+YOI0PbGFBZ+3DsRTiE=";
            endpoint = "194.126.177.8:51820";
            # Only route the IP for framagit.org through the VPN
            allowedIPs = [
              "176.9.183.75/32"
              "2a01:4f8:150:71bd::75/128"
            ];
            persistentKeepalive = 25;
          }
        ];
      };
    };

    # Ensure the containers on the bridge can masquerade out of wg0-proton
    firewall.extraCommands = ''
      iptables -t nat -A POSTROUTING -s ${gatewayIp}/24 -o wg0-proton -j MASQUERADE
    '';
  };

  # Native NixOS Containers
  containers =
    (lib.optionalAttrs enableNannuoBot {
      ${containerNames.nannuoBot} = mkContainer {
        name = containerNames.nannuoBot;
        address = containerRegistry.${containerNames.nannuoBot}.ip;
        module = ./containers/nannuo-bot/nannuo-bot.nix;
        extraImports = [ inputs.nannuo-bot.nixosModules.default ];
      };
    })
    // (lib.optionalAttrs enableBgsBackend {
      ${containerNames.bgsBackend} = mkContainer {
        name = containerNames.bgsBackend;
        address = containerRegistry.${containerNames.bgsBackend}.ip;
        module = ./containers/bgs-backend/bgs-backend.nix;
        proxyDomain = containerRegistry.${containerNames.bgsBackend}.proxyDomain;
        proxyPort = containerRegistry.${containerNames.bgsBackend}.proxyPort;
        extraImports = [ inputs.bgs-backend.nixosModules.default ];
      };
    })
    // (lib.optionalAttrs enableVaultwarden {
      ${containerNames.vaultwarden} = mkContainer {
        name = containerNames.vaultwarden;
        address = containerRegistry.${containerNames.vaultwarden}.ip;
        module = ./containers/vaultwarden/vaultwarden.nix;
        proxyDomain = containerRegistry.${containerNames.vaultwarden}.proxyDomain;
        proxyPort = containerRegistry.${containerNames.vaultwarden}.proxyPort;
      };
    })
    // (lib.optionalAttrs enableNtfysh {
      ${containerNames.ntfySh} = mkContainer {
        name = containerNames.ntfySh;
        address = containerRegistry.${containerNames.ntfySh}.ip;
        module = ./containers/ntfy-sh/ntfy-sh.nix;
        proxyDomain = containerRegistry.${containerNames.ntfySh}.proxyDomain;
        proxyPort = containerRegistry.${containerNames.ntfySh}.proxyPort;
      };
    });

  # --- OAUTH2 PROXY ---
  services.oauth2-proxy = {
    enable = true;
    keyFile = config.sops.secrets.oauth2-proxy-env.path;
    provider = "github";
    httpAddress = "http://${oauth2ProxyAddress}";
    reverseProxy = true;
    trustedProxyIP = [ oauth2ProxyIp ];
    extraConfig = {
      whitelist-domain = ".toxx.dev";
      cookie-domain = ".toxx.dev";
      github-user = "toxx1220";
      email-domain = "*";
      footer = "<a href=\\\"https://toxx.dev/impressum\\\" style=\\\"color:inherit;\\\">Impressum</a> | <a href=\\\"https://toxx.dev/datenschutz\\\" style=\\\"color:inherit;\\\">Datenschutz</a>";
    };
  };

  # Dynamic Caddy Configuration for Containers
  services.caddy = {
    enable = true;
    virtualHosts =
      let
        # Filter containers with host-proxy enabled
        proxyEnabledContainers = lib.filterAttrs (
          name: container:
          (container.config.services or { }) ? host-proxy
          && (container.config.services.host-proxy.enable or false)
        ) config.containers;

        mkCaddyEntry = name: container: {
          name = container.config.services.host-proxy.domain;
          value = {
            extraConfig =
              let
                containerIp = lib.head (lib.splitString "/" container.localAddress);
                containerPort = toString container.config.services.host-proxy.port;
                enableAuth = container.config.services.host-proxy.enableAuth or false;
                skipAuthRoutes = container.config.services.host-proxy.skipAuthRoutes or [ ];
              in
              ''
                log {
                  output file /var/log/caddy/${name}.log {
                    roll_keep_for 744h
                    roll_at 00:00
                  }
                }
              ''
              + (
                if enableAuth then
                  ''
                    handle /oauth2/* {
                      reverse_proxy ${oauth2ProxyAddress}
                    }
                  ''
                  + lib.concatMapStrings (route: ''
                    handle ${route} {
                      reverse_proxy ${containerIp}:${containerPort}
                    }
                  '') skipAuthRoutes
                  + ''
                    handle {
                      forward_auth ${oauth2ProxyAddress} {
                        uri /oauth2/auth
                        copy_headers X-Auth-Request-User X-Auth-Request-Email
                        @error status 401
                        handle_response @error {
                          redir * /oauth2/sign_in?rd={http.request.uri} 302
                        }
                      }
                      reverse_proxy ${containerIp}:${containerPort}
                    }
                  ''
                else
                  ''
                    reverse_proxy ${containerIp}:${containerPort}
                  ''
              );
          };
        };
      in
      lib.mapAttrs' mkCaddyEntry proxyEnabledContainers
      // {
        "toxx.dev" = {
          extraConfig = ''
            # Serving fonts via caddy
            handle_path /fonts/* {
              root * ${pkgs.nerd-fonts.agave}/share/fonts/truetype/NerdFonts/Agave
              file_server
            }

            handle {
              root * ${webRoot}
              try_files {path} {path}.html
              file_server
            }
          '';
        };
      };
  };

  systemd.services.html-generator = {
    description = "Generate html pages with secrets";
    wantedBy = [ "multi-user.target" ];
    after = [ "run-keys.mount" ];
    serviceConfig = {
      Type = "oneshot";
      RuntimeDirectory = baseNameOf webRoot;
      RuntimeDirectoryMode = "0755";
      RuntimeDirectoryPreserve = "yes";
      User = "html-generator";
      Group = "html-generator";
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      PrivateTmp = true;
      ReadWritePaths = [ webRoot ];
      Environment = [
        "EMAIL_FILE=${config.sops.secrets.impressum-email.path}"
        "PHONE_FILE=${config.sops.secrets.impressum-phone.path}"
        "NAME_FILE=${config.sops.secrets.impressum-name.path}"
      ];
      ExecStart = "${pkgs.writers.writeBash "generate-html-placeholders" { } (
        let
          script = pkgs.writers.writeRust "generate-html-placeholders.rs" { } (
            builtins.readFile ./scripts/generate-html-placeholders.rs
          );
        in
        ''
          set -eu

          export TEMPLATE_FILE=${./static/impressum.template.html}
          export OUTPUT_FILE=${webRoot}/impressum.html
          ${script} \
            EMAIL_FILE="$EMAIL_FILE" \
            PHONE_FILE="$PHONE_FILE" \
            NAME_FILE="$NAME_FILE"

          export TEMPLATE_FILE=${./static/datenschutz.template.html}
          export OUTPUT_FILE=${webRoot}/datenschutz.html
          ${script} \
            EMAIL_FILE="$EMAIL_FILE" \
            PHONE_FILE="$PHONE_FILE" \
            NAME_FILE="$NAME_FILE"

          rm -f ${webRoot}/index.html ${webRoot}/style.css # required for service restarts
          cp ${./static/index.html} ${webRoot}/index.html
          cp ${./static/style.css} ${webRoot}/style.css
        ''
      )}";
    };
  };

  # During switch-to-configuration, stopping a container makes systemd-nspawn
  # talk to systemd-machined, which D-Bus-activates the service while its socket
  # is stopped. When the socket is started later, systemd refuses with
  # "Socket service systemd-machined.service already active", failing the deploy.
  # Requiring the socket from the service keeps the two in sync.
  systemd.units."systemd-machined.service" = {
    overrideStrategy = "asDropin";
    text = ''
      [Unit]
      Requires=systemd-machined.socket
    '';
  };

  # --- SCHEDULED JOBS ---
  systemd.services.weekly-reboot = {
    description = "Weekly reboot: e.g. Applies kernel update & clears tmpfs files (impermanence)";
    script = "exec ${config.systemd.package}/bin/systemctl reboot";
    startAt = schedule.reboot;
    serviceConfig.Type = "oneshot";
  };

  # Not Persistent on purpose: catching up would reboot right after boot.
  systemd.timers.weekly-reboot.timerConfig.RandomizedDelaySec = "5m";

  system.stateVersion = "25.11";
}
