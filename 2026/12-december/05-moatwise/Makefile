JAVAC_FLAGS = -Xlint:all -Werror -encoding UTF-8 --release 21
SOURCES = $(wildcard src/moatwise/*.java)
TESTS = $(wildcard tests/moatwise/*.java)
RUN = java -cp build/classes moatwise.Main

build/classes/moatwise/Main.class: $(SOURCES)
	javac $(JAVAC_FLAGS) -d build/classes $(SOURCES)

.PHONY: test run bench lint clean
test: build/classes/moatwise/Main.class $(TESTS)
	javac $(JAVAC_FLAGS) -cp build/classes -d build/tests $(TESTS)
	java -ea -cp build/classes:build/tests moatwise.Tests

run: build/classes/moatwise/Main.class
	$(RUN) dry examples/tower.txt

bench: build/classes/moatwise/Main.class
	$(RUN) bench

lint: $(SOURCES)
	javac $(JAVAC_FLAGS) -d build/lint $(SOURCES)
	javadoc -Xdoclint:all,-missing -quiet -d build/doc $(SOURCES)

clean:
	rm -rf build
