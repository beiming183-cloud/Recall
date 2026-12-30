#!/bin/bash
set -eu
cd "$(dirname "$0")"
app="build/Recall.app"
flags=()
if [ "$#" -gt 0 ]; then app=build/Test.app; flags=(-D VERIFY); fi
root="$app/Contents"
r="$root/Resources"
mkdir -p "$root/MacOS" "$r/Books"
cp node_modules/dompurify/dist/purify.min.js "$r/"
cp node_modules/dompurify/LICENSE "$r/DOMPurify-LICENSE"
cp Web/* "$r/"
cp Guide.md "$r/"
cp Shortcuts.md "$r/RecallShortcuts.md"
cp Info.plist "$root/"
if [ "$#" -gt 0 ]; then
  /usr/libexec/PlistBuddy \
    -c "Set :CFBundleIdentifier io.github.beiming183-cloud.Recall.test" \
    -c "Set :CFBundleName Recall测试" \
    -c "Set :CFBundleDisplayName Recall测试" \
    -c "Delete :CFBundleDocumentTypes" \
    "$root/Info.plist" >/dev/null
fi
cp node_modules/lucide-static/LICENSE "$r/Lucide-LICENSE"
python3 - <<'PY' > "$r/icons.js"
import json,pathlib
data={s:pathlib.Path('node_modules/lucide-static/icons/'+s+'.svg').read_text() for s in 'sun moon graduation-cap corner-up-left sliders-horizontal sparkles book-open-check eye eye-off keyboard arrow-up-down text-cursor-input tags shuffle settings-2 library-big book-open headphones file-text folder clock-3 notebook-pen highlighter pencil plus search x check chevron-left chevron-right ellipsis trash-2 download folder-open panel-right sticky-note bookmark minus arrow-up-right chevrons-up-down square-dashed-mouse-pointer archive-restore arrow-left arrow-right chevron-up rectangle-horizontal bold underline strikethrough undo-2 redo-2 panel-left mouse-pointer-2 eraser scan move-horizontal rows-2 layout-grid list chevron-down link'.split()}
data['eraser']=pathlib.Path('Web/eraser.svg').read_text()
print('const icons='+json.dumps(data))
PY
if [ ! -e build/AppIcon.icns ] || [ Web/icon.png -nt build/AppIcon.icns ]; then
  mkdir -p build/AppIcon.iconset
  for n in 16 32 128 256 512; do
    sips -z "$n" "$n" Web/icon.png --out "build/AppIcon.iconset/icon_${n}x${n}.png" >/dev/null
    sips -z "$((2*n))" "$((2*n))" Web/icon.png --out "build/AppIcon.iconset/icon_${n}x${n}@2x.png" >/dev/null
  done
  iconutil -c icns build/AppIcon.iconset
fi
cp build/AppIcon.icns "$r"
touch build/empty
echo '{"version":0,"roots":[{"type":"file","name":"/Library/Developer/CommandLineTools/usr/include/swift/bridging.modulemap","external-contents":"'"$PWD"'/build/empty"}]}' > build/overlay.yaml
swiftc -vfsoverlay "$PWD/build/overlay.yaml" -module-cache-path "$PWD/build/modules" main.swift Reading.swift Publishing.swift Docx.swift Imports.swift ${flags[@]-} -o "$root/MacOS/Shelf"
touch "$app"
codesign --force --sign - "$app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$PWD/$app" >/dev/null 2>&1 || true
