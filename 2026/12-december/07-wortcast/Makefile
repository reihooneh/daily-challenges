CXX      ?= g++
CXXFLAGS ?= -std=c++17 -O2 -Wall -Wextra -Wpedantic -Wshadow -Wconversion -Wno-sign-conversion -Werror
SAN      := -fsanitize=address,undefined -fno-omit-frame-pointer -g -O1

LIB  := src/model.cpp src/ukf.cpp src/io.cpp src/analysis.cpp src/plan.cpp src/chart.cpp
HDRS := $(wildcard src/*.hpp)

.PHONY: all test lint bench clean

all: wortcast

wortcast: $(LIB) src/main.cpp $(HDRS)
	$(CXX) $(CXXFLAGS) $(LIB) src/main.cpp -o $@

tests/run_tests: $(LIB) tests/test_main.cpp $(HDRS)
	$(CXX) -std=c++17 -Wall -Wextra -Wpedantic -Werror $(SAN) -Isrc $(LIB) tests/test_main.cpp -o $@

test: tests/run_tests wortcast
	UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1 ./tests/run_tests
	./tests/cli.sh

lint:
	shellcheck tests/cli.sh
	clang-tidy --quiet --checks=-*,bugprone-*,cert-*,clang-analyzer-*,performance-*,-bugprone-easily-swappable-parameters,-cert-err58-cpp $(LIB) src/main.cpp -- -std=c++17 -Isrc

bench: wortcast
	./wortcast bench

clean:
	rm -f wortcast tests/run_tests
