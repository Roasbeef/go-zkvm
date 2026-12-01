// This harness runs the guest source of accel/sha256 natively. Only its
// accelerator call is replaced, by the one in ecall.go. It compares each
// result with crypto/sha256. With the argument "staged" it prints the
// staged bytes, for a comparison with the Lean model. The guest source is
// copied here by harness.py, so this directory does not build on its own.
package main

import (
	stdsha "crypto/sha256"
	"fmt"
	"log"
	"os"
	"unsafe"
)

// dirty fills the staging buffer with other bytes.
func dirty() {
	for i := range staged {
		staged[i] = 0xaaaaaaaa
	}
}

func twice(b []byte) [32]byte {
	h := stdsha.Sum256(b)
	return stdsha.Sum256(h[:])
}

func main() {
	if len(os.Args) == 2 && os.Args[1] == "staged" {
		printStaged()
		return
	}
	data := make([]byte, 5300)
	for i := range data {
		data[i] = byte(i*7 + i>>8 + 3)
	}
	checked := 0
	for n := 0; n <= 5200; n++ {
		for at := 0; at < 4; at++ {
			in := data[at : at+n]
			dirty()
			if Sum256(in) != stdsha.Sum256(in) {
				log.Fatalf("wrong result: Sum256, %d bytes at %d", n, at)
			}
			var out Node
			dirty()
			Double(&out, in)
			if *out.Bytes() != twice(in) {
				log.Fatalf("wrong result: Double, %d bytes at %d", n, at)
			}
			checked += 2
		}
	}

	// out takes every position that shares a word with the pair, and the
	// ones just past each end. A Node at p overlaps the pair at 8 to 23.
	for p := 0; p <= 24; p++ {
		for _, f := range []struct {
			name string
			run  func(*Node, *[2]Node)
			want func([]byte) [32]byte
		}{
			{"Pair", Pair, func(b []byte) [32]byte { return stdsha.Sum256(b) }},
			{"DoublePair", DoublePair, twice},
		} {
			var mem [32]uint32
			for i := range mem {
				mem[i] = uint32(i)*0x9e3779b9 + 1
			}
			before := mem
			pair := (*[2]Node)(unsafe.Pointer(&mem[8]))
			var raw [64]byte
			copy(raw[:32], pair[0].Bytes()[:])
			copy(raw[32:], pair[1].Bytes()[:])
			out := (*Node)(unsafe.Pointer(&mem[p]))
			f.run(out, pair)
			if *out.Bytes() != f.want(raw[:]) {
				log.Fatalf("wrong result: %s, out at word %d", f.name, p)
			}
			for i := range mem {
				if (i < p || i >= p+8) && mem[i] != before[i] {
					log.Fatalf("wrong result: %s changed word %d, out at word %d",
						f.name, i, p)
				}
			}
			checked++
		}
	}

	// This length needs the high word of the bit count.
	big := make([]byte, 1<<29+5)
	for i := 0; i < len(big); i += 4093 {
		big[i] = byte(i >> 12)
	}
	dirty()
	if Sum256(big) != stdsha.Sum256(big) {
		log.Fatal("wrong result: Sum256, above 2^29 bytes")
	}
	fmt.Println("ok:", checked+1, "results equal crypto/sha256, the longest of",
		len(big), "bytes")
}

// printStaged prints the last accelerator call's data for some lengths. The
// Lean model prints the same lines.
func printStaged() {
	for _, n := range lengths() {
		data := make([]byte, n)
		for i := range data {
			data[i] = byte(i*7 + 3)
		}
		var got [][]byte
		calls = &got
		dirty()
		Sum256(data)
		calls = nil
		fmt.Printf("%d %v\n", n, got[len(got)-1])
	}
}

func lengths() []int {
	var out []int
	for n := 0; n <= 135; n++ {
		out = append(out, n)
	}
	for n := 1000; n <= 1023; n++ {
		out = append(out, n)
	}

	return out
}
