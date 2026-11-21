{
  description = "DevShell for My Scripts";
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };
  outputs = {
    nixpkgs,
    flake-utils,
    ...
  }:
    flake-utils.lib.eachSystem flake-utils.lib.allSystems (system: let
      pkgs = import nixpkgs {
        inherit system;

        config.allowUnfree = true;
      };
    in {
      # sync_craft_forks.sh has its own flake next to it; its build
      # toolchain isn't needed here.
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
