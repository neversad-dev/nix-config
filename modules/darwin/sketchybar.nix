{
  lib,
  pkgs,
  ...
}:
with lib; {
  config = {
    homebrew.brews = ["sketchybar" "switchaudio-osx"];

    fonts.packages = with pkgs; [
      sketchybar-app-font
      nerd-fonts.symbols-only
    ];
  };
}
