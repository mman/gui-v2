#!/usr/bin/env python3
"""Graft the [WASM Mem] instrumentation onto another build's wasm/index.html.

Replacing a GX device's index.html with ours would also drag in whatever else
has changed between its gui-v2 and our branch -- on a v3.85 device that
includes splash styling our branch does not have -- and would measure our
locally built wasm instead of the one the device actually ships. Grafting keeps
the device on its own shell and its own wasm, and changes only what the
measurement needs.

Both halves come from our instrumented wasm/index.html, so there is one copy of
the instrumentation and this cannot drift from it.

Usage: inject-memdiag.py <instrumented-source> <target> [-o out]
"""

import argparse
import sys

MARKER = '[WASM Mem]'

# (description, anchor, what the anchor becomes). Anchors are matched literally
# and must be unique, so a shell this does not fit is rejected rather than
# silently half-patched.
CALL_SITES = [
    (
        'diagnostics setup',
        "                if (window.wasmDebugEnabled) observeMainThreadStalls();\n"
        "                const tInitStart = performance.now();",
        "                if (window.wasmDebugEnabled) observeMainThreadStalls();\n"
        "\n"
        "                // Memory diagnostics follow the /debug endpoint, and can also be\n"
        "                // turned on per-load with ?memdiag for devices where /debug is\n"
        "                // not reachable. Failed grows are logged either way.\n"
        "                // Opt-in through /memprobe rather than /debug: the probe\n"
        "                // allocates in earnest and takes a few seconds, so it should not\n"
        "                // ride along with ordinary debug logging. The MFD app builds the\n"
        "                // Remote Console URL itself, so a server-side flag is the only\n"
        "                // way to turn this on from a device where no URL can be typed.\n"
        "                //\n"
        "                // Runs before observeWasmMemory() installs its grow hook. The\n"
        "                // hook adopts the first memory it sees as the one to report on,\n"
        "                // and the probe creates and grows memories of its own: with the\n"
        "                // order reversed, the probe's allocations are counted as gui-v2's\n"
        "                // and the heap summary becomes meaningless.\n"
        "                const memProbeEnabled = await checkMemProbeEnabled() || searchParams.has('memprobe');\n"
        "                if (memProbeEnabled) {\n"
        "                    loadingBarText.textContent = 'Probing memory…';\n"
        "                    await probeWasmMemoryCeiling();\n"
        "                    loadingBarText.textContent = 'Downloading...';\n"
        "                }\n"
        "\n"
        "                const mem = observeWasmMemory(window.wasmDebugEnabled || searchParams.has('memdiag'));\n"
        "\n"
        "                const tInitStart = performance.now();",
    ),
    (
        'headroom after compile',
        "                logPerf(`Compile: ${compileMs.toFixed(1)}ms`);",
        "                logPerf(`Compile: ${compileMs.toFixed(1)}ms`);\n"
        "\n"
        "                // Measured here, not on a clean page: this is what instantiate\n"
        "                // will actually be competing with.\n"
        "                if (memProbeEnabled) await probeHeadroomAfterCompile();",
    ),
    (
        'declared limits',
        "                logPerf(`Download: ${downloadMs.toFixed(1)}ms (${sizeInfo})`);",
        "                logPerf(`Download: ${downloadMs.toFixed(1)}ms (${sizeInfo})`);\n"
        "                // Read the limits before the source bytes are dropped below.\n"
        "                mem.setLimits(wasmMemoryLimits(wasmBinary));",
    ),
    (
        'attach to memory',
        "                            successCallback(instance, wasmModule);",
        "                            mem.attach(instance.exports);\n"
        "                            successCallback(instance, wasmModule);",
    ),
    (
        'runtime-init sample',
        "                            showUi(screen);",
        "                            mem.sample('Emscripten runtime initialized');\n"
        "                            showUi(screen);",
    ),
    (
        'summaries and poll',
        "                    console.log(`[WASM Perf] Summary:\\n` + perfLog.map(l => `  ${l}`).join('\\n'));\n"
        "                }",
        "                    console.log(`[WASM Perf] Summary:\\n` + perfLog.map(l => `  ${l}`).join('\\n'));\n"
        "                }\n"
        "\n"
        "                // main() returning is not the end of the story: the QML scene,\n"
        "                // and the swipe view pages that the Axiom failures die inside,\n"
        "                // load after this point. Keep watching.\n"
        "                mem.sample('Qt main() returned');\n"
        "                mem.summary('Qt main() returned');\n"
        "                mem.startPolling();\n"
        "                // The peak at main() is not the peak that matters: the swipe view\n"
        "                // pages load well after it, and that is where the reported Axiom\n"
        "                // failures land. Report once more when that window has passed.\n"
        "                setTimeout(() => mem.summary('60s after start'), 60000);",
    ),
]

# Where the two helper functions go, in both source and target.
FUNCTIONS_ANCHOR = "        async function init()\n        {"


HELPERS = ('wasmMemoryLimits', 'observeWasmMemory',
           'probeWasmMemoryCeiling', 'probeHeadroomAfterCompile',
           'checkMemProbeEnabled')


def extract_functions(source: str) -> str:
    """Pull the helpers out of the instrumented shell, in file order.

    Scanned line by line rather than matched with a regex: these helpers run to
    well over a hundred lines, and a pattern spanning that much text is both
    unreadable and easy to make backtrack.
    """
    lines = source.splitlines(keepends=True)
    out = []
    for name in HELPERS:
        # Some helpers are async, so accept either form of the signature.
        signatures = (f'        function {name}(', f'        async function {name}(')
        start = next((i for i, line in enumerate(lines)
                      if line.startswith(signatures)), None)
        if start is None:
            sys.exit(f'error: could not find {name}() in the source shell')
        # Include the comment block above the signature, which carries the
        # reasoning the instrumentation is useless without.
        while start > 0 and lines[start - 1].startswith('        //'):
            start -= 1
        # These helpers are indented eight spaces, so their closing brace is the
        # next line that is exactly "        }".
        end = next((i for i in range(start, len(lines)) if lines[i].rstrip('\n') == '        }'), None)
        if end is None:
            sys.exit(f'error: could not find the end of {name}()')
        out.append(''.join(lines[start:end + 1]))
    return '\n'.join(out)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument('source', help='instrumented wasm/index.html to copy from')
    ap.add_argument('target', help='index.html to graft onto')
    ap.add_argument('-o', '--output', help='write here instead of stdout')
    args = ap.parse_args()

    source = open(args.source, encoding='utf-8').read()
    target = open(args.target, encoding='utf-8').read()

    if MARKER not in source:
        sys.exit('error: source shell is not instrumented')
    if MARKER in target:
        sys.exit('error: target is already instrumented; nothing to do')

    functions = extract_functions(source)

    if target.count(FUNCTIONS_ANCHOR) != 1:
        sys.exit('error: target has no unique init() to insert before')
    result = target.replace(FUNCTIONS_ANCHOR, functions + '\n' + FUNCTIONS_ANCHOR)

    for description, anchor, replacement in CALL_SITES:
        found = result.count(anchor)
        if found != 1:
            sys.exit(f'error: anchor for "{description}" matched {found} times, expected 1')
        result = result.replace(anchor, replacement)

    if args.output:
        open(args.output, 'w', encoding='utf-8').write(result)
        added = result.count('\n') - target.count('\n')
        print(f'{args.target} -> {args.output}: +{added} lines', file=sys.stderr)
    else:
        sys.stdout.write(result)


if __name__ == '__main__':
    main()
