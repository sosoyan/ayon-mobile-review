#!/bin/sh
# Xcode runs this in every build. It makes the app icon and the logo inside the app from the pictures in this folder.
# icon.png and logo.png are your own. The app starts with them, and the examples can still be chosen in the settings.
set -e
folder="$SRCROOT/Logo"
images="$SCRIPT_OUTPUT_FILE_0"
work="$SCRIPT_OUTPUT_FILE_1"
info='"info": { "author": "xcode", "version": 1 }'

# add_image <picture> <name> <longest side>
add_image() {
    mkdir -p "$images/$2.imageset"
    sips -s format png -Z "$3" "$1" --out "$images/$2.imageset/image.png" > /dev/null
    echo "{ \"images\": [ { \"filename\": \"image.png\", \"idiom\": \"universal\" } ], $info }" \
        > "$images/$2.imageset/Contents.json"
}

# add_icon <picture> <name>
add_icon() {
    icon="$images/$2.appiconset/icon.png"
    mkdir -p "$images/$2.appiconset"
    # Apple wants 1024 x 1024 pixels without transparency. Other shapes get black bars.
    sips -s format png -Z 1024 --padToHeightWidth 1024 1024 --padColor 000000 "$1" --out "$icon" > /dev/null
    if sips -g hasAlpha "$icon" | grep -q yes; then
        sips -s format jpeg -s formatOptions 100 "$icon" --out "$work" > /dev/null
        sips -s format png "$work" --out "$icon" > /dev/null
    fi
    echo "{ \"images\": [ { \"filename\": \"icon.png\", \"idiom\": \"universal\", \"platform\": \"ios\", \"size\": \"1024x1024\" } ], $info }" \
        > "$images/$2.appiconset/Contents.json"
    # Apps cannot load their icons, so the settings show this picture.
    add_image "$icon" "Preview-$2" 192
}

rm -rf "$images"
mkdir -p "$images"
echo "{ $info }" > "$images/Contents.json"

if [ -f "$folder/icon.png" ]; then
    add_icon "$folder/icon.png" AppIcon
    add_icon "$folder/example-icon.png" ExampleIcon
else
    add_icon "$folder/example-icon.png" AppIcon
fi
add_image "$folder/example-logo.png" ExampleLogo 900
if [ -f "$folder/logo.png" ]; then add_image "$folder/logo.png" OwnLogo 900; fi
