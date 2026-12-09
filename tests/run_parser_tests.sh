#!/bin/zsh
# Ayrıştırıcı testleri: ./tests/run_parser_tests.sh [fixture.json]
set -e
cd "${0:A:h}/.."
mkdir -p build
xcrun swiftc -O -parse-as-library -target arm64-apple-macos14.0 app/Models.swift app/QuestionParser.swift tests/ParserTest.swift -o build/parsertest
./build/parsertest "${1:-handoff/parser-beklenen.json}"
