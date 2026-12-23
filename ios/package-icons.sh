#!/bin/bash
set -euo pipefail
for scale in 2 3; do
    pixels=$((60 * scale))
    /usr/bin/sips -z "$pixels" "$pixels" "$SCRIPT_INPUT_FILE_0" \
        --out "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/MiFiBar60@$scale"x.png >/dev/null
done
