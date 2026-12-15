CC ?= cc
CFLAGS ?= -std=c11 -D_DEFAULT_SOURCE -O2 -Wall -Wextra -Wpedantic -Wshadow -Wconversion \
          -Wformat=2 -Wstrict-prototypes -fstack-protector-strong -D_FORTIFY_SOURCE=2 -Werror
SAN = -fsanitize=address,undefined -fno-sanitize-recover=undefined -fno-omit-frame-pointer -g
CORE = src/util.c src/linalg.c src/gas.c src/parse.c src/network.c src/calib.c src/surge.c \
       src/risk.c src/frost.c src/plan.c src/synth.c
ALL = $(CORE) src/report.c src/sha256.c
HDR = src/oxreach.h src/sha256.h build/assets.h
EMBED = assets/report.css assets/manrope-latin-500-normal.woff2 assets/manrope-latin-800-normal.woff2

oxreach: src/main.c $(ALL) $(HDR)
	$(CC) $(CFLAGS) -Ibuild -o $@ src/main.c $(ALL) -lm

build/assets.h: tools/embed.c $(EMBED)
	mkdir -p build
	$(CC) -o build/embed tools/embed.c
	build/embed font_500 assets/manrope-latin-500-normal.woff2 \
	            font_800 assets/manrope-latin-800-normal.woff2 \
	            report_css assets/report.css > $@

test: build/san build/unit
	build/unit
	sh tests/cli.sh build/san

build/san: src/main.c $(ALL) $(HDR)
	$(CC) $(CFLAGS) $(SAN) -Ibuild -o $@ src/main.c $(ALL) -lm

build/unit: tests/test_oxreach.c tests/check.h $(ALL) $(HDR)
	$(CC) $(CFLAGS) $(SAN) -Ibuild -o $@ tests/test_oxreach.c $(ALL) -lm

lint: build/assets.h
	clang-tidy --quiet --warnings-as-errors='*' \
	  -checks=-clang-analyzer-security.insecureAPI.DeprecatedOrUnsafeBufferHandling,-clang-analyzer-security.FloatLoopCounter \
	  src/*.c tests/*.c -- -std=c11 -D_DEFAULT_SOURCE -Ibuild
	$(CC) $(CFLAGS) -fanalyzer -Ibuild -c -o /dev/null src/parse.c
	$(CC) $(CFLAGS) -fanalyzer -Ibuild -c -o /dev/null src/network.c
	$(CC) $(CFLAGS) -fanalyzer -Ibuild -c -o /dev/null src/surge.c
	$(CC) $(CFLAGS) -fanalyzer -Ibuild -c -o /dev/null src/report.c

examples: oxreach
	./oxreach report examples/harrow-vale.oxn -o examples/harrow-vale-report.html
	./oxreach report examples/ringed.oxn -o examples/ringed-report.html

clean:
	rm -rf build oxreach

.PHONY: test lint examples clean
