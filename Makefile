CRYSTAL ?= crystal
BIN ?= bin/dual-write-gap-lab

.PHONY: format build spec js-test server-test check run json clean

format:
	$(CRYSTAL) tool format --check src spec

build:
	mkdir -p bin
	$(CRYSTAL) build src/server.cr -o $(BIN) --release --no-debug

spec:
	$(CRYSTAL) spec --error-trace

js-test:
	node --check public/app.js

server-test: build
	sh tests/server_test.sh

check: format spec js-test server-test
	sh -n tests/server_test.sh tests/container_test.sh
	$(BIN) --json | jq -e '.strategies | length == 4' >/dev/null
	test -f public/index.html
	test -f public/styles.css

run: build
	$(BIN)

json: build
	$(BIN) --json

clean:
	rm -f $(BIN)
