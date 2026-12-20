JAVAC_FLAGS = -Xlint:all -Werror -encoding UTF-8 --release 21
SOURCES = $(wildcard src/throngcast/*.java)
TESTS = $(wildcard tests/throngcast/*.java)
RUN = java -cp build/classes throngcast.Main

build/classes/throngcast/Main.class: $(SOURCES)
	javac $(JAVAC_FLAGS) -d build/classes $(SOURCES)

.PHONY: test run bench lint example clean
test: build/classes/throngcast/Main.class $(TESTS)
	javac $(JAVAC_FLAGS) -cp build/classes -d build/tests $(TESTS)
	java -ea -cp build/classes:build/tests throngcast.Tests

run: build/classes/throngcast/Main.class
	$(RUN) forecast examples/festival.venue examples/festival-counts.csv

bench: build/classes/throngcast/Main.class
	$(RUN) bench

example: build/classes/throngcast/Main.class
	$(RUN) report examples/festival.venue examples/festival-counts.csv --out examples/festival-report.html

lint: $(SOURCES)
	javac $(JAVAC_FLAGS) -d build/lint $(SOURCES)
	javadoc -Xdoclint:all,-missing -quiet -d build/doc $(SOURCES)

clean:
	rm -rf build
