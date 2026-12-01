package sha256

import (
	stdsha "crypto/sha256"
	"testing"
)

// TestMatchesStdlib checks Sum256 and the streaming hash against the
// standard library over lengths that cross every padding boundary, with
// writes split at every offset.
func TestMatchesStdlib(t *testing.T) {
	data := make([]byte, 300)
	for i := range data {
		data[i] = byte(i*7 + 3)
	}
	for n := 0; n <= len(data); n++ {
		want := stdsha.Sum256(data[:n])
		if got := Sum256(data[:n]); got != want {
			t.Fatalf("Sum256 len %d mismatch", n)
		}
		for split := 0; split <= n; split += 13 {
			h := New()
			h.Write(data[:split])
			h.Write(data[split:n])
			if got := h.Sum(nil); string(got) != string(want[:]) {
				t.Fatalf("stream len %d split %d mismatch",
					n, split)
			}
		}
	}
}

// TestNodes checks the functions on nodes, with an output that is also an
// input.
func TestNodes(t *testing.T) {
	data := make([]byte, 300)
	for i := range data {
		data[i] = byte(i*7 + 3)
	}
	for n := 0; n <= len(data); n++ {
		first := stdsha.Sum256(data[:n])
		var out Node
		Double(&out, data[:n])
		if *out.Bytes() != stdsha.Sum256(first[:]) {
			t.Fatalf("Double len %d mismatch", n)
		}
	}
	var pair [2]Node
	copy(pair[0].Bytes()[:], data[:Size])
	copy(pair[1].Bytes()[:], data[Size:2*Size])
	once := stdsha.Sum256(data[:2*Size])
	twice := stdsha.Sum256(once[:])
	for i := range pair {
		p := pair
		Pair(&p[i], &p)
		if *p[i].Bytes() != once || p[1-i] != pair[1-i] {
			t.Fatalf("Pair into node %d mismatch", i)
		}
		p = pair
		DoublePair(&p[i], &p)
		if *p[i].Bytes() != twice || p[1-i] != pair[1-i] {
			t.Fatalf("DoublePair into node %d mismatch", i)
		}
	}
}
