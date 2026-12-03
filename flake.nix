{
  description = "nixos configuration";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    jail-nix.url = "sourcehut:~alexdavid/jail.nix";
    claude-desktop.url = "github:poeck/claude-desktop-nix-flake";
  };

  outputs = inputs @ {
    self,
    nixpkgs,
    home-manager,
    jail-nix,
    ...
  }: let
    user = "amos";
    mkHost = hostname:
      nixpkgs.lib.nixosSystem {
        system = "x86_64-linux";
        specialArgs = {inherit inputs self user hostname;};
        modules = [
          ./system/configuration.nix
          ./hosts/${hostname}
          home-manager.nixosModules.home-manager
          {
            home-manager.useGlobalPkgs = true;
            home-manager.useUserPackages = true;
            home-manager.users.amos = import ./home-manager/home.nix;
            home-manager.extraSpecialArgs = {
              inherit inputs self user jail-nix hostname;
            };
          }
        ];
      };
  in {
    nixosConfigurations = {
      nixos = mkHost "nixos";
      mini = mkHost "mini";
    };
  };
}
