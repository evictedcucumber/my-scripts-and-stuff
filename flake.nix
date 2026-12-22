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
    flake-utils.lib.eachSystem ["x86_64-linux"] (system: let
      pkgs = import nixpkgs {
        inherit system;
        overlays = [my-nixpkgs.overlays.default];
      };
    in {
      devShells.default = pkgs.mkShell {
        name = "scripts";
        packages = with pkgs; [
          gh
          git
          git-lfs
          just
          lefthook
          p7zip
          powershell
          shellcheck
          util-linux
        ];
        shellHook = ''
          if git rev-parse --git-dir >/dev/null 2>&1; then lefthook install >/dev/null; fi
        '';
      };
    });
}
