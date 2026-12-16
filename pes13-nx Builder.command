#!/bin/bash
# pes13-nx Builder for macOS: double-click in Finder (first time: right-click > Open).
# Asks for your PES 2013 Xbox 360 EU or USA .iso (or extracted folder) and optional extras,
# then runs builder/build.sh in this Terminal window.
cd "$(dirname "$0")" || exit 1

MODE=$(osascript -e 'button returned of (display dialog "Select your PES 2013 Xbox 360 (EU or USA) source type:" buttons {"Cancel", "Extracted Folder", "ISO File"} default button "ISO File")' 2>/dev/null) || exit 0
if [ "$MODE" = "ISO File" ]; then
    GAME=$(osascript -e 'POSIX path of (choose file with prompt "Choose your PES 2013 Xbox 360 (EU or USA) .iso file")' 2>/dev/null) || exit 0
else
    GAME=$(osascript -e 'POSIX path of (choose folder with prompt "Choose your extracted PES 2013 Xbox 360 (EU or USA) folder (with default.xex)")' 2>/dev/null) || exit 0
fi

EXTRA=$(osascript -e 'try' -e 'POSIX path of (choose file with prompt "Optional: choose another region PES 2013 .iso for extra commentary/text, or press Cancel")' -e 'end try' 2>/dev/null)
DLC=$(osascript -e 'try' -e 'POSIX path of (choose folder with prompt "Optional: choose your Data Packs 1-6 folder, or press Cancel")' -e 'end try' 2>/dev/null)
ICON=$(osascript -e 'try' -e 'POSIX path of (choose file with prompt "Optional: choose a custom icon (.jpg or .png) for the .nro, or press Cancel" of type {"public.jpeg", "public.png"})' -e 'end try' 2>/dev/null)

ARGS=(--game "$GAME")
[ -n "$EXTRA" ] && ARGS+=(--extra-lang "$EXTRA")
[ -n "$DLC" ] && ARGS+=(--dlc "$DLC")
[ -n "$ICON" ] && ARGS+=(--icon "$ICON")

bash builder/build.sh "${ARGS[@]}"
status=$?
echo ""
[ $status -eq 0 ] && open build/sd/switch 2>/dev/null
read -r -p "Press Enter to close this window..." _
exit $status
