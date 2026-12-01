//go:build !tinygo.zkvm

package sha256

import (
	"crypto/sha256"
	"hash"
)

// New returns a new hash.Hash computing the SHA-256 checksum.
func New() hash.Hash {
	return sha256.New()
}

// Sum256 returns the SHA-256 checksum of the data.
func Sum256(data []byte) [Size]byte {
	return sha256.Sum256(data)
}

// Accelerated reports whether this build uses the zkVM accelerator.
func Accelerated() bool {
	return false
}

// Double sets out to the SHA-256 of the SHA-256 of data.
func Double(out *Node, data []byte) {
	first := sha256.Sum256(data)
	*out.Bytes() = sha256.Sum256(first[:])
}

// Pair sets out to the SHA-256 of two nodes. out can be one of them.
func Pair(out *Node, pair *[2]Node) {
	var data [2 * Size]byte
	copy(data[:Size], pair[0].Bytes()[:])
	copy(data[Size:], pair[1].Bytes()[:])
	*out.Bytes() = sha256.Sum256(data[:])
}

// DoublePair sets out to the SHA-256 of the SHA-256 of two nodes. out can
// be one of them.
func DoublePair(out *Node, pair *[2]Node) {
	Pair(out, pair)
	*out.Bytes() = sha256.Sum256(out.Bytes()[:])
}
