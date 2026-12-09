#!/bin/sh
# Adds CardKeep to your application menu, for you only (no sudo).
# Run it from the unpacked CardKeep folder; run it again after moving the folder
# or unpacking an update over it. ./install.sh --remove takes the menu entry away
# (your contacts in ~/.local/share/com.axialforge.cardkeep stay).
set -eu

here=$(cd "$(dirname "$0")" && pwd)
data=${XDG_DATA_HOME:-$HOME/.local/share}
apps="$data/applications"
icons="$data/icons/hicolor/512x512/apps"
entry="$apps/com.axialforge.cardkeep.desktop"
icon="$icons/com.axialforge.cardkeep.png"

# Some desktops only notice a new entry once their cache is rebuilt.
refresh_menu() {
  if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database "$apps" >/dev/null 2>&1 || true
  fi
}

if [ "${1:-}" = "--remove" ]; then
  rm -f "$entry" "$icon"
  refresh_menu
  echo "CardKeep is no longer in your application menu. Delete $here to remove the program."
  exit 0
fi

if [ ! -x "$here/cardkeep" ]; then
  echo "Run install.sh from the CardKeep folder (the one with the cardkeep program in it)." >&2
  exit 1
fi

mkdir -p "$apps" "$icons"
cp "$here/data/cardkeep.png" "$icon"
# Exec and Icon are quoted paths, so a folder name with spaces works.
cat > "$entry" <<EOF
[Desktop Entry]
Type=Application
Name=CardKeep
GenericName=Business card organizer
Comment=Keep your business-card contacts on your own computer
Exec="$here/cardkeep"
Icon=$icon
Terminal=false
Categories=Office;ContactManagement;
Keywords=business card;contacts;vcard;
StartupWMClass=com.axialforge.cardkeep
EOF
chmod 644 "$entry"
refresh_menu
echo "CardKeep is in your application menu. It runs from $here, so keep that folder where it is."
