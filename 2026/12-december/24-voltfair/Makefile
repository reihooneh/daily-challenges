CXX      ?= g++
CXXFLAGS ?= -std=c++17 -O2 -Wall -Wextra -Wpedantic -Wshadow -Wconversion -Wno-sign-conversion \
            -D_FORTIFY_SOURCE=2 -fstack-protector-strong -fPIE
LDFLAGS  ?= -pie -Wl,-z,relro,-z,now

LIB_SRC := src/util.cpp src/feeder.cpp src/data.cpp src/simulate.cpp src/learn.cpp \
           src/envelope.cpp src/watch.cpp src/report.cpp src/validate.cpp
LIB_OBJ := $(LIB_SRC:src/%.cpp=build/%.o)

.PHONY: all test check example validate bench clean

all: voltfair

build/%.o: src/%.cpp src/*.hpp
	@mkdir -p build
	$(CXX) $(CXXFLAGS) -c $< -o $@

voltfair: $(LIB_OBJ) build/main.o
	$(CXX) $(CXXFLAGS) $^ -o $@ $(LDFLAGS)

build/test_main.o: tests/test_main.cpp src/*.hpp
	@mkdir -p build
	$(CXX) $(CXXFLAGS) -Isrc -c $< -o $@

voltfair_tests: $(LIB_OBJ) build/test_main.o
	$(CXX) $(CXXFLAGS) $^ -o $@ $(LDFLAGS)

test: voltfair_tests voltfair
	./voltfair_tests
	./tests/cli_test.sh

# Sanitizer build of the test suite (address + undefined behaviour).
check:
	$(MAKE) clean
	$(MAKE) voltfair_tests CXXFLAGS="-std=c++17 -O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer -Wall -Wextra" LDFLAGS="-fsanitize=address,undefined"
	./voltfair_tests
	$(MAKE) clean

example: voltfair
	./voltfair simulate --customers 18 --days 28 --seed 2024 --fault M11 --fault-ohm 0.12 --fault-day 16 \
	  --out examples/elm-street.csv --truth examples/elm-street-truth.feeder
	./voltfair fit examples/elm-street.csv --out examples/elm-street.feeder
	./voltfair report examples/elm-street.csv --out examples/elm-street-report.html --title "Elm Street, transformer 4471 (synthetic)"

validate: voltfair
	./voltfair validate --feeders 40 --quiet

bench: voltfair
	./voltfair bench

clean:
	rm -rf build voltfair voltfair_tests
