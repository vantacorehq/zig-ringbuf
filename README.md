# zig-ringbuf

A dependency-free Zig package providing an SPSC ring buffer and a caller-backed
bump arena allocator.

## Package layout

- `src/root.zig` — importable library module. It contains the public
  `RingBuffer(T, capacity)` and `Arena` APIs plus their unit tests.
- `src/main.zig` — benchmark executable only.
- `build.zig` / `build.zig.zon` — Zig build and package manifests.

## Add as a dependency

Requires Zig 0.13.0. First obtain the package hash:

```sh
zig fetch https://github.com/vantacorehq/zig-ringbuf/archive/refs/heads/main.tar.gz
```

Add the returned hash to your project's `build.zig.zon`:

```zig
.dependencies = .{
    .zig_ringbuf = .{
        .url = "https://github.com/vantacorehq/zig-ringbuf/archive/refs/heads/main.tar.gz",
        .hash = "<hash returned by zig fetch>",
    },
},
```

Then expose the dependency module in your `build.zig`:

```zig
const dep = b.dependency("zig_ringbuf", .{
    .target = target,
    .optimize = optimize,
});
exe.root_module.addImport("zig_ringbuf", dep.module("zig_ringbuf"));
```

Import it from Zig source:

```zig
const ringbuf = @import("zig_ringbuf");

var queue = ringbuf.RingBuffer(u64, 1024).init();
_ = queue.push(42);
const value = queue.pop();
```

## API examples

### Ring buffer

```zig
const ringbuf = @import("zig_ringbuf");

var queue = ringbuf.RingBuffer(u64, 1024).init();
if (!queue.push(42)) return error.QueueFull;
const value = queue.pop(); // ?u64
```

The ring buffer is single-producer/single-consumer (SPSC). Its capacity must be
a power of two and at least 2; one slot is reserved to distinguish full from
empty.

### Arena allocator

```zig
const std = @import("std");
const ringbuf = @import("zig_ringbuf");

var arena = try ringbuf.Arena.init(std.heap.page_allocator, 4096);
defer arena.deinit();

const allocator = arena.allocator();
const bytes = try allocator.alloc(u8, 128);
@memset(bytes, 0xAA);
arena.reset();
```

The caller supplies the backing allocator and arena size. Individual frees are
no-ops; call `reset` to reuse the arena or `deinit` to release its backing
buffer.

## Build, test, benchmark

```sh
zig build test
zig build bench
zig build
```

`zig build test` runs the unit tests in `src/root.zig`.
`zig build bench` runs one million ring-buffer push/pop pairs and one million
64-byte arena allocations, reporting elapsed time and average nanoseconds per
operation. `zig build` builds the benchmark executable.

## Dependencies

Zero external dependencies; only the Zig standard library is used.
