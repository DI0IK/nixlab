{ ... }:

{
  services.coturn = {
    enable = true;
    listening-port = 3478;
    min-port = 49152;
    max-port = 49252;
    lt-cred-mech = true;
    realm = "turn.dominikstahl.dev";
    extraConfig = ''
      fingerprint
      user=medn:059dc7eba24a7039cfaab5e91b327e5d281f5ed2e6df0a37caf90d14cb71fbf7
      no-cli
      no-rfc5780
      no-stun-backward-compatibility
      response-origin-only-with-rfc5780
    '';
  };

  networking.firewall = {
    allowedTCPPorts = [ 3478 ];
    allowedUDPPorts = [ 3478 ];
    allowedUDPPortRanges = [
      {
        from = 49152;
        to = 49252;
      }
    ];
  };
}
