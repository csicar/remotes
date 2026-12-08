# Webcams: one µStreamer per camera, as units ustreamer-<name>.{service,socket}.
# (The NixOS services.ustreamer module only supports a single instance.)
# Each camera is reachable directly at http://<pi>:<port>/ and via Mainsail's
# nginx at /<path>/, and is registered with Moonraker so it shows up in
# Mainsail / Orca's Device tab.
{ config, lib, pkgs, ... }:
let
  cameras = {
    cam1 = {
      device = "/dev/v4l/by-id/usb-GENERAL_GENERAL_WEBCAM_JH0319_20200710_v012-video-index0";
      resolution = "1280x720";
      port = 8080;
      path = "webcam";
    };
    cam2 = {
      device = "/dev/v4l/by-id/usb-Generic_USB_Camera_200901010001-video-index0";
      resolution = "1280x720";
      port = 8081;
      path = "webcam2";
    };
  };

  # Build an attrset with one entry per camera: { "<prefix><name>" = f name cam; }
  forEachCamera = prefix: f:
    lib.mapAttrs' (name: cam: lib.nameValuePair "${prefix}${name}" (f name cam)) cameras;
in
{
  systemd.services = forEachCamera "ustreamer-" (name: cam: {
    description = "µStreamer (${name})";
    after = [ "network.target" ];
    requires = [ "ustreamer-${name}.socket" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      ExecStart = "${lib.getExe pkgs.ustreamer} --systemd --device=${cam.device} --resolution=${cam.resolution}";
      Restart = "always";
      DynamicUser = true;
      SupplementaryGroups = [ "video" ];
      NoNewPrivileges = true;
      ProcSubset = "pid";
      ProtectProc = "noaccess";
      ProtectClock = "yes";
      # systemd resolves a DeviceAllow= path once, when the unit starts. At
      # boot the USB cameras often enumerate after ustreamer starts, so the
      # by-id symlink doesn't exist yet, the allow-list ends up empty and
      # every open() fails with EPERM ("No access to capture device:
      # Operation not permitted") until a manual restart. Allowing the V4L
      # device class by major number doesn't depend on the node existing.
      DeviceAllow = [ "char-video4linux rw" ];
    };
  });

  systemd.sockets = forEachCamera "ustreamer-" (name: cam: {
    wantedBy = [ "sockets.target" ];
    partOf = [ "ustreamer-${name}.service" ];
    socketConfig.ListenStream = "0.0.0.0:${toString cam.port}";
  });

  services.nginx.virtualHosts.${config.services.mainsail.hostName}.locations =
    lib.mapAttrs' (name: cam:
      lib.nameValuePair "/${cam.path}/" { proxyPass = "http://127.0.0.1:${toString cam.port}/"; }
    ) cameras;

  services.moonraker.settings = forEachCamera "webcam " (name: cam: {
    service = "mjpegstreamer-adaptive";
    stream_url = "/${cam.path}/stream";
    snapshot_url = "/${cam.path}/snapshot";
  });
}
