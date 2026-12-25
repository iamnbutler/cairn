export PATH := $(HOME)/.elan/bin:$(PATH)
export LAKE_ARTIFACT_CACHE := false

.PHONY: build run capture check
build:
	cd lean && lake build && ../../../bin/cairn-link --out ../.cairn/lib/libsheet.a
	swift build

run: build
	.build/debug/Sheet

capture: build
	.build/debug/Sheet --map-capture capture.json build/capture
	python3 -c 'import json; s = json.load(open("build/capture/capture.json"))["sequences"][0]; assert [x["outcome"] for x in s["steps"]] == ["ok"] * 7, s["steps"]'

check: capture
	cd lean && lake exe ledger check --scope sheet --root Checks --lock ../claims.lock
	cd lean && lake exe audit Checks Sheet Worksheet && lake check --inadvisably-no-sandbox
	cd lean && lake exe fuzz Worksheet --seed 0 --iterations 10 --steps 40 --out ../build/fuzz
