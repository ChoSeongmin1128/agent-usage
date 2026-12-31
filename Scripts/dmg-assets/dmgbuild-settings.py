# dmgbuild 설정. release.py가 앱과 이 폴더의 경로를 -D app=<경로> -D assets=<경로>로 넘긴다.
import os

app = defines["app"]  # noqa: F821

format = "UDZO"
filesystem = "HFS+"
files = [app]
symlinks = {"Applications": "/Applications"}
icon = app + "/Contents/Resources/AppIcon.icns"

# Finder는 배경이 어두워도 아이콘 이름을 검게 쓰므로 밝은 배경만 쓸 수 있다.
background = os.path.join(defines["assets"], "background.png")  # noqa: F821
# 높이는 배경 400에 제목 막대 32를 더한 것
window_rect = ((200, 120), (640, 432))
default_view = "icon-view"
icon_size = 104
text_size = 13
# 배경에 그린 게이지의 채운 쪽과 빈 쪽
icon_locations = {os.path.basename(app): (164, 180), "Applications": (476, 180)}
