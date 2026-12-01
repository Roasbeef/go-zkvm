//go:build tinygo.zkvm

package sha256

import (
	"encoding/binary"
	"hash"
	"math/bits"
	"unsafe"
)

// sysShaBuffer is the platform's sys_sha_buffer. It is declared without cgo
// so that //go:noescape applies: a cgo call makes every pointer argument
// escape, and in a guest whose allocator never frees, that turns each
// stack buffer handed to the accelerator into a fresh heap allocation.
//
//go:linkname sysShaBuffer sys_sha_buffer
//go:noescape
func sysShaBuffer(outState, inState *uint32, buf unsafe.Pointer, count uint32)

// maxBlocksPerCall bounds a single accelerator call. The platform caps a
// buffer call at 1000 blocks.
const maxBlocksPerCall = 1000

// initState holds H0..H7 with each word's bytes reversed, which is the
// memory order the accelerator uses.
var initState = [8]uint32{
	0x67e6096a, 0x85ae67bb, 0x72f36e3c, 0x3af54fa5,
	0x7f520e51, 0x8c68059b, 0xabd9831f, 0x19cde05b,
}

// digest is an accelerated SHA-256 state. The block buffer is a word array
// so the accelerator always sees a word-aligned block.
type digest struct {
	state [8]uint32
	block [BlockSize / 4]uint32
	nx    int
	len   uint64
}

// New returns a new hash.Hash computing the SHA-256 checksum.
func New() hash.Hash {
	d := new(digest)
	d.Reset()
	return d
}

// Accelerated reports whether this build uses the zkVM accelerator.
func Accelerated() bool {
	return true
}

// Reset resets the digest to its initial state.
func (d *digest) Reset() {
	d.state = initState
	d.nx = 0
	d.len = 0
}

// Size returns the checksum size.
func (d *digest) Size() int { return Size }

// BlockSize returns the hash block size.
func (d *digest) BlockSize() int { return BlockSize }

// blockBytes views the block buffer as bytes.
func (d *digest) blockBytes() *[BlockSize]byte {
	return (*[BlockSize]byte)(unsafe.Pointer(&d.block[0]))
}

// compress runs the accelerator over n whole blocks at p, which must be
// word aligned.
func (d *digest) compress(p unsafe.Pointer, n int) {
	for n > 0 {
		c := n
		if c > maxBlocksPerCall {
			c = maxBlocksPerCall
		}
		sysShaBuffer(&d.state[0], &d.state[0], p, uint32(c))
		p = unsafe.Add(p, c*BlockSize)
		n -= c
	}
}

// Write absorbs p into the digest. It never returns an error.
func (d *digest) Write(p []byte) (int, error) {
	n := len(p)
	d.len += uint64(n)
	buf := d.blockBytes()
	if d.nx > 0 {
		c := copy(buf[d.nx:], p)
		d.nx += c
		p = p[c:]
		if d.nx < BlockSize {
			return n, nil
		}
		d.compress(unsafe.Pointer(&d.block[0]), 1)
		d.nx = 0
	}

	// Every block is staged through the word-aligned block buffer. Handing
	// the caller's bytes to the accelerator directly would need an
	// alignment check, and converting the pointer to an integer makes
	// TinyGo treat the caller's buffer as escaping, which turns every
	// stack buffer that is hashed into a heap allocation.
	for len(p) >= BlockSize {
		copy(buf[:], p[:BlockSize])
		d.compress(unsafe.Pointer(&d.block[0]), 1)
		p = p[BlockSize:]
	}
	d.nx = copy(buf[:], p)

	return n, nil
}

// Sum appends the checksum of the data written so far to b without
// changing the digest.
func (d *digest) Sum(b []byte) []byte {
	d0 := *d
	sum := d0.checkSum()
	return append(b, sum[:]...)
}

// checkSum pads and finishes the digest. Padding writes whole words where
// it can, because byte loops and the platform memset are slow in a guest.
func (d *digest) checkSum() [Size]byte {
	length := d.len << 3
	buf := d.blockBytes()
	buf[d.nx] = 0x80
	i := d.nx + 1
	for ; i < BlockSize && i&3 != 0; i++ {
		buf[i] = 0
	}
	for w := i / 4; w < BlockSize/4; w++ {
		d.block[w] = 0
	}
	if d.nx >= BlockSize-8 {
		d.compress(unsafe.Pointer(&d.block[0]), 1)
		for w := range d.block {
			d.block[w] = 0
		}
	}
	binary.BigEndian.PutUint64(buf[BlockSize-8:], length)
	d.compress(unsafe.Pointer(&d.block[0]), 1)

	var out [Size]byte
	copy(out[:], (*[Size]byte)(unsafe.Pointer(&d.state[0]))[:])
	return out
}

const (
	// chunkBlocks is how many blocks sum stages for one accelerator call.
	// Most inputs fit in one chunk, and then take one call.
	chunkBlocks = 16
	chunkSize   = chunkBlocks * BlockSize
)

var (
	// staged holds less than a chunk and its padding, which can need one
	// more block than a chunk. It is global because the guest allocator
	// never frees. That is safe because guests are single threaded.
	staged [(chunkBlocks + 1) * BlockSize / 4]uint32

	// inner holds a state or a first hash, and the padding after 32
	// bytes. So it is the only block of a double hash's second hash.
	inner = [BlockSize / 4]uint32{8: 0x80, 15: 0x00010000}

	// pairPadding is the block after a 64-byte input.
	pairPadding = [BlockSize / 4]uint32{0: 0x80, 15: 0x00020000}
)

// sum sets out to the SHA-256 of data. It copies data once, into aligned
// words, for the reason that Write gives. It then pads the end in place, so
// the accelerator takes all of it in one call.
func sum(out *uint32, data []byte) {
	size := uint32(len(data))
	buf := (*[(chunkBlocks + 1) * BlockSize]byte)(
		unsafe.Pointer(&staged[0]),
	)
	state := &initState[0]
	for len(data) >= chunkSize {
		copy(buf[:chunkSize], data)
		sysShaBuffer(
			out, state, unsafe.Pointer(&staged[0]), chunkBlocks,
		)
		state, data = out, data[chunkSize:]
	}

	// The padding takes at least nine bytes.
	n := copy(buf[:], data)
	blocks := (n + 9 + BlockSize - 1) / BlockSize
	buf[n] = 0x80
	for n++; n&3 != 0; n++ {
		buf[n] = 0
	}
	words := staged[:blocks*(BlockSize/4)]
	for w := n / 4; w < len(words)-2; w++ {
		words[w] = 0
	}
	// The length is in bits and big-endian. A guest's lengths have 32
	// bits, so the high word holds three bits at most.
	words[len(words)-2] = bits.ReverseBytes32(size >> 29)
	words[len(words)-1] = bits.ReverseBytes32(size << 3)
	sysShaBuffer(out, state, unsafe.Pointer(&staged[0]), uint32(blocks))
}

// Sum256 returns the SHA-256 checksum of the data.
func Sum256(data []byte) [Size]byte {
	var out Node
	sum(&out[0], data)
	return *out.Bytes()
}

// Double sets out to the SHA-256 of the SHA-256 of data.
func Double(out *Node, data []byte) {
	sum(&inner[0], data)
	sysShaBuffer(&out[0], &initState[0], unsafe.Pointer(&inner[0]), 1)
}

// Pair sets out to the SHA-256 of two nodes. out can be one of them.
func Pair(out *Node, pair *[2]Node) {
	sumPair(&out[0], pair)
}

// DoublePair sets out to the SHA-256 of the SHA-256 of two nodes. out can
// be one of them.
func DoublePair(out *Node, pair *[2]Node) {
	sumPair(&inner[0], pair)
	sysShaBuffer(&out[0], &initState[0], unsafe.Pointer(&inner[0]), 1)
}

// sumPair needs no copies, because nodes are aligned. The accelerator
// stores the starting state at its output before it reads the block, so an
// output must not overlap the block. The first call therefore writes to
// inner, and only that call reads the pair.
func sumPair(out *uint32, pair *[2]Node) {
	sysShaBuffer(&inner[0], &initState[0], unsafe.Pointer(pair), 1)
	sysShaBuffer(out, &inner[0], unsafe.Pointer(&pairPadding[0]), 1)
}
