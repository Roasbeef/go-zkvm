package main

import (
	"math/bits"
	"unsafe"
)

// calls records the data of each accelerator call, when it is not nil.
var calls *[][]byte

// sysShaBuffer takes the place of the platform's call. It reads and writes
// memory in the order of RISC Zero's execute/sha2.rs, as the Lean model
// does: load the state, store it at the output, then for each block load
// the data, compress it and store the state.
func sysShaBuffer(outState, inState *uint32, buf unsafe.Pointer, count uint32) {
	in := (*[8]uint32)(unsafe.Pointer(inState))
	out := (*[8]uint32)(unsafe.Pointer(outState))
	st := *in
	*out = st
	if calls != nil {
		*calls = append(*calls, append([]byte(nil),
			unsafe.Slice((*byte)(buf), 64*count)...))
	}
	for i := uint32(0); i < count; i++ {
		block := *(*[16]uint32)(unsafe.Add(buf, 64*i))
		st = compress(st, block)
		*out = st
	}
}

// compress is FIPS 180-4's. Each word holds its bytes in memory order.
func compress(state [8]uint32, block [16]uint32) [8]uint32 {
	var w [64]uint32
	for i := range block {
		w[i] = bits.ReverseBytes32(block[i])
	}
	for i := 16; i < 64; i++ {
		a, b := w[i-15], w[i-2]
		s0 := bits.RotateLeft32(a, -7) ^ bits.RotateLeft32(a, -18) ^ a>>3
		s1 := bits.RotateLeft32(b, -17) ^ bits.RotateLeft32(b, -19) ^ b>>10
		w[i] = w[i-16] + s0 + w[i-7] + s1
	}
	var v, h [8]uint32
	for i := range state {
		h[i] = bits.ReverseBytes32(state[i])
	}
	v = h
	for i := range w {
		e, a := v[4], v[0]
		s1 := bits.RotateLeft32(e, -6) ^ bits.RotateLeft32(e, -11) ^ bits.RotateLeft32(e, -25)
		t1 := v[7] + s1 + (e&v[5] ^ ^e&v[6]) + k[i] + w[i]
		s0 := bits.RotateLeft32(a, -2) ^ bits.RotateLeft32(a, -13) ^ bits.RotateLeft32(a, -22)
		t2 := s0 + (a&v[1] ^ a&v[2] ^ v[1]&v[2])
		v = [8]uint32{t1 + t2, v[0], v[1], v[2], v[3] + t1, v[4], v[5], v[6]}
	}
	for i := range h {
		h[i] = bits.ReverseBytes32(h[i] + v[i])
	}

	return h
}

var k = [64]uint32{
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
	0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
	0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
	0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
	0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}
