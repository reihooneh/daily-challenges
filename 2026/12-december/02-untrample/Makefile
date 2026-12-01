CC ?= cc
CFLAGS ?= -std=c11 -D_DEFAULT_SOURCE -O2 -Wall -Wextra -Wpedantic -Wshadow -Wconversion \
          -Wformat=2 -fstack-protector-strong -D_FORTIFY_SOURCE=2 -Werror
SAN = -fsanitize=address,undefined -fno-omit-frame-pointer -g
LIB = src/site.c src/model.c src/assoc.c src/analysis.c src/png.c src/rng.c
HDR = src/untrample.h

untrample: src/main.c $(LIB) $(HDR)
	$(CC) $(CFLAGS) -o $@ src/main.c $(LIB) -lm

test: tests/test_untrample.c $(LIB) $(HDR) untrample
	$(CC) $(CFLAGS) $(SAN) -O1 -o tests/run tests/test_untrample.c $(LIB) -lm && ./tests/run
	sh tests/cli.sh ./untrample

lint:
	clang-tidy -checks=-clang-analyzer-security.insecureAPI.DeprecatedOrUnsafeBufferHandling src/*.c tests/*.c -- -std=c11 -D_DEFAULT_SOURCE
	$(CC) -std=c11 -D_DEFAULT_SOURCE -fanalyzer -fsyntax-only $(LIB) src/main.c

clean:
	rm -f untrample tests/run tests/*.png examples/*.png.tmp

.PHONY: test lint clean
