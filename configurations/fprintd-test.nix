# fprintd test system (test-only, not an image): cloud-ec2 plus services.fprintd, the system bus, greetd's fprintAuth stack and
# one ugen fallback id.  Its toplevel is installed as a BE on an EC2 test host to check that the service comes online, the
# net.reactivated.Fprint name appears on the system bus, pam.conf carries pam_fprintd, and the driver DB carries the ugen alias.
{ ... }: {
  imports = [ ./cloud-ec2.nix ];
  services.dbus.enable = true;
  services.fprintd.enable = true;
  services.fprintd.usbIds = [ "usb27c6,6594" ];
  security.pam.services.greetd.fprintAuth = true;
  users.groups.seat.gid = 30082;
}
