{
  description = "DevShell for My Scripts";
  inputs = {
    my-nixpkgs.url = "github:evictedcucumber/nixpkgs";
    nixpkgs.follows = "my-nixpkgs/nixpkgs";
    flake-utils.url = "github:numtide/flake-utils";
  };
  outputs = {
    my-nixpkgs,
    nixpkgs,
    flake-utils,
    ...
  }:
    flake-utils.lib.eachSystem flake-utils.lib.allSystems (system: let
      pkgs = import nixpkgs {
        inherit system;
        overlays = [my-nixpkgs.overlays.default];

        config.allowUnfree = true;
      };
    in {
      devShells.default = pkgs.mkShell {
        name = "scripts";
        packages = with pkgs; [
          gh
          git
          jq
          lefthook
          p7zip
          powershell
          shellcheck
          util-linux
        ];
        shellHook = ''
          lefthook install
        '';
      };
    });
}
