# A proof of accel/sha256's one-shot functions

[AccelSha.lean](AccelSha.lean) is a Lean 4 model of `Sum256`, `Pair` and
`DoublePair` in [accel/sha256](../../accel/sha256/sha256_zkvm.go), as they
run in a guest. It also models `Double`'s second hash. Its theorems cover
two things that tests can only sample: the padding for every input length,
and outputs that overlap inputs.

## What is proved

| Theorem | Claim |
| --- | --- |
| `sum_correct` | For every input below 2^32 bytes, the code behind `Sum256` hashes the input with the padding of FIPS 180-4, section 5.1.1. Nothing is assumed about the staging buffer's old contents. |
| `padded_length` | The padded input is whole blocks. The padding has fewer than 9 + 64 bytes, so it has as few zeros as possible. |
| `tail_fits` | The last part of the input and its padding fit in the 17 blocks that the staging buffer holds. |
| `ecall_correct` | If the output doesn't overlap the data, a SHA ecall writes the hash of the data that was there before the call. It changes nothing else. |
| `sumPair_correct`, `sumPair_result` | `Pair` returns the right hash, even if its output overlaps its inputs. It changes only the output and the first eight words of `inner`. |
| `doublePair_result` | `DoublePair` returns the right hash, even if its output overlaps its inputs. |
| `second_hash` | The second hash of `Double` and `DoublePair` uses the first hash and the padding after it. |
| `pairPadding_correct`, `innerPadding_correct` | The constants are the padding after 64 bytes and after 32 bytes. |
| `old_pair_block`, `old_pair_is_wrong` | See below. |

The file has no `sorry`. It prints the axioms behind each theorem listed
above. They are only Lean's standard ones: `propext`, `Classical.choice` and
`Quot.sound`.

### Why the order of memory accesses matters

The SHA ecall stores the starting state at its output **before** it reads
any data, and it stores the state again after each block. The model follows
the order in RISC Zero's `risc0/circuit/rv32im/src/execute/sha2.rs`.

An early version of `Pair` let its first call write over its inputs. With
the output over the first input, `old_pair_block` shows that the call hashed
the starting state and the second input. The first input had no effect on
the result. `old_pair_is_wrong` gives an example. It uses a simple function
in place of SHA-256's compression.

## What is assumed

- **The compression function.** It is a parameter, and the proofs never
  look inside it. The accelerator provides it.
- **The package's own memory.** `inner`, `staged`, `pairPadding` and
  `initState` don't overlap each other, the inputs or the caller's output.
  They are private package variables, so the Go code keeps them apart. Each
  memory theorem states the parts that it needs. Only the caller's output
  and the pair can overlap.
- **The order of the ecall.** It comes from the executor's source. The model
  loads the whole state and then stores it. The executor does both a few
  words at a time. The result is the same when the two addresses are equal
  or don't overlap, as in every call here.
- **The translation.** The model was written by hand from the Go source.
  Lean checks the model, not the Go code, and the next section describes how
  the two are compared.
- **The link between the two parts.** The padding theorems work on bytes,
  and the memory theorems on words. `sum_correct` treats each accelerator
  call as hashing the staged bytes. `ecall_correct` is the reason, because
  the output never overlaps the staging buffer. No single theorem covers
  both. `Double` uses `sum_correct` for its first hash and `second_hash` for
  its second one.

The streaming hash (`New`) is not modeled, and neither is the compiler or
the circuit. The [self-test guest](../../examples/accel_selftest/main.go)
runs the compiled code in the zkVM.

## How the model is compared with the Go code

`check.sh` compiles this repository's `sha256_zkvm.go` and `doc.go` natively
in a [harness](testdata/harness/main.go). It replaces only the accelerator
call, with a function that has the same order of memory accesses. Before
each call to `Sum256` or `Double`, the harness fills the staging buffer with
other bytes. The script needs a little-endian machine. It checks that:

- `Sum256` and `Double` equal `crypto/sha256` for each length from 0 to
  5,200 bytes, at four alignments.
- `Sum256` is right for 2^29 + 5 bytes, which is the only length here that
  needs the high word of the bit count.
- `Pair` and `DoublePair` are right at 25 output positions, including each
  one that overlaps the inputs. Only the output changes in the memory around
  the inputs.
- The last staged blocks equal the Lean model's, byte for byte, for 160
  lengths.

It then puts seven bugs in copies of the source, one at a time, including
the early `Pair`. The harness has to catch all of them.

If someone changes the Go code without changing the model, `check.sh` can
catch the difference, but only for the inputs above. A change to the code
still needs a matching change to the model.

## Running it

Install Go, Python 3 and [elan](https://github.com/leanprover/elan), which
gets the Lean version in [lean-toolchain](lean-toolchain). This takes about
30 seconds once Lean is installed, and about 600 MB of memory. CI doesn't
run it, so run it again after changing `sha256_zkvm.go`.

```sh
formal/sha256/check.sh
```
