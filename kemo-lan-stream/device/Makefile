# rtp_hook.so —— 设备端 LD_PRELOAD 拦截库
#
# 目标设备：Allwinner V837S / Tina Linux / ARMv7 / musl / hard-float
# 默认交叉前缀是 musl hard-float；用你的 Tina SDK 工具链时改 CROSS=。
#
# 用法：
#   make                      # 用 $(CROSS)gcc 交叉编译出 rtp_hook.so
#   make CROSS=               # 用宿主 gcc 编（仅验证代码/告警，产物不可上设备）
#   make CROSS=arm-linux-musleabihf-        # 显式指定
#   make check                # readelf 检查架构 / 依赖 / 导出符号
#   make clean
#
# 产物体积目标 < 30KB（优化目标，非正确性硬指标）。

CROSS   ?= arm-linux-musleabihf-
CC       = $(CROSS)gcc
READELF  = $(CROSS)readelf
STRIP    = $(CROSS)strip

# -U_FORTIFY_SOURCE / -fno-stack-protector：去掉 __*_chk、__stack_chk_* 等依赖，
# 让 musl 上未解析符号面最小、体积最小。-fno-asynchronous-unwind-tables 再瘦身。
CFLAGS  ?= -shared -fPIC -O2 -Wall -Wextra -Wno-unused-parameter \
           -ffunction-sections -fdata-sections \
           -U_FORTIFY_SOURCE -D_FORTIFY_SOURCE=0 \
           -fno-stack-protector -fno-asynchronous-unwind-tables
LDFLAGS ?= -Wl,--gc-sections -Wl,-z,now
LIBS     = -ldl -lpthread

TARGET   = rtp_hook.so
SRC      = rtp_hook.c

.PHONY: all check clean strip

all: $(TARGET)

$(TARGET): $(SRC)
	$(CC) $(CFLAGS) -o $@ $< $(LDFLAGS) $(LIBS)
	-$(STRIP) --strip-unneeded $@ 2>/dev/null || true
	@echo "built $@ ($$(wc -c < $@) bytes)"

check: $(TARGET)
	@echo "== readelf -h =="; $(READELF) -h $(TARGET)
	@echo "== readelf -d (NEEDED) =="; $(READELF) -d $(TARGET) | grep -E 'NEEDED|SONAME' || true
	@echo "== exported sendto =="; $(READELF) -Ws $(TARGET) | grep -i sendto || true
	@echo "== undefined symbols =="; $(READELF) -Ws $(TARGET) | grep -i UND | head -40 || true

clean:
	rm -f $(TARGET)
