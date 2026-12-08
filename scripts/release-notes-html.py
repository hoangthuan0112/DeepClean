#!/usr/bin/env python3
"""Ghi chú phát hành (Markdown) -> HTML cho khung xem của Sparkle.

    scripts/release-notes-html.py ghi-chu.md > notes.html

Sparkle hiện ghi chú trong một khung WebKit ngay giữa hộp thoại cập nhật.
scripts/release.sh nhúng kết quả này vào <description> của appcast, thay cho
sparkle:releaseNotesLink — trỏ link thì khung đó tải nguyên trang release trên
GitHub (logo, thanh điều hướng, nút Code/Issues) vào trong hộp thoại.

Chỉ nhận phần Markdown hay dùng trong ghi chú: tiêu đề, gạch đầu dòng,
**đậm**, `mã` và [chữ](link).
"""
import html
import re
import sys

CSS = """
:root { color-scheme: light dark; }
html, body { background: transparent; }
body { margin: 0; padding: 12px 14px; color: #1d1d1f;
       font: 13px/1.55 -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif;
       -webkit-font-smoothing: antialiased; }
h2, h3, h4 { font-size: 13px; font-weight: 600; margin: 14px 0 6px; }
h2:first-child, h3:first-child, h4:first-child,
p:first-child, ul:first-child { margin-top: 0; }
p { margin: 0 0 9px; }
ul { margin: 0 0 9px; padding-left: 18px; }
li { margin: 3px 0; }
code { font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px;
       background: rgba(127, 127, 127, 0.18); padding: 1px 4px; border-radius: 4px; }
a { color: #0071e3; text-decoration: none; }
a:hover { text-decoration: underline; }
@media (prefers-color-scheme: dark) {
  body { color: #f2f2f7; }
  a { color: #6cb6ff; }
}
"""

PAGE = """<!DOCTYPE html>
<html lang="vi">
<head>
<meta charset="utf-8">
<style>%s</style>
</head>
<body>
%s
</body>
</html>"""


def inline(text):
    """Escape rồi đổi **đậm**, `mã`, [chữ](link) — thứ tự này giữ được dấu < > trong mã."""
    text = html.escape(text, quote=False)
    text = re.sub(r"`([^`]+)`", r"<code>\1</code>", text)
    text = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", text)
    text = re.sub(r"\[([^\]]+)\]\((https?://[^)\s]+)\)", r'<a href="\2">\1</a>', text)
    return text


def convert(markdown):
    body = []
    in_list = False

    def close_list():
        nonlocal in_list
        if in_list:
            body.append("</ul>")
            in_list = False

    for line in markdown.splitlines():
        line = line.rstrip()
        if not line.strip():
            close_list()
            continue
        heading = re.match(r"(#{1,6})\s+(.*)", line)
        bullet = re.match(r"[-*]\s+(.*)", line)
        if heading:
            close_list()
            level = min(len(heading.group(1)) + 1, 4)
            body.append("<h%d>%s</h%d>" % (level, inline(heading.group(2)), level))
        elif bullet:
            if not in_list:
                body.append("<ul>")
                in_list = True
            body.append("<li>%s</li>" % inline(bullet.group(1)))
        else:
            close_list()
            body.append("<p>%s</p>" % inline(line))
    close_list()
    # "]]>" trong ghi chú sẽ đóng sớm khối CDATA của appcast.
    return PAGE % (CSS, "\n".join(body).replace("]]>", "]]&gt;"))


def main():
    if len(sys.argv) != 2:
        sys.exit("dùng: release-notes-html.py <tệp Markdown>")
    with open(sys.argv[1], encoding="utf-8") as f:
        sys.stdout.write(convert(f.read()) + "\n")


if __name__ == "__main__":
    main()
