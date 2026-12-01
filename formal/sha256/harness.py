"""Prepare the native harness, and check that it catches bugs.

harness.py prepare DIR copies the guest source and the harness to DIR.
harness.py mutate DIR WORK puts one bug at a time in a copy of DIR.
"""
import os
import pathlib
import shutil
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
PACKAGE = HERE.parent.parent / "accel" / "sha256"

# The accelerator call, which the harness replaces.
ACCELERATOR = """//go:linkname sysShaBuffer sys_sha_buffer
//go:noescape
func sysShaBuffer(outState, inState *uint32, buf unsafe.Pointer, count uint32)
"""

# Each bug is a name, some text of the source, and what takes its place.
BUGS = [
    ("the early Pair",
     "sysShaBuffer(&inner[0], &initState[0], unsafe.Pointer(pair), 1)\n"
     "\tsysShaBuffer(out, &inner[0],",
     "sysShaBuffer(out, &initState[0], unsafe.Pointer(pair), 1)\n"
     "\tsysShaBuffer(out, out,"),
    ("no zeroed words",
     "\t\twords[w] = 0\n\t}\n\t// The length", "\t}\n\t// The length"),
    ("no zeroed bytes",
     "for n++; n&3 != 0; n++ {\n\t\tbuf[n] = 0", "for n++; n&3 != 0; n++ {"),
    ("a zero high word", "bits.ReverseBytes32(size >> 29)", "0"),
    ("one block too few",
     "(n + 9 + BlockSize - 1)", "(n + 8 + BlockSize - 1)"),
    ("the first state for each chunk",
     "state, data = out, data[chunkSize:]", "data = data[chunkSize:]"),
    ("the wrong padding for a pair", "15: 0x00020000", "15: 0x00010000"),
]


def replace(text, old, new):
    """Replace text that has to be there exactly once."""
    if text.count(old) != 1:
        sys.exit(f"the source has this {text.count(old)} times, not once:\n{old}")
    return text.replace(old, new)


def prepare(out):
    shutil.copytree(HERE / "testdata" / "harness", out)
    (out / "go.mod").write_text("module harness\n\ngo 1.24\n")
    for name in ("doc.go", "sha256_zkvm.go"):
        text = (PACKAGE / name).read_text()
        text = replace(text, "\npackage sha256\n", "\npackage main\n")
        if name == "sha256_zkvm.go":
            text = replace(text, "//go:build tinygo.zkvm\n", "")
            text = replace(text, ACCELERATOR, "")
        (out / name).write_text(text)


def mutate(source, work):
    missed = []
    for name, old, new in BUGS:
        shutil.rmtree(work, ignore_errors=True)
        shutil.copytree(source, work)
        path = work / "sha256_zkvm.go"
        path.write_text(replace(path.read_text(), old, new))
        # A bug that doesn't build shows nothing about the harness.
        subprocess.run(["go", "build", "-o", "run", "."], cwd=work,
                       env={**os.environ, "GOWORK": "off"}, check=True)
        run = subprocess.run([work / "run"], capture_output=True, text=True)
        # The harness exits with 1 for a wrong result. A panic exits with 2.
        if run.returncode != 1 or "wrong result" not in run.stderr:
            missed.append(name)
    if missed:
        sys.exit(f"the harness missed: {', '.join(missed)}")
    print(f"ok: the harness caught all {len(BUGS)} bugs")


if __name__ == "__main__":
    command, *paths = sys.argv[1:]
    {"prepare": prepare, "mutate": mutate}[command](*map(pathlib.Path, paths))
