#!/bin/bash
# No AppKit startup, flags or installed binaries. Run only this link's output.
set -euo pipefail
temp=$(mktemp -d "$PWD/build/document.XXXXXX")
trap 'rm -rf "$temp"' EXIT
d=$(cd host && swift build --show-bin-path)
app=$(cd lean && lake query -q Cairn.DocumentTest:c.o)
lib=build/lib/libcairn_lean.a
nm -gU "$lib" > "$temp/symbols" 2>/dev/null
if grep -E ' (_cairn_(app_|document_test_)|_.*Cairn_DocumentTest|_initialize_Lean($|_))' "$temp/symbols"; then
    echo "document-check: unexpected production archive dependency" >&2
    exit 1
fi
if swiftc -swift-version 6 -target "$(uname -m)-apple-macosx27.0" \
    -I "$d" -I test/embed -I host/Sources/CLean/include -import-objc-header test/document/exports.h \
    test/document/main.swift "$d/CLean.o" "$d/CairnFrame.o" "$d/CairnHost.o" "$d/CairnRender.o" \
    -Xlinker "$app" "$lib" -lc++ -Xlinker -stack_size -Xlinker 0x4000000 -o "$temp/replay"; then
    python3 -c 'import subprocess, sys
subprocess.run(["./replay"], cwd=sys.argv[1], check=True, timeout=60)' "$temp"
else
    exit 1
fi
# Separate offscreen-only AppKit process. Never dispatch through a launch flag.
if swiftc -parse-as-library -swift-version 6 -target "$(uname -m)-apple-macosx27.0" \
    -I "$d" -I test/embed -I host/Sources/CLean/include -import-objc-header test/document/exports.h \
    test/document/Windows.swift "$d/CLean.o" "$d/CairnFrame.o" "$d/CairnHost.o" "$d/CairnRender.o" \
    -Xlinker "$app" "$lib" -lc++ -Xlinker -stack_size -Xlinker 0x4000000 -o "$temp/windows"; then
    python3 -c 'import pathlib, subprocess, sys
root = pathlib.Path(sys.argv[1])
subprocess.run(["./windows"], cwd=root, check=True, timeout=60)
assert (root / "windows.pass").read_text() == "pass", "child exited before completing checks"' "$temp"
else
    exit 1
fi
