# 在 Mac 上编译 arm64 dylib（免越狱注入重签版微信用）
# 用法：make            -> build/libWcbb.dylib
#       make clean

SDK := $(shell xcrun --sdk iphoneos --show-sdk-path)
CC := $(shell xcrun --sdk iphoneos --find clang)
MIN_IOS := 14.0

CFLAGS := -target arm64-apple-ios$(MIN_IOS) -isysroot $(SDK) \
          -fobjc-arc -O2 -Wall -Wno-unused-function
LDFLAGS := -dynamiclib -target arm64-apple-ios$(MIN_IOS) -isysroot $(SDK) \
           -framework UIKit -framework Foundation -framework Photos -framework CoreGraphics -framework UniformTypeIdentifiers -framework QuartzCore \
           -install_name @executable_path/Frameworks/libWcbb.dylib

SOURCES := src/YSLog.m src/YSPreferences.m src/YSSettingsViewController.m \
           src/YSForwardManager.m src/YSChatFeatures.m src/YSHooks.m
OBJECTS := $(SOURCES:src/%.m=build/%.o)

all: build/libWcbb.dylib

build/%.o: src/%.m
	@mkdir -p build
	$(CC) $(CFLAGS) -c $< -o $@ 2>build/err.log || (cat build/err.log; grep -m 10 -E 'error|Undefined|ld:|_OBJC|referenced|symbol' build/err.log | while IFS= read -r line; do echo "::error::$$line"; done; exit 1)

build/libWcbb.dylib: $(OBJECTS)
	$(CC) $(LDFLAGS) $(OBJECTS) -o $@ 2>build/err.log || (cat build/err.log; grep -m 10 -E 'error|Undefined|ld:|_OBJC|referenced|symbol' build/err.log | while IFS= read -r line; do echo "::error::$$line"; done; exit 1)
	@cp $@ build/libYSForward.dylib
	@echo "已生成 $@"

clean:
	rm -rf build
