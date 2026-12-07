{ pkgs ? import <nixpkgs> {} }:
pkgs.mkShell {
  packages = with pkgs; [ elan gtk4 sqlite pkg-config cargo rustc ];
  LEAN_CC = "cc";
}
