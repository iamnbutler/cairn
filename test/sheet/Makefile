export PATH := $(HOME)/.elan/bin:$(PATH)
export LAKE_ARTIFACT_CACHE := false

.PHONY: lean build run capture lint audit kernel ledger native test check
lean:
	cd lean && lake build

build: lean
	cd lean && ../../../bin/cairn-link --out ../.cairn/lib/libsheet.a
	# SwiftPM cannot see a replaced archive behind -lsheet. Force a fresh link.
	rm -f .build/debug/Sheet
	swift build

.PHONY: app app-check
app: lean
	mkdir -p build
	cd lean && ../../../bin/cairn-link --out ../.cairn/lib/libsheet.a
	rm -f .build/release/Sheet
	# Keep compiler diagnostics and legacy CLI fixture lookup independent of the lane.
	swift build -c release --product Sheet -Xcc "-fmacro-prefix-map=$(abspath ../..)=." \
		-Xswiftc -DWORKSHEET_BUNDLE
	python3 package.py build

app-check: app
	python3 -B package.py check

run: build
	.build/debug/Sheet

lint:
	@grep -rnE 'implemented_by|skipKernelTC|native_decide|bv_decide|(^|[^[:alnum:]_])(axiom|sorry|admit)([^[:alnum:]_]|$$)' lean/*.lean lean/Sheet lean/Worksheet lean/Checks; \
	  test $$? -eq 1 || (echo "sheet: forbidden Lean construct"; exit 1)

ledger: lean
	cd lean && lake exe ledger check --scope sheet --root Checks --lock ../claims.lock

audit: lean
	mkdir -p build
	rm -f build/audit.json
	cd lean && lake exe audit --json ../build/audit.json Checks Checks.Codec Checks.Save Checks.Workbook Checks.Live Sheet Sheet.Codec Sheet.Workbook Worksheet Worksheet.Abi FuzzMain
	python3 check.py audit

kernel:
	mkdir -p build
	cd lean && lake check --inadvisably-no-sandbox >../build/kernel.log 2>&1 || { cat ../build/kernel.log; exit 1; }
	@grep -Fx 'Lean default kernel accepts the solution' build/kernel.log || { echo 'sheet: missing kernel replay'; exit 1; }
	@grep '^Uses axioms:' build/kernel.log

capture: build
	rm -f build/capture/capture.json
	.build/debug/Sheet --map-capture capture.json build/capture
	python3 check.py capture

native: build
	mkdir -p build
	python3 recovery.py >build/recovery.log || { cat build/recovery.log; exit 1; }
	cat build/recovery.log
	@grep -qx "worksheet recovery PASS" build/recovery.log
	.build/debug/Sheet --document-check >build/document.log || { cat build/document.log; exit 1; }
	cat build/document.log
	@grep -qx "worksheet documents PASS" build/document.log
	python3 check.py link
	mkdir -p build
	.build/debug/Sheet --save-check >build/save.log || { cat build/save.log; exit 1; }
	cat build/save.log
	@grep -q '^worksheet replay PASS' build/save.log || { echo 'sheet: missing native save replay'; exit 1; }
	.build/debug/Sheet --toolbar-check >build/toolbar.log || { cat build/toolbar.log; exit 1; }
	cat build/toolbar.log
	@grep -qx 'worksheet toolbar PASS' build/toolbar.log || { echo 'sheet: missing native toolbar replay'; exit 1; }
	.build/debug/Sheet --grid-check >build/grid.log || { cat build/grid.log; exit 1; }
	cat build/grid.log
	@grep -qx 'worksheet grid PASS' build/grid.log || { echo 'sheet: missing grid replay'; exit 1; }
	.build/debug/Sheet --grid-check --clipboard-order >build/clipboard-order.log || { cat build/clipboard-order.log; exit 1; }
	cat build/clipboard-order.log
	python3 check.py clipboard-order
	.build/debug/Sheet --grid-check --editor-identity >build/editor-identity.log || { cat build/editor-identity.log; exit 1; }
	cat build/editor-identity.log
	python3 check.py editor-identity

test: capture native
	rm -f build/fuzz/Worksheet.json build/fuzz77/Worksheet.json
	cd lean && lake exe fuzz Worksheet --seed 0 --iterations 10 --steps 40 --out ../build/fuzz
	cd lean && lake exe fuzz Worksheet --seed 77 --iterations 10 --steps 40 --out ../build/fuzz77
	python3 check.py fuzz

check: lint ledger audit kernel test
