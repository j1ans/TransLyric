ARCH   ?= arm64e
CXX     = clang++
CXXFLAGS = -arch $(ARCH) -dynamiclib -fobjc-arc -O2 -Wall \
           -framework Foundation
BUILD   = build
DIST    = dist
DYLIB   = $(BUILD)/transmusic.dylib

.PHONY: all clean install run

all: $(DYLIB)

$(DYLIB): src/hook.mm | $(BUILD)
	$(CXX) $(CXXFLAGS) -o $@ $<
	codesign -f -s - $@
	@echo "built $@"

$(BUILD):
	mkdir -p $(BUILD)

clean:
	rm -rf $(BUILD)

# Launch Music with the hook injected + start the sidecar.
run: all
	./scripts/run.sh
