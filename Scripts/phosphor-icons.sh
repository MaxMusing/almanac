#!/bin/bash
# Adds Phosphor icons (https://phosphoricons.com, MIT) to the asset catalog as vector template
# images, in the regular, bold and fill weights. Each one becomes `ph.<name>`, `ph.<name>.bold`
# and `ph.<name>.fill`; use them through `Icon` (Almanac/Theme/Icon.swift), never directly.
#
#   Scripts/phosphor-icons.sh caret-down magnifying-glass   # add or refresh these icons
#   Scripts/phosphor-icons.sh                               # refresh every icon `Icon.Name` uses
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT_DIR/Almanac/Resources/Assets.xcassets/Phosphor"
BASE="https://raw.githubusercontent.com/phosphor-icons/core/main/assets"

names=("$@")
if [ ${#names[@]} -eq 0 ]; then
  # Every `case foo = "phosphor-name"` in Icon.Name.
  while IFS= read -r n; do names+=("$n"); done < <(
    sed -n 's/^ *case [A-Za-z0-9]* = "\([a-z0-9-]*\)".*/\1/p' "$ROOT_DIR/Almanac/Theme/Icon.swift")
fi

mkdir -p "$DEST"
echo '{"info":{"author":"xcode","version":1}}' > "$DEST/Contents.json"

for name in "${names[@]}"; do
  for weight in regular bold fill; do
    if [ "$weight" = regular ]; then file="$name"; asset="ph.$name"; else file="$name-$weight"; asset="ph.$name.$weight"; fi
    set="$DEST/$asset.imageset"
    mkdir -p "$set"
    # Template images only use alpha; drop currentColor so every renderer reads plain black.
    curl -fsSL "$BASE/$weight/$file.svg" | sed -e 's/ fill="currentColor"//' -e 's/<svg /<svg width="16" height="16" /' > "$set/$file.svg"
    cat > "$set/Contents.json" <<JSON
{
  "images" : [ { "filename" : "$file.svg", "idiom" : "universal" } ],
  "info" : { "author" : "xcode", "version" : 1 },
  "properties" : { "preserves-vector-representation" : true, "template-rendering-intent" : "template" }
}
JSON
  done
  echo "ph.$name"
done
