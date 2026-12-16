{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.clearvideo;

  # With highPriority the engine runs through a security.wrappers launcher,
  # which is what gives it the cap_sys_nice file capability.  Otherwise use
  # the unwrapped binary from the package.
  engine =
    if cfg.highPriority then "${config.security.wrapperDir}/clearvideo" else lib.getExe cfg.package;
in
{
  options.services.clearvideo = {
    enable = lib.mkEnableOption "ClearVideo, a webcam enhancer for AMD Ryzen AI laptops";

    package = lib.mkPackageOption pkgs "clearvideo" { };

    user = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "alice";
      description = ''
        User to add to the `clearvideo` and `render` groups.  The engine must
        be able to open its virtual camera and the NPU as soon as the user
        manager starts it, before logind has applied the seat ACL; group
        membership grants that access immediately.  The user must already
        exist.  When this is `null`, add the groups yourself with

        ```nix
        users.users.<name>.extraGroups = [
          "clearvideo"
          "render"
        ];
        ```
      '';
    };

    videoNumber = lib.mkOption {
      type = lib.types.int;
      default = 42;
      example = 10;
      description = ''
        v4l2loopback video device number for the virtual camera
        (`/dev/video<number>`).
      '';
    };

    highPriority = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = ''
        Run the engine through {option}`security.wrappers` with the
        `cap_sys_nice` capability, as upstream's package does.  This lets the
        engine use a high-priority GPU queue; without it the engine still
        works, but frame times are less predictable while other applications
        use the GPU.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = pkgs.stdenv.hostPlatform.isx86_64;
        message = "ClearVideo requires an x86_64 system.";
      }
      {
        assertion = cfg.user == null || config.users.users ? ${cfg.user};
        message = ''
          services.clearvideo.user is set to "${toString cfg.user}", but that
          user does not exist.  Define the user first, or set
          services.clearvideo.user to null and add the clearvideo and render
          groups manually.
        '';
      }
      {
        assertion = config.hardware.graphics.enable;
        message = ''
          services.clearvideo requires hardware.graphics.enable = true so that
          the Mesa VA-API and Vulkan drivers are available in
          /run/opengl-driver.
        '';
      }
    ];

    environment.systemPackages = [ cfg.package ];

    # The engine links libva and dlopens the Vulkan loader; Mesa's VA driver
    # and RADV are found through /run/opengl-driver.
    hardware.graphics.enable = lib.mkDefault true;

    # amdxdna loads npu.sbin from linux-firmware (amdnpu/<device>/npu.sbin).
    hardware.enableRedistributableFirmware = lib.mkDefault true;

    users.groups.clearvideo = {
      members = lib.optional (cfg.user != null) cfg.user;
    };

    # The NPU and the GPU render nodes belong to the render group.  Adding the
    # user here, rather than to users.users.<name>.extraGroups, avoids creating
    # an implicit user when the name is misspelled; the assertion above checks
    # that the user exists.
    users.groups.render = {
      members = lib.optional (cfg.user != null) cfg.user;
    };

    boot = {
      # Nixpkgs' kernel already enables CONFIG_DRM_ACCEL_AMDXDNA; only load the
      # modules here.
      kernelModules = [
        "v4l2loopback"
        "amdxdna"
      ];
      extraModulePackages = [ config.boot.kernelPackages.v4l2loopback ];
      extraModprobeConfig = ''
        options v4l2loopback devices=1 video_nr=${toString cfg.videoNumber} card_label="ClearVideo" exclusive_caps=1 max_buffers=2
      '';
    };

    # The engine attaches as soon as the user manager starts it, before logind
    # applies the seat ACL, so give the device a group the user is in.  Keep
    # the uaccess tag for applications that only have the seat ACL.
    services.udev.extraRules = ''
      SUBSYSTEM=="video4linux", KERNEL=="video${toString cfg.videoNumber}", ATTR{name}=="ClearVideo", GROUP="clearvideo", MODE="0660", TAG+="uaccess"
    '';

    security.wrappers.clearvideo = lib.mkIf cfg.highPriority {
      setuid = false;
      owner = "root";
      group = "root";
      capabilities = "cap_sys_nice+eip";
      source = lib.getExe cfg.package;
    };

    systemd.user.services.clearvideo = {
      description = "ClearVideo webcam enhancer (virtual camera \"ClearVideo\")";
      documentation = [ "https://github.com/LLJY/clearvideo" ];
      wantedBy = [ "default.target" ];
      # WirePlumber probes a V4L2 device once, when it first sees it; with
      # exclusive_caps=1 the loopback is a camera only while the engine is
      # attached.  READY=1 is sent after the attach.
      before = [ "wireplumber.service" ];
      serviceConfig = {
        Type = "notify";
        NotifyAccess = "main";
        ExecStart = "${engine} run";
        ExecReload = "${pkgs.coreutils}/bin/kill -HUP $MAINPID";
        Restart = "on-failure";
        # A process killed by SIGHUP is a clean exit, which on-failure would
        # not restart.
        RestartForceExitStatus = "SIGHUP";
        RestartSec = 5;
        TimeoutStartSec = 15;
        # Deliberately no NoNewPrivileges or sandboxing option that implies
        # it: with no_new_privs the kernel ignores cap_sys_nice.
      };
    };
  };
}
