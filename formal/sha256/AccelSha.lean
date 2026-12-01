/-
A model of accel/sha256's one-shot functions, for the guest build. The
README lists the theorems and what they assume.

Part A covers `sum`: what it stages and hashes, for every input below 2^32
bytes and any old contents of the staging buffer. Part B covers the pair
functions and `Double`'s second call. It uses the order in which RISC
Zero's SHA ecall reads and writes memory.

The compression function is a parameter. The model is written by hand from
the Go source. check.sh compares the two.
-/

set_option linter.deprecated false

namespace AccelSha

/-! ## Part A: staging and padding. Bytes are natural numbers. -/

abbrev Buf := Nat → Nat

/-- `buf[i] = v`. -/
def setByte (b : Buf) (i v : Nat) : Buf := fun j => if j = i then v else b j

/-- `copy(buf[:], data)`. -/
def copyIn (b : Buf) (data : List Nat) : Buf := fun j => data.getD j (b j)

/-- The first `n` bytes, as the accelerator reads them. -/
def readBuf (b : Buf) (n : Nat) : List Nat := (List.range n).map b

/-- `words[w] = v` on a little-endian machine. -/
def setWord (b : Buf) (w v : Nat) : Buf :=
  fun j => if j / 4 = w then v / 256 ^ (j % 4) % 256 else b j

/-- `bits.ReverseBytes32`. -/
def rev32 (v : Nat) : Nat :=
  v % 256 * 16777216 + v / 256 % 256 * 65536 + v / 65536 % 256 * 256
    + v / 16777216 % 256

/-- `for ; n&3 != 0; n++ { buf[n] = 0 }`, which gives the last `n` too. -/
def zeroBytes (b : Buf) (n : Nat) : Buf × Nat :=
  if n % 4 = 0 then (b, n) else zeroBytes (setByte b n 0) (n + 1)
termination_by (4 - n % 4) % 4
decreasing_by omega

/-- `for w := w; w < stop; w++ { words[w] = 0 }`. -/
def zeroWords (b : Buf) (w stop : Nat) : Buf :=
  if w < stop then zeroWords (setWord b w 0) (w + 1) stop else b
termination_by stop - w

/-- `(n + 9 + BlockSize - 1) / BlockSize`. -/
def tailBlocks (n : Nat) : Nat := (n + 9 + 64 - 1) / 64

/-- The part of `sum` after its loop. `size` is the whole input's length. -/
def stageTail (b : Buf) (data : List Nat) (size : Nat) : Buf :=
  let n := data.length
  let words := tailBlocks n * 16
  let z := zeroBytes (setByte (copyIn b data) n 128) (n + 1)
  let b := zeroWords z.1 (z.2 / 4) (words - 2)
  let b := setWord b (words - 2) (rev32 (size / 2 ^ 29))
  setWord b (words - 1) (rev32 (size * 8 % 2 ^ 32))

/-! The specification is FIPS 180-4, section 5.1.1, for whole bytes. -/

/-- The length in bits, as eight big-endian bytes. -/
def lengthBytes (size : Nat) : List Nat :=
  (List.range 8).map fun i => size * 8 / 256 ^ (7 - i) % 256

/-- A one bit, the fewest zero bits that fit, and the length. -/
def padding (size : Nat) : List Nat :=
  128 :: (List.replicate ((119 - size % 64) % 64) 0 ++ lengthBytes size)

/-- The padded message is whole blocks, and no shorter padding would be. -/
theorem padded_length (size : Nat) :
    (size + (padding size).length) % 64 = 0 ∧
      (padding size).length < 9 + 64 := by
  simp [padding, lengthBytes]
  omega

theorem zeroBytes_spec (b : Buf) (n : Nat) :
    (zeroBytes b n).2 = (n + 3) / 4 * 4 ∧
      ∀ j, (zeroBytes b n).1 j =
        if n ≤ j ∧ j < (n + 3) / 4 * 4 then 0 else b j := by
  induction b, n using zeroBytes.induct with
  | case1 b n h =>
    rw [zeroBytes, if_pos h]
    refine ⟨by simp only; omega, fun j => ?_⟩
    rw [if_neg (by omega)]
  | case2 b n h ih =>
    rw [zeroBytes, if_neg h]
    refine ⟨by rw [ih.1]; omega, fun j => ?_⟩
    rw [ih.2 j]
    simp only [setByte]
    split <;> split <;> (try split) <;> first | rfl | omega

theorem zeroWords_spec (b : Buf) (w stop : Nat) (j : Nat) :
    zeroWords b w stop j = if w ≤ j / 4 ∧ j / 4 < stop then 0 else b j := by
  induction b, w using zeroWords.induct (stop := stop) with
  | case1 b w h ih =>
    rw [zeroWords, if_pos h, ih]
    simp only [setWord]
    split <;> split <;> (try split) <;>
      first | rfl | omega | simp [Nat.zero_div]
  | case2 b w h =>
    rw [zeroWords, if_neg h, if_neg (by omega)]

/-- Writing a reversed word stores its bytes in big-endian order. -/
theorem rev32_byte (v k : Nat) (hk : k < 4) :
    rev32 v / 256 ^ k % 256 = v / 256 ^ (3 - k) % 256 := by
  have h0 : v % 256 < 256 := Nat.mod_lt _ (by decide)
  have h1 : v / 256 % 256 < 256 := Nat.mod_lt _ (by decide)
  have h2 : v / 65536 % 256 < 256 := Nat.mod_lt _ (by decide)
  have h3 : v / 16777216 % 256 < 256 := Nat.mod_lt _ (by decide)
  have : k = 0 ∨ k = 1 ∨ k = 2 ∨ k = 3 := by omega
  rcases this with rfl | rfl | rfl | rfl <;>
    simp only [rev32, Nat.reducePow, Nat.reduceSub, Nat.pow_zero, Nat.div_one] <;>
    generalize v % 256 = a at * <;>
    generalize v / 256 % 256 = b at * <;>
    generalize v / 65536 % 256 = c at * <;>
    generalize v / 16777216 % 256 = d at * <;>
    omega

/-- The staged blocks fit in the 17 that the buffer holds. -/
theorem tail_fits (n : Nat) (h : n < 1024) : tailBlocks n ≤ 17 := by
  unfold tailBlocks; omega

/-- Where each staged byte comes from. -/
theorem stageTail_byte (b : Buf) (data : List Nat) (size j : Nat)
    (hj : j < tailBlocks data.length * 64) :
    stageTail b data size j =
      if j < data.length then data.getD j 0
      else if j = data.length then 128
      else if j < tailBlocks data.length * 64 - 8 then 0
      else if j < tailBlocks data.length * 64 - 4 then
        rev32 (size / 2 ^ 29) / 256 ^ (j % 4) % 256
      else rev32 (size * 8 % 2 ^ 32) / 256 ^ (j % 4) % 256 := by
  have hb : tailBlocks data.length = (data.length + 72) / 64 := by
    unfold tailBlocks; omega
  obtain ⟨hz2, hz1⟩ :=
    zeroBytes_spec (setByte (copyIn b data) data.length 128) (data.length + 1)
  have hcopy : j < data.length → data.getD j (b j) = data.getD j 0 := by
    intro h
    simp [List.getD_eq_getElem?_getD, List.getElem?_eq_getElem h]
  simp only [stageTail, setWord, zeroWords_spec, hz1, hz2, setByte, copyIn]
  rw [hb] at hj ⊢
  generalize data.length = n at *
  by_cases h1 : j / 4 = (n + 72) / 64 * 16 - 1
  · rw [if_pos h1, if_neg (by omega), if_neg (by omega), if_neg (by omega),
      if_neg (by omega)]
  rw [if_neg h1]
  by_cases h2 : j / 4 = (n + 72) / 64 * 16 - 2
  · rw [if_pos h2, if_neg (by omega), if_neg (by omega), if_neg (by omega),
      if_pos (by omega)]
  rw [if_neg h2]
  by_cases h3 : j < n
  · rw [if_neg (by omega), if_neg (by omega), if_neg (by omega), if_pos h3]
    exact hcopy h3
  rw [if_neg h3]
  by_cases h4 : j = n
  · rw [if_neg (by omega), if_neg (by omega), if_pos h4, if_pos h4]
  have h6 : j < (n + 72) / 64 * 64 - 8 := by omega
  simp only [if_neg h4, if_pos h6]
  by_cases h5 : (n + 1 + 3) / 4 * 4 / 4 ≤ j / 4 ∧ j / 4 < (n + 72) / 64 * 16 - 2
  · rw [if_pos h5]
  · rw [if_neg h5, if_pos (by omega)]

/-- The tail that is hashed is the data and its FIPS 180-4 padding. `size`
is the whole input's length. The chunks before the tail are whole blocks,
so the two lengths agree modulo 64. Nothing is assumed about the buffer's
old contents `b`. -/
theorem stageTail_correct (b : Buf) (data : List Nat) (size : Nat)
    (hmod : size % 64 = data.length % 64) (hsize : size < 2 ^ 32) :
    readBuf (stageTail b data size) (tailBlocks data.length * 64) =
      data ++ padding size := by
  have hb : tailBlocks data.length = (data.length + 72) / 64 := by
    unfold tailBlocks; omega
  apply List.ext_getElem
  · simp [readBuf, padding, lengthBytes, hb]
    omega
  intro j h1 h2
  have hj : j < tailBlocks data.length * 64 := by simpa [readBuf] using h1
  have hleft : (readBuf (stageTail b data size)
      (tailBlocks data.length * 64))[j] = stageTail b data size j := by
    simp [readBuf]
  rw [hleft, stageTail_byte b data size j hj]
  by_cases h3 : j < data.length
  · rw [if_pos h3, List.getElem_append_left h3]
    simp [List.getD_eq_getElem?_getD, List.getElem?_eq_getElem h3]
  rw [if_neg h3, List.getElem_append_right (by omega)]
  simp only [padding]
  by_cases h4 : j = data.length
  · subst h4
    simp
  rw [if_neg h4]
  obtain ⟨i, rfl⟩ : ∃ i, j = data.length + 1 + i := ⟨j - data.length - 1, by omega⟩
  have hi : data.length + 1 + i - data.length = i + 1 := by omega
  simp only [hi, List.getElem_cons_succ]
  rw [hb] at hj ⊢
  by_cases h5 : data.length + 1 + i < (data.length + 72) / 64 * 64 - 8
  · rw [if_pos h5, List.getElem_append_left (by simp; omega)]
    simp
  rw [if_neg h5, List.getElem_append_right (by simp; omega)]
  simp only [List.length_replicate, lengthBytes, List.getElem_map,
    List.getElem_range]
  obtain ⟨k, hk, hk8⟩ : ∃ k, i - (119 - size % 64) % 64 = k ∧ k < 8 :=
    ⟨_, rfl, by omega⟩
  rw [hk]
  by_cases h6 : data.length + 1 + i < (data.length + 72) / 64 * 64 - 4
  · rw [if_pos h6, rev32_byte _ _ (Nat.mod_lt _ (by decide))]
    have hpos : (data.length + 1 + i) % 4 = k ∧ k < 4 := by omega
    rw [hpos.1]
    have : k = 0 ∨ k = 1 ∨ k = 2 ∨ k = 3 := by omega
    rcases this with rfl | rfl | rfl | rfl <;>
      simp only [Nat.reducePow, Nat.reduceSub, Nat.pow_zero, Nat.div_one] <;> omega
  · rw [if_neg h6, rev32_byte _ _ (Nat.mod_lt _ (by decide))]
    have hpos : (data.length + 1 + i) % 4 = k - 4 ∧ 4 ≤ k := by omega
    rw [hpos.1]
    have : k = 4 ∨ k = 5 ∨ k = 6 ∨ k = 7 := by omega
    rcases this with rfl | rfl | rfl | rfl <;>
      simp only [Nat.reducePow, Nat.reduceSub, Nat.pow_zero, Nat.div_one] <;> omega

/-! ### The chunk loop -/

section Hash

variable {S : Type} (compress : S → List Nat → S)

/-- Hash the whole 64-byte blocks of a byte list. -/
def run (s : S) (bytes : List Nat) : S :=
  if 64 ≤ bytes.length then run (compress s (bytes.take 64)) (bytes.drop 64) else s
termination_by bytes.length
decreasing_by simp; omega

/-- SHA-256 from a starting state, as FIPS 180-4 defines it. -/
def sha256 (iv : S) (data : List Nat) : S :=
  run compress iv (data ++ padding data.length)

/-- `sum`. The accelerator hashes what is staged. Part B shows that this
holds when its output does not overlap the staging buffer. -/
def sum (s : S) (b : Buf) (data : List Nat) (size : Nat) : S :=
  if 1024 ≤ data.length then
    let b := copyIn b (data.take 1024)
    sum (run compress s (readBuf b 1024)) b (data.drop 1024) size
  else
    run compress s
      (readBuf (stageTail b data size) (tailBlocks data.length * 64))
termination_by data.length
decreasing_by simp; omega

theorem run_append (s : S) (a c : List Nat) (h : a.length % 64 = 0) :
    run compress s (a ++ c) = run compress (run compress s a) c := by
  induction s, a using run.induct (compress := compress) with
  | case1 s a hlen ih =>
    have h1 : 64 ≤ (a ++ c).length := by simp; omega
    rw [run, if_pos h1, List.take_append_of_le_length hlen,
      List.drop_append_of_le_length hlen, ih (by simp; omega)]
    conv => rhs; rw [run.eq_def compress s a, if_pos hlen]
  | case2 s a hlen =>
    have : a = [] := List.eq_nil_of_length_eq_zero (by omega)
    subst this
    rw [run.eq_def compress s [], if_neg (by simp)]
    rfl

theorem readBuf_copyIn (b : Buf) (data : List Nat) :
    readBuf (copyIn b data) data.length = data := by
  apply List.ext_getElem
  · simp [readBuf]
  intro j h1 h2
  simp [readBuf, copyIn, List.getD_eq_getElem?_getD, List.getElem?_eq_getElem h2]

theorem sum_from (s : S) (b : Buf) (data : List Nat) (size : Nat)
    (hmod : size % 64 = data.length % 64) (hsize : size < 2 ^ 32) :
    sum compress s b data size = run compress s (data ++ padding size) := by
  induction s, b, data using sum.induct (compress := compress) with
  | case1 s b data hlen b' ih =>
    have htake : (data.take 1024).length = 1024 := by simp; omega
    have hread : readBuf b' 1024 = data.take 1024 := by
      have := readBuf_copyIn b (data.take 1024)
      rwa [htake] at this
    rw [sum, if_pos hlen]
    simp only
    rw [ih (by simp; omega), hread, ← run_append compress s _ _ (by rw [htake]),
      ← List.append_assoc, List.take_append_drop]
  | case2 s b data hlen =>
    rw [sum, if_neg hlen, stageTail_correct b data size hmod hsize]

/-- **`Sum256` is SHA-256** for every input below 2^32 bytes, whatever the
staging buffer held before. -/
theorem sum_correct (iv : S) (b : Buf) (data : List Nat)
    (h : data.length < 2 ^ 32) :
    sum compress iv b data data.length = sha256 compress iv data :=
  sum_from compress iv b data data.length rfl h

end Hash

/-! ## Part B: memory. Addresses count words, and a word can be any type. -/

section Memory

variable {W : Type}

abbrev Mem (W : Type) := Nat → W

def readMem (m : Mem W) (at_ n : Nat) : List W :=
  (List.range n).map fun i => m (at_ + i)

def writeMem (m : Mem W) (at_ : Nat) (v : List W) : Mem W :=
  fun j => if at_ ≤ j then v.getD (j - at_) (m j) else m j

/-- The regions share no word. -/
def Apart (a n c k : Nat) : Prop := a + n ≤ c ∨ c + k ≤ a

variable (compress : List W → List W → List W)

/-- The accelerator's loop. It reads a block, then stores the state. -/
def ecallLoop (m : Mem W) (out data : Nat) (st : List W) : Nat → Mem W
  | 0 => m
  | k + 1 =>
    let st := compress st (readMem m data 16)
    ecallLoop (writeMem m out st) out (data + 16) st k

/-- The SHA ecall, in the order of RISC Zero's `execute/sha2.rs`. It stores
the starting state at `out` before it reads any data. The state loads and
stores are interleaved there. Here they are separate steps, which is the
same when `out` and `inp` are equal or apart, as in every call below. -/
def ecall (m : Mem W) (out inp data count : Nat) : Mem W :=
  let st := readMem m inp 8
  ecallLoop compress (writeMem m out st) out data st count

/-- The state after `count` blocks of unchanged memory. -/
def hashMem (m : Mem W) (data : Nat) (st : List W) : Nat → List W
  | 0 => st
  | k + 1 => hashMem m (data + 16) (compress st (readMem m data 16)) k

theorem writeMem_apart (m : Mem W) (a : Nat) (v : List W) (c k i : Nat)
    (h : Apart a v.length c k) (hi : i < k) :
    writeMem m a v (c + i) = m (c + i) := by
  unfold writeMem Apart at *
  split
  · rw [List.getD_eq_getElem?_getD, List.getElem?_eq_none (by omega)]
    rfl
  · rfl

theorem readMem_writeMem_apart (m : Mem W) (a : Nat) (v : List W) (c k : Nat)
    (h : Apart a v.length c k) :
    readMem (writeMem m a v) c k = readMem m c k := by
  apply List.ext_getElem
  · simp [readMem]
  intro i h1 h2
  have hi : i < k := by simpa [readMem] using h1
  simp [readMem, writeMem_apart m a v c k i h hi]

theorem readMem_writeMem (m : Mem W) (a : Nat) (v : List W) :
    readMem (writeMem m a v) a v.length = v := by
  apply List.ext_getElem
  · simp [readMem]
  intro i h1 h2
  simp [readMem, writeMem, List.getD_eq_getElem?_getD,
    List.getElem?_eq_getElem h2]

theorem writeMem_writeMem (m : Mem W) (a : Nat) (u v : List W)
    (h : u.length = v.length) :
    writeMem (writeMem m a u) a v = writeMem m a v := by
  funext j
  unfold writeMem
  split
  · by_cases hj : j - a < v.length
    · simp [List.getD_eq_getElem?_getD, List.getElem?_eq_getElem hj]
    · simp [List.getD_eq_getElem?_getD,
        List.getElem?_eq_none (Nat.le_of_not_lt hj),
        List.getElem?_eq_none (h ▸ Nat.le_of_not_lt hj)]
  · rfl

theorem readMem_length (m : Mem W) (a n : Nat) : (readMem m a n).length = n := by
  simp [readMem]

variable (hlen : ∀ s b, (compress s b).length = 8)

include hlen

theorem hashMem_length (m : Mem W) (data : Nat) (st : List W) (count : Nat)
    (hst : st.length = 8) : (hashMem compress m data st count).length = 8 := by
  induction count generalizing data st with
  | zero => exact hst
  | succ k ih => exact ih _ _ (hlen _ _)

theorem ecallLoop_apart (m : Mem W) (out data : Nat) (st : List W)
    (count : Nat) (hst : st.length = 8) (h : Apart out 8 data (16 * count)) :
    ecallLoop compress (writeMem m out st) out data st count =
      writeMem m out (hashMem compress m data st count) := by
  induction count generalizing data st with
  | zero => rfl
  | succ k ih =>
    have hread : readMem (writeMem m out st) data 16 = readMem m data 16 := by
      apply readMem_writeMem_apart
      rw [hst]
      unfold Apart at *
      omega
    simp only [ecallLoop, hashMem, hread]
    rw [writeMem_writeMem _ _ _ _ (by rw [hst, hlen])]
    apply ih _ _ (hlen _ _)
    unfold Apart at *
    omega

/-- **The rule for every call.** If the output is apart from all the data,
the accelerator writes the hash of the data that was there before the call,
and it changes nothing else. This justifies `sum` in part A. -/
theorem ecall_correct (m : Mem W) (out inp data count : Nat)
    (h : Apart out 8 data (16 * count)) :
    ecall compress m out inp data count =
      writeMem m out (hashMem compress m data (readMem m inp 8) count) :=
  ecallLoop_apart compress hlen m out data _ count (readMem_length _ _ _) h

/-! ### The pair functions -/

/-- `sumPair(out, pair)`. -/
def sumPair (m : Mem W) (out pair iv inner pad : Nat) : Mem W :=
  ecall compress (ecall compress m inner iv pair 1) out inner pad 1

/-- **`Pair` is right even if `out` overlaps either input.** Nothing here
says that `out` and `pair` are apart. The result is two compressions of the
memory from before the call. Only `out` and `inner`'s first eight words
change. -/
theorem sumPair_correct (m : Mem W) (out pair iv inner pad : Nat)
    (hpair : Apart inner 8 pair 16) (hpad : Apart inner 8 pad 16)
    (hout : Apart out 8 pad 16) :
    sumPair compress m out pair iv inner pad =
      writeMem
        (writeMem m inner (compress (readMem m iv 8) (readMem m pair 16)))
        out
        (compress (compress (readMem m iv 8) (readMem m pair 16))
          (readMem m pad 16)) := by
  unfold sumPair
  rw [ecall_correct compress hlen m inner iv pair 1 hpair,
    ecall_correct compress hlen _ out inner pad 1 hout]
  simp only [hashMem]
  have h1 := readMem_writeMem m inner
    (compress (readMem m iv 8) (readMem m pair 16))
  rw [hlen] at h1
  rw [h1, readMem_writeMem_apart _ _ _ _ _ (by rw [hlen]; exact hpad)]

/-- The value that `Pair` returns. -/
theorem sumPair_result (m : Mem W) (out pair iv inner pad : Nat)
    (hpair : Apart inner 8 pair 16) (hpad : Apart inner 8 pad 16)
    (hout : Apart out 8 pad 16) :
    readMem (sumPair compress m out pair iv inner pad) out 8 =
      compress (compress (readMem m iv 8) (readMem m pair 16))
        (readMem m pad 16) := by
  rw [sumPair_correct compress hlen m out pair iv inner pad hpair hpad hout]
  have := readMem_writeMem
    (writeMem m inner (compress (readMem m iv 8) (readMem m pair 16))) out
    (compress (compress (readMem m iv 8) (readMem m pair 16)) (readMem m pad 16))
  rwa [hlen] at this

/-- The last call of `Double` and `DoublePair`: `inner` holds a first hash
and its padding, and `out` is the caller's. It hashes that one block. -/
theorem second_hash (m : Mem W) (out iv inner : Nat) (d tail : List W)
    (hd : readMem m inner 16 = d ++ tail)
    (hout : Apart out 8 inner 16) :
    readMem (ecall compress m out iv inner 1) out 8 =
      compress (readMem m iv 8) (d ++ tail) := by
  rw [ecall_correct compress hlen m out iv inner 1 hout]
  simp only [hashMem, hd]
  have := readMem_writeMem m out (compress (readMem m iv 8) (d ++ tail))
  rwa [hlen] at this

omit hlen in
theorem readMem_add (m : Mem W) (a n k : Nat) :
    readMem m a (n + k) = readMem m a n ++ readMem m (a + n) k := by
  simp [readMem, List.range_add, Nat.add_assoc]

/-- **`DoublePair` is right even if `out` overlaps either input.** `inner`'s
last eight words are the padding after a 32-byte hash, and no call changes
them. Neither does any call change the starting state. -/
theorem doublePair_result (m : Mem W) (out pair iv inner pad : Nat)
    (hpair : Apart inner 8 pair 16) (hpad : Apart inner 8 pad 16)
    (hiv : Apart inner 8 iv 8) (hout : Apart out 8 inner 16) :
    readMem
        (ecall compress (sumPair compress m inner pair iv inner pad)
          out iv inner 1) out 8 =
      compress (readMem m iv 8)
        (compress (compress (readMem m iv 8) (readMem m pair 16))
            (readMem m pad 16) ++
          readMem m (inner + 8) 8) := by
  have hfirst := sumPair_result compress hlen m inner pair iv inner pad
    hpair hpad hpad
  have hmem := sumPair_correct compress hlen m inner pair iv inner pad
    hpair hpad hpad
  have hsame : ∀ c k, Apart inner 8 c k →
      readMem (sumPair compress m inner pair iv inner pad) c k =
        readMem m c k := by
    intro c k h
    rw [hmem, readMem_writeMem_apart _ _ _ _ _ (by rw [hlen]; exact h),
      readMem_writeMem_apart _ _ _ _ _ (by rw [hlen]; exact h)]
  have hblock := readMem_add
    (sumPair compress m inner pair iv inner pad) inner 8 8
  rw [hfirst, hsame (inner + 8) 8 (Or.inl (Nat.le_refl _))] at hblock
  rw [second_hash compress hlen _ out iv inner _ _ hblock hout,
    hsame iv 8 hiv]

omit hlen in
/-- **What the first version did.** Its first call wrote over the first
input. Then the block that it hashed was the starting state and the second
input, so the first input had no effect on the result. -/
theorem old_pair_block (m : Mem W) (pair iv : Nat) :
    readMem (writeMem m pair (readMem m iv 8)) pair 16 =
      readMem m iv 8 ++ readMem m (pair + 8) 8 := by
  have h := readMem_writeMem m pair (readMem m iv 8)
  rw [readMem_length] at h
  rw [show (16 : Nat) = 8 + 8 from rfl, readMem_add, h,
    readMem_writeMem_apart _ _ _ _ _
      (by rw [readMem_length]; exact Or.inl (Nat.le_refl _))]

end Memory

/-! ### The old version gives a wrong result

The compression below is not SHA-256. It copies the block's first half, so
it shows which input was hashed. -/

def toy (_ b : List Nat) : List Nat := (b ++ List.replicate 8 0).take 8

/-- The starting state, all ones, is at 100. The pair of sevens is at 0. -/
def start : Mem Nat := fun j => if 100 ≤ j ∧ j < 108 then 1 else 7

theorem old_pair_is_wrong :
    readMem (ecall toy start 0 100 0 1) 0 8 ≠
      toy (readMem start 100 8) (readMem start 0 16) := by
  decide

/-- The same input through a separate buffer, as the PR does it. -/
theorem new_first_call_is_right :
    readMem (ecall toy start 200 100 0 1) 200 8 =
      toy (readMem start 100 8) (readMem start 0 16) := by
  decide

/-! ### The constants are the padding -/

/-- The bytes of little-endian words. -/
def wordBytes (words : List Nat) : List Nat :=
  words.flatMap fun w => (List.range 4).map fun k => w / 256 ^ k % 256

/-- `pairPadding` is the padding after 64 bytes. -/
theorem pairPadding_correct :
    wordBytes ([0x80] ++ List.replicate 14 0 ++ [0x00020000]) = padding 64 := by
  decide

/-- The last eight words of `inner` are the padding after 32 bytes. -/
theorem innerPadding_correct :
    wordBytes ([0x80] ++ List.replicate 6 0 ++ [0x00010000]) = padding 32 := by
  decide

/-! Each theorem uses only Lean's standard axioms, and none uses `sorry`. -/

#print axioms sum_correct
#print axioms tail_fits
#print axioms padded_length
#print axioms ecall_correct
#print axioms sumPair_correct
#print axioms sumPair_result
#print axioms doublePair_result
#print axioms second_hash
#print axioms old_pair_block
#print axioms old_pair_is_wrong
#print axioms new_first_call_is_right
#print axioms pairPadding_correct
#print axioms innerPadding_correct

end AccelSha
