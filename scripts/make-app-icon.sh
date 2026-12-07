#!/bin/sh
# Dựng AppIcon.icns rồi đặt vào bản build, ở bước post-build (trước khi Xcode ký),
# để mọi bản build — kể cả archive đem đi công chứng — đều có sẵn icon.
#
# Chạy từ project (xem native/project.base.yml). Icon được nhớ trong thư mục dẫn
# xuất của target nên chỉ vẽ lại khi script vẽ icon đổi.
#
# DEEPCLEAN_ICON_VARIANT=dev thì vẽ bản có lưới blueprint cho build thử nghiệm.
set -eu

root="${DEEPCLEAN_ROOT:-${SRCROOT}}"
maker="${root}/../scripts/create-app-icon.swift"
variant="${DEEPCLEAN_ICON_VARIANT:-release}"
cache="${DERIVED_FILE_DIR}/AppIcon-${variant}.icns"
dest="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/AppIcon.icns"

if [ ! -f "${maker}" ]; then
    echo "warning: không tìm thấy ${maker}, bỏ qua bước tạo icon"
    exit 0
fi

if [ ! -f "${cache}" ] || [ "${maker}" -nt "${cache}" ]; then
    mkdir -p "${DERIVED_FILE_DIR}"
    iconset="${DERIVED_FILE_DIR}/AppIcon-${variant}.iconset"
    rm -rf "${iconset}"
    if [ "${variant}" = dev ]; then
        swift "${maker}" "${iconset}" --dev
    else
        swift "${maker}" "${iconset}"
    fi
    iconutil -c icns "${iconset}" -o "${cache}"
    echo "Đã vẽ icon (${variant})"
fi

mkdir -p "$(dirname "${dest}")"
/usr/bin/ditto "${cache}" "${dest}"
