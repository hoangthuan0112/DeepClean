#!/bin/sh
# Đặt phiên bản cho bản build từ git, để không phải sửa tay số nào:
#
#   CFBundleShortVersionString  MAJOR.MINOR.PATCH
#       MAJOR.MINOR  tag vMAJOR.MINOR mới nhất trên HEAD (ví dụ v1.2);
#                    chưa có tag thì lấy MARKETING_VERSION trong project.base.yml
#       PATCH        số commit kể từ tag đó (chưa có tag: toàn bộ commit)
#   CFBundleVersion  số commit trên HEAD (luôn tăng)
#
# Mở một phiên bản minor/major mới bằng tag: git tag v1.2 && git push origin v1.2
# Chạy ở bước post-build, trước khi Xcode ký sản phẩm.
# Không có git (ví dụ build từ tarball) thì giữ nguyên số trong project.
#
# Bản giữ ở repo khác (bản Photonix) đặt BUILD_NUMBER_EXTRA_ROOT trỏ về repo đó:
# commit của nó được cộng vào build number, và commit kể từ tag được cộng vào
# PATCH, nên sửa ở repo nào thì phiên bản cũng tăng.
set -eu

plist="${TARGET_BUILD_DIR}/${INFOPLIST_PATH}"
root="${DEEPCLEAN_ROOT:-${SRCROOT}}"

if ! build=$(git -C "${root}" rev-list --count HEAD 2>/dev/null); then
    echo "warning: không có git, giữ nguyên phiên bản trong project"
    exit 0
fi

tag=$(git -C "${root}" describe --tags --abbrev=0 --match 'v[0-9]*.[0-9]*' --exclude 'v*.*.*' 2>/dev/null || true)
if [ -n "${tag}" ]; then
    base="${tag#v}"
    patch=$(git -C "${root}" rev-list --count "${tag}..HEAD")
    tag_time=$(git -C "${root}" log -1 --format=%ct "${tag}")
else
    base="${MARKETING_VERSION}"
    patch="${build}"
    tag_time=""
fi

if ! echo "${base}" | grep -Eq '^[0-9]+\.[0-9]+$'; then
    echo "error: phần nền '${base}' phải là MAJOR.MINOR (tag vMAJOR.MINOR hoặc MARKETING_VERSION)"
    exit 1
fi

# Commit của repo phụ (bản Photonix) cũng làm phiên bản tăng. Ở bản checkout
# thường .git là thư mục, còn trong git worktree nó là một file trỏ về repo gốc:
# chấp nhận cả hai, nếu không commit của repo phụ bị bỏ qua và phiên bản tụt.
extra="${BUILD_NUMBER_EXTRA_ROOT:-}"
if [ -n "${extra}" ] && [ -e "${extra}/.git" ]; then
    if extra_build=$(git -C "${extra}" rev-list --count HEAD 2>/dev/null); then
        build=$((build + extra_build))
        if [ -n "${tag_time}" ]; then
            extra_patch=$(git -C "${extra}" rev-list --count --since="${tag_time}" HEAD 2>/dev/null || echo 0)
        else
            extra_patch="${extra_build}"
        fi
        patch=$((patch + extra_patch))
    fi
fi

version="${base}.${patch}"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${version}" "${plist}"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${build}" "${plist}"
echo "Phiên bản ${version} (${build})"
