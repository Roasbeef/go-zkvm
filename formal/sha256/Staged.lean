
/-! `check.sh` adds this to the end of AccelSha.lean. It prints what the
model stages for some lengths. The Go harness prints the same lines. -/

def lengths : List Nat := List.range 136 ++ (List.range 24).map (· + 1000)

#eval do
  for n in lengths do
    let data := (List.range n).map fun i => (i * 7 + 3) % 256
    let staged := AccelSha.stageTail (fun _ => 170) data n
    let bytes := AccelSha.readBuf staged (AccelSha.tailBlocks n * 64)
    IO.println s!"{n} [{" ".intercalate (bytes.map toString)}]"
