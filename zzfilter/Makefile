# ===== ZZFilter 转转筛选助手 =====
# 需要 Theos 环境（macOS 或 Windows 的 WSL2 Ubuntu）
# 构建：make package        输出 .deb 到 packages/ 目录
# 无根越狱（Dopamine/palera1n rootless）：
#   export THEOS_PACKAGE_SCHEME=rootless 后再 make package

TARGET := iphone:clang:latest:13.0
ARCHS = arm64 arm64e
DEBUG = 0
FINALPACKAGE = 1

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = ZZFilter
ZZFilter_FILES = Tweak.xm
ZZFilter_FRAMEWORKS = UIKit Foundation
ZZFilter_CFLAGS = -fobjc-arc

include $(THEOS_MAKE_PATH)/tweak.mk

# 安装后自动杀掉转转进程使其重新注入（进程名以设备上实际为准，可用 ps aux | grep -i zhuan 查）
# after-install::
#	install.exec "killall -9 ZhuanZhuan || true"
