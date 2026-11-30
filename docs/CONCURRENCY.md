# SPSC correctness notes

## Ownership

The producer is the sole writer of `head`; the consumer is the sole writer of
`tail`. Each side may read the other side's cursor, but never writes it.
This removes write-write contention on the cursors and avoids compare/exchange
loops.

## Publication and reclamation

Producer path:

1. Read its own `head` with monotonic ordering.
2. Acquire-load `tail` before reusing a slot. The consumer's release-store
   guarantees that a slot is not overwritten before its previous read finishes.
3. Write the payload into the selected slot.
4. Release-store the incremented `head` to publish the payload.

Consumer path:

1. Read its own `tail` with monotonic ordering.
2. Acquire-load `head`. Observing the producer's release publication makes
   the corresponding payload write visible.
3. Read the payload.
4. Release-store the incremented `tail` to publish that the slot is reusable.

The release/acquire pairs are intentional. Replacing them with monotonic or
unordered operations would remove the cross-thread publication guarantees.

## Cursor arithmetic and capacity

Cursors are monotonically advancing unsigned integers with wrapping arithmetic.
The physical index is `cursor & (capacity - 1)`. The queue is full when the
wrapping distance `head - tail` is at least `capacity` (a stale producer-side
observation of `tail` must conservatively report full), and empty when the cursors
are equal. The invariant that the producer never gets more than `capacity`
ahead of the consumer makes the wrapping distance unambiguous.

Unlike the common sentinel-slot design, this implementation can store exactly
`capacity` values.

## False sharing

The cursors are independently modified by different cores. Each field is
aligned to Zig's target-informed `std.atomic.cache_line` estimate, preventing
the two cursor objects from intentionally sharing one estimated cache line.
This is a mitigation, not a universal hardware guarantee: cache topology and
coherency granularity are architecture-specific.

## Progress and API boundaries

- `push` and `pop` contain no retry loops and have bounded algorithmic work.
- Actual atomic lock-freedom is target/compiler dependent; no universal
  hardware-level lock-free guarantee is made.
- This is strictly SPSC. MPSC/MPMC use is unsupported.
- `len` and `isEmpty` are observational helpers, not synchronization APIs.
  A concurrent observation can be stale. `len` is clamped to the valid range.
- The arena is single-threaded and has a separate lifetime contract.
